// SPDX-License-Identifier: MIT
// The per-program draw plan's types (AdrenoDrawPlan, built at the end of Textures.m) and binding helpers: slot
// names for refusals, recording replay, UBO descriptor loads, buffer binding addresses.
// Part of AdrenoDrawCommands.m's translation unit, #included there in order; never compiled on its own.

// ================================================================================================================
// The per-program draw plan (docs/PLUGIN-DRAG-SPEED-20261020.md, C2). What every draw used to re-read from the
// program's NSDictionary export, decoded once per AdrenoDrawProgram: the binding tables (in export order, only the
// entries a draw can consider: present or used), the values the draw section reads, and a recording of the groups that
// depend on the program alone (PROG_CONFIG, PROG, PROG_LINKAGE, PROG_INTERP; the driver constant-data UBO loads). A
// draw with a plan runs the same checks, in the same order, with the same helpers, so its command stream is identical;
// a program whose export does not decode gets no plan and its draws take the export path below unchanged.
// ================================================================================================================
#define ADRENO_PLAN_BINDINGS 64
typedef struct { NSInteger slot, index; BOOL used; uint64_t extent, minBytes; } AdrenoPlanBuffer;
typedef struct {
    NSInteger uboCount, driverTable;      // const_state.num_app_ubos; the driver-table UBO after the ir3.stats rule
    uint32_t nUBO, nDevice;
    AdrenoPlanBuffer ubo[ADRENO_PLAN_BINDINGS];       // reflection "ubo" bindings with present || used
    AdrenoPlanBuffer device[ADRENO_PLAN_BINDINGS];    // "device_buffer" bindings with present || used (driver table only)
} AdrenoStagePlan;
typedef struct { NSInteger slot, index; BOOL used, texture3d; __unsafe_unretained id arg; } AdrenoPlanTexture;
typedef struct { NSInteger slot, index; BOOL used; } AdrenoPlanSampler;
typedef struct { NSUInteger slot; uint32_t words[4]; } AdrenoPlanConstantSampler;
typedef struct {
    uint32_t count;                       // num_samp: the T#/S# arrays loaded
    NSInteger namedT, namedS;             // ir3.stats ntex / nsamp
    __unsafe_unretained id function;      // reflection.function (the zero-texture diagnostic)
    uint32_t nTexture, nSampler, nConstant;
    AdrenoPlanTexture texture[ADRENO_PLAN_BINDINGS];
    AdrenoPlanSampler sampler[ADRENO_PLAN_BINDINGS];
    AdrenoPlanConstantSampler constant[ADRENO_DRAW_SAMPLER_SLOTS];
} AdrenoTexturePlan;

@interface AdrenoDrawPlan : NSObject {
@public
    NSData *_progWords, *_progRelocs, *_tailWords, *_tailRelocs;   // recordings: dwords; drafts relative to dword 0
    NSArray *_progResources, *_tailResources;                      // per recorded relocation: its resource or NSNull
    NSArray *_keep;                                                // export objects the C tables point at
    uint32_t _mrt;                                                 // emit_program_linkage's colour component mask
    BOOL _writesZ, _writesStencil, _pointSize;
    NSUInteger _attributeCount, _attributes[32];                   // VFD instruction i: Metal attribute index
    AdrenoStagePlan _vs, _fs;
    AdrenoTexturePlan _textures;
}
@end
@implementation AdrenoDrawPlan
@end

// Names of a binding slot in refusal messages: the strings the format produced, made once.
enum { AdrenoSlotVertexBuffer, AdrenoSlotVertexUBO, AdrenoSlotFragmentUBO, AdrenoSlotVertexDevice, AdrenoSlotFragmentDevice,
       AdrenoSlotKinds };
static NSString *AdrenoSlotName(unsigned kind, NSInteger index) {
    static NSString *names[AdrenoSlotKinds][ADRENO_DRAW_BUFFER_SLOTS];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (NSUInteger i = 0; i < ADRENO_DRAW_BUFFER_SLOTS; i++) {
            names[AdrenoSlotVertexBuffer][i] = [NSString stringWithFormat:@"vertex buffer(%lu)", (unsigned long)i];
            names[AdrenoSlotVertexUBO][i] = [NSString stringWithFormat:@"%@ constant buffer(%ld)", @"vertex", (long)i];
            names[AdrenoSlotFragmentUBO][i] = [NSString stringWithFormat:@"%@ constant buffer(%ld)", @"fragment", (long)i];
            names[AdrenoSlotVertexDevice][i] = [NSString stringWithFormat:@"%@ device buffer(%ld)", @"vertex", (long)i];
            names[AdrenoSlotFragmentDevice][i] = [NSString stringWithFormat:@"%@ device buffer(%ld)", @"fragment", (long)i];
        }
    });
    if (kind >= AdrenoSlotKinds || index < 0 || index >= (NSInteger)ADRENO_DRAW_BUFFER_SLOTS) AdrenoDrawBug(@"slot name %u %ld", kind, (long)index);
    return names[kind][index];
}

// A recording appended to a stream: its dwords, then its relocations shifted to where they landed, each resource's
// usage recorded as cs_reloc records it (same order).
static void cs_replay(AdrenoCS *cs, NSData *words, NSData *relocs, NSArray *resources) {
    const uint64_t base = cs_dwords(cs);
    [cs->_w appendData:words];
    const AdrenoRelocDraft *drafts = relocs.bytes;
    const NSUInteger count = relocs.length / sizeof *drafts, at = cs->_relocs.length;
    for (NSUInteger i = 0; i < count; i++)
        if (drafts[i].kind == ADRENO_IB_RELOC_RESOURCE) cs_use(cs, resources[i], drafts[i].access);
    [cs->_relocs setLength:at + count * sizeof *drafts];
    AdrenoRelocDraft *out = (AdrenoRelocDraft *)((uint8_t *)cs->_relocs.mutableBytes + at);
    for (NSUInteger i = 0; i < count; i++) {
        AdrenoRelocDraft d = drafts[i];
        d.lo += base;                                   // recordings hold IB-space positions only (AdrenoRecordOf)
        if (d.hiSpace == ADRENO_SPACE_IB) d.hi += base;
        out[i] = d;
    }
}

// M.load_state6 with SS6_DIRECT UBO descriptors (M.ubo_desc) as the payload; each descriptor is relocated.
typedef struct { BOOL present; AdrenoAddr addr; uint64_t bytes; } AdrenoUBO;
static void emit_ubo_load(AdrenoCS *cs, BOOL vertex, uint32_t dstOff, const AdrenoUBO *ubos, uint32_t count) {
    uint64_t start = cs_dwords(cs);
    uint32_t payload[3 + 2 * ADRENO_UBO_SLOTS];
    if (count > ADRENO_UBO_SLOTS) AdrenoDrawBug(@"UBO count");
    payload[0] = PF(CP_LOAD_STATE6_0, DST_OFF, dstOff) | PF(CP_LOAD_STATE6_0, STATE_TYPE, E(ST6_UBO)) |
                 PF(CP_LOAD_STATE6_0, STATE_SRC, E(SS6_DIRECT)) |
                 PF(CP_LOAD_STATE6_0, STATE_BLOCK, vertex ? E(SB6_VS_SHADER) : E(SB6_FS_SHADER)) |
                 PF(CP_LOAD_STATE6_0, NUM_UNIT, count);
    payload[1] = payload[2] = 0;
    for (uint32_t i = 0; i < count; i++) {
        payload[3 + 2 * i] = 0;
        payload[4 + 2 * i] = ubos[i].present ? DF(A6XX_UBO_1, SIZE, (ubos[i].bytes + 15) / 16) : 0;
    }
    cs_pkt7(cs, vertex ? E(CP_LOAD_STATE6_GEOM) : E(CP_LOAD_STATE6_FRAG), payload, 3 + 2 * count);
    for (uint32_t i = 0; i < count; i++)
        if (ubos[i].present)
            cs_reloc(cs, ADRENO_SPACE_IB, start + 4 + 2 * i, ADRENO_SPACE_IB, start + 5 + 2 * i, ADRENO_IB_HI_BITS_DESC, ubos[i].addr);
}

// A setBuffer/setBytes slot as a GPU address: bytes are copied into the package (padded to `minimum`).
static AdrenoAddr AdrenoBindingAddr(AdrenoCS *cs, const AdrenoBufferBinding *b, uint64_t minimum, uint8_t access,
                                    uint8_t alignLog2, uint64_t maximum, uint64_t *bytes, NSString *what) {
    if (b->bytes) {
        uint64_t length = b->bytes.length;
        uint64_t padded = MAX(length, minimum);
        padded = MAX((padded + 15) & ~15ull, 16);
        if (padded > maximum) AdrenoDrawRefuse(@"%@: %llu bytes exceed the %llu the descriptor holds", what, padded, maximum);
        *bytes = padded;
        return AdrenoPackageAddr(cs_data(cs, b->bytes.bytes, length, padded), padded, alignLog2);
    }
    if (!b->buffer) AdrenoDrawRefuse(@"%@ is not bound", what);
    NSUInteger length = b->buffer.length;
    if (b->offset >= length) AdrenoDrawRefuse(@"%@: offset %lu beyond its %lu bytes", what, (unsigned long)b->offset, (unsigned long)length);
    uint64_t available = MIN((uint64_t)(length - b->offset), maximum);
    if (available < minimum) AdrenoDrawRefuse(@"%@ holds %llu bytes, the program reads %llu", what, available, minimum);
    *bytes = available;
    return AdrenoResourceAddr(b->buffer, b->offset, available, access, alignLog2, what);
}
