// SPDX-License-Identifier: MIT
// Refusals and register field packing, GPU addresses and relocations, register lists, and the command stream
// (AdrenoCS) every pass writes into.
// Part of AdrenoDrawCommands.m's translation unit, #included there in order; never compiled on its own.

// ================================================================================================================
// Refusals and field packing (M.pack / M._field_bits)
// ================================================================================================================
// A Metal state or program this builder does not build: explicit, never approximated.
__attribute__((noreturn)) static void AdrenoDrawRefuse(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void AdrenoDrawRefuse(NSString *format, ...) {
    va_list ap;
    va_start(ap, format);
    NSString *reason = [[NSString alloc] initWithFormat:format arguments:ap];
    va_end(ap);
    @throw [NSException exceptionWithName:NSInvalidArgumentException
                                   reason:[@"Adreno draw: " stringByAppendingString:reason] userInfo:nil];
}
// A value the builder itself computed does not fit its field: a builder bug.
__attribute__((noreturn)) static void AdrenoDrawBug(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void AdrenoDrawBug(NSString *format, ...) {
    va_list ap;
    va_start(ap, format);
    NSString *reason = [[NSString alloc] initWithFormat:format arguments:ap];
    va_end(ap);
    @throw [NSException exceptionWithName:NSInternalInconsistencyException
                                   reason:[@"Adreno draw builder: " stringByAppendingString:reason] userInfo:nil];
}

// M._field_bits for integer/boolean/enum fields: shr must divide the value, the result must fit.
static uint64_t AdrenoField(const char *name, unsigned shift, unsigned width, unsigned shr, uint64_t value) {
    if (shr && (value & ((1ull << shr) - 1)))
        AdrenoDrawBug(@"%s: %#llx is not a multiple of %u", name, value, 1u << shr);
    uint64_t bits = value >> shr;
    if (width < 64 && (bits >> width)) AdrenoDrawBug(@"%s: %#llx does not fit in %u bits", name, value, width);
    return bits << shift;
}
// M._field_bits for fixed/ufixed fields: gen_header's truncating cast, masked to the width.
static uint64_t AdrenoFixed(unsigned shift, unsigned width, unsigned radix, double value) {
    int64_t scaled = (int64_t)(value * (double)(1u << radix));
    return ((uint64_t)scaled & ((1ull << width) - 1)) << shift;
}
static uint32_t AdrenoF32(double value) {
    float f = (float)value;
    uint32_t bits;
    memcpy(&bits, &f, sizeof bits);
    return bits;
}
static uint32_t AdrenoRegIndex(const char *name, uint32_t base, uint32_t stride, uint32_t count, uint64_t index) {
    if (index >= count) AdrenoDrawBug(@"%s[%llu] outside its %u entries", name, index, count);
    return base + (uint32_t)index * stride;
}

#define E(NAME) ((uint64_t)A8XX_E_##NAME)
#define AF(REG, FIELD, v) AdrenoField(#REG "." #FIELD, A8XX_REG_##REG##__##FIELD##__SHIFT, \
    A8XX_REG_##REG##__##FIELD##__WIDTH, 0, (uint64_t)(v))
#define AFS(REG, FIELD, v) AdrenoField(#REG "." #FIELD, A8XX_REG_##REG##__##FIELD##__SHIFT, \
    A8XX_REG_##REG##__##FIELD##__WIDTH, A8XX_REG_##REG##__##FIELD##__SHR, (uint64_t)(v))
#define AFIX(REG, FIELD, radix, v) AdrenoFixed(A8XX_REG_##REG##__##FIELD##__SHIFT, A8XX_REG_##REG##__##FIELD##__WIDTH, \
    (radix), (v))
#define PF(PKT, FIELD, v) ((uint32_t)AdrenoField(#PKT "." #FIELD, A8XX_PKT_##PKT##__##FIELD##__SHIFT, \
    A8XX_PKT_##PKT##__##FIELD##__WIDTH, 0, (uint64_t)(v)))
#define DF(DESC, FIELD, v) ((uint32_t)AdrenoField(#DESC "." #FIELD, A8XX_DESC_##DESC##__##FIELD##__SHIFT, \
    A8XX_DESC_##DESC##__##FIELD##__WIDTH, 0, (uint64_t)(v)))
#define DFS(DESC, FIELD, v) ((uint32_t)AdrenoField(#DESC "." #FIELD, A8XX_DESC_##DESC##__##FIELD##__SHIFT, \
    A8XX_DESC_##DESC##__##FIELD##__WIDTH, A8XX_DESC_##DESC##__##FIELD##__SHR, (uint64_t)(v)))
#define DFIX(DESC, FIELD, radix, v) ((uint32_t)AdrenoFixed(A8XX_DESC_##DESC##__##FIELD##__SHIFT, \
    A8XX_DESC_##DESC##__##FIELD##__WIDTH, (radix), (v)))
#define REGI(NAME, i) AdrenoRegIndex(#NAME, A8XX_REG_##NAME, A8XX_REG_##NAME##__ARRAY_STRIDE, \
    A8XX_REG_##NAME##__ARRAY_COUNT, (uint64_t)(i))

#define INVALID_REG 0xFCu                   // M.INVALID_REG: regid(63, 0), ir3's "no register"
#define SLOT_POS 0                           // gl_varying_slot VARYING_SLOT_POS
#define FRAG_RESULT_DEPTH 0                  // shader_enums.h
#define FRAG_RESULT_STENCIL 1
#define FRAG_RESULT_DATA0 4
#define VARYING_SLOT_PSIZ 12                 // shader_enums.h: [[point_size]] (BINDING-ABI 4.4)
#define VARYING_SLOT_LAYER 22                // RD.VARYING_SLOT_LAYER / VIEWPORT
#define VARYING_SLOT_VIEWPORT 23
#define VARYING_SLOT_PNTC 25                 // shader_enums.h: [[point_coord]] (BINDING-ABI 4.3)
#define INTERP_FLAT 1u                       // a6xx_interp_mode
#define INTERP_ZERO 2u
#define INTERP_ONE 3u
#define PS_REPL_S 1u                         // a6xx_varying_ps_repl_mode
#define PS_REPL_T 2u
// Metal's point sizes on the host AGX (M3 Max, measured): size 0 draws nothing, larger sizes clamp to 511 pixels.
#define ADRENO_POINT_SIZE_MIN 0.0
#define ADRENO_POINT_SIZE_MAX 511.0
#define ADRENO_UBO_SLOTS 16                  // B.UBO_SLOTS: the non-bindless UBO descriptors a8xx honours
#define ADRENO_DRIVER_TABLE_BYTES 384u       // B.DRIVER_TABLE_BYTES
#define ADRENO_ZERO_SET_BYTES 0x1000u        // RD: border colour table / empty bindless sets (one r_misc page)
#define ADRENO_UBO_MAX_BYTES (0x7fffull * 16) // A6XX_UBO_1 SIZE: 15 bits of vec4
#define ADRENO_FB_SET 4                      // ir3_shader_descriptor_set(MESA_SHADER_FRAGMENT): framebuffer reads
#define ADRENO_FB_DESCRIPTOR 55              // IR3_BINDLESS_IMAGE_OFFSET + IR3_BINDLESS_IMAGE_COUNT - 1 - 8: colour n is 55 + n

// ================================================================================================================
// Addresses, register lists and the command stream (M.CS; M.Window.addr becomes a relocation)
// ================================================================================================================
enum { ADRENO_SPACE_IB = 0, ADRENO_SPACE_DATA = 1, ADRENO_SPACE_NONE = 2 };

typedef struct {
    uint8_t kind, access, alignLog2, hiBits;
    uint32_t resourceID;
    uint64_t offset, length;            // PACKAGE: offset inside the pass (later package) data area
    __unsafe_unretained id _Nullable resource;
} AdrenoAddr;

typedef struct {
    uint8_t loSpace, hiSpace, kind, access, alignLog2, hiBits;
    uint32_t resourceID;
    uint64_t lo, hi, offset, length;    // lo/hi: IB dword index or data byte offset (by space)
} AdrenoRelocDraft;

static AdrenoAddr AdrenoZeroAddr(void) {
    return (AdrenoAddr){ADRENO_IB_RELOC_ZERO, ADRENO_IB_ACCESS_READ, ADRENO_IB_ALIGN_LOG2_TEXTURE, 0, 0, 0,
                        ADRENO_ZERO_SET_BYTES, nil};
}
static AdrenoAddr AdrenoPackageAddr(uint64_t dataOffset, uint64_t length, uint8_t alignLog2) {
    return (AdrenoAddr){ADRENO_IB_RELOC_PACKAGE, ADRENO_IB_ACCESS_READ, alignLog2, 0, 0, dataOffset, length, nil};
}
static AdrenoAddr AdrenoResourceAddr(id resource, uint64_t offset, uint64_t length, uint8_t access,
                                     uint8_t alignLog2, NSString *what) {
    resource = AdrenoGPUBacking(resource);   // a shadowed IOSurface texture's aligned shadow (filled first if stale)
    if (![resource isKindOfClass:[IOGPUMetalResource class]])
        AdrenoDrawRefuse(@"%@ is not a native IOGPU resource", what);
    IOGPUMetalResource *native = resource;
    uint32_t rid = [native resourceID];
    uint64_t size = [native resourceSize];
    if (!rid) AdrenoDrawRefuse(@"%@ has no IOGPU resource identifier", what);
    if (!length || offset > size || length > size - offset)
        AdrenoDrawRefuse(@"%@: bytes %#llx+%#llx outside its %#llx-byte allocation", what, offset, length, size);
    if (offset & ((1ull << alignLog2) - 1))
        AdrenoDrawRefuse(@"%@: offset %#llx is not %u-byte aligned", what, offset, 1u << alignLog2);
    return (AdrenoAddr){ADRENO_IB_RELOC_RESOURCE, access, alignLog2, 0, rid, offset, length, resource};
}

typedef struct { uint32_t offset, value; int16_t addr; uint8_t half; } AdrenoPair;
#define ADRENO_REGS_MAX 640
#define ADRENO_REGS_ADDRS 48
typedef struct {
    uint32_t n, naddr;
    AdrenoPair p[ADRENO_REGS_MAX];
    AdrenoAddr addr[ADRENO_REGS_ADDRS];
} AdrenoRegs;

static void regs_reset(AdrenoRegs *r) { r->n = r->naddr = 0; }
static void R32(AdrenoRegs *r, uint32_t offset, uint64_t value) {
    if (value > 0xffffffffull) AdrenoDrawBug(@"register %#x value %#llx exceeds 32 bits", offset, value);
    if (r->n >= ADRENO_REGS_MAX) AdrenoDrawBug(@"register list overflow");
    r->p[r->n++] = (AdrenoPair){offset, (uint32_t)value, -1, 0};
}
static void R64(AdrenoRegs *r, uint32_t offset, uint64_t value) {
    R32(r, offset, value & 0xffffffffull);
    R32(r, offset + 1, value >> 32);
}
// A 64-bit address register: the low dword keeps the fields below the alignment (placeholder rule), both halves
// are relocation targets.
static void RADDR(AdrenoRegs *r, uint32_t offset, uint64_t lowBits, AdrenoAddr a) {
    if (r->naddr >= ADRENO_REGS_ADDRS) AdrenoDrawBug(@"address list overflow");
    if (lowBits >> a.alignLog2) AdrenoDrawBug(@"register %#x keeps bits %#llx above its address alignment", offset, lowBits);
    int16_t k = (int16_t)r->naddr;
    a.hiBits = ADRENO_IB_HI_BITS_REG64;
    r->addr[r->naddr++] = a;
    R32(r, offset, lowBits);
    r->p[r->n - 1].addr = k; r->p[r->n - 1].half = 0;
    R32(r, offset + 1, 0);
    r->p[r->n - 1].addr = k; r->p[r->n - 1].half = 1;
}
#define REG32(r, NAME, i, v) do { \
    _Static_assert(A8XX_REG_##NAME##__BIT_SIZE == 32, #NAME " is a 32-bit register"); \
    R32((r), REGI(NAME, (i)), (v)); } while (0)
#define REG64(r, NAME, i, v) do { \
    _Static_assert(A8XX_REG_##NAME##__BIT_SIZE == 64, #NAME " is a 64-bit register"); \
    R64((r), REGI(NAME, (i)), (v)); } while (0)
#define REGADDR(r, NAME, i, low, a) do { \
    _Static_assert(A8XX_REG_##NAME##__BIT_SIZE == 64, #NAME " is a 64-bit register"); \
    RADDR((r), REGI(NAME, (i)), (low), (a)); } while (0)

// One pass (later: one package) of command-stream words, data and relocations.
@interface AdrenoCS : NSObject {
@public
    NSMutableData *_w;          // IB dwords
    NSMutableData *_data;       // data area (T#/S# arrays, setBytes, driver tables), 64-byte aligned chunks
    NSMutableData *_relocs;     // AdrenoRelocDraft
    NSMapTable *_usage;         // IOGPU resource -> NSNumber(MTLResourceUsage), identity keys
    id<MTLBuffer> _staging;     // aligned UBO staging arena: 64-byte slices, retained through _usage until retirement
    uint64_t _stagingUsed;
    NSMutableArray *_arenas;    // the pool-size arenas this stream took (recycled after GPU completion, C3); a continued
                                // arena is its command buffer's and is not listed again
    NSMutableArray *_record;    // a recording stream (AdrenoDrawPlan): each relocation's resource (or NSNull), in order
    // cs_use's cache (C6): a resource and a usage its _usage entry already contains; keys are _usage keys, which the map
    // holds for the stream's life.
    __unsafe_unretained id _useKey[8];
    MTLResourceUsage _useValue[8];
}
@end
@implementation AdrenoCS
- (instancetype)init {
    if ((self = [super init])) {
        _w = [NSMutableData data];
        _data = [NSMutableData data];
        _relocs = [NSMutableData data];
        _usage = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsStrongMemory | NSPointerFunctionsObjectPointerPersonality
                                       valueOptions:NSPointerFunctionsStrongMemory];
    }
    return self;
}
@end

static uint64_t cs_dwords(AdrenoCS *cs) { return cs->_w.length / 4; }
static void cs_raw(AdrenoCS *cs, uint32_t word) { [cs->_w appendBytes:&word length:sizeof word]; }
static void cs_pkt7(AdrenoCS *cs, uint64_t opcode, const uint32_t *payload, uint32_t count) {
    if (opcode > A8XX_PKT7_OPCODE_MASK || count > A8XX_PKT7_COUNT_MASK)
        AdrenoDrawBug(@"pkt7 opcode %#llx count %u", opcode, count);
    cs_raw(cs, a8xx_pkt7_hdr((uint32_t)opcode, count));
    if (count) [cs->_w appendBytes:payload length:4u * count];
}
#define PKT7(cs, op, ...) do { const uint32_t _payload[] = {__VA_ARGS__}; \
    cs_pkt7((cs), (op), _payload, (uint32_t)(sizeof _payload / sizeof *_payload)); } while (0)

// The stream's usage of a relocated resource: the union of every relocation's access.
static void cs_use(AdrenoCS *cs, id resource, uint8_t access) {
    MTLResourceUsage use = ((access & ADRENO_IB_ACCESS_READ) ? MTLResourceUsageRead : 0) |
                           ((access & ADRENO_IB_ACCESS_WRITE) ? MTLResourceUsageWrite : 0);
    const unsigned h = (unsigned)(((uint64_t)(uintptr_t)(__bridge void *)resource * 0x9E3779B97F4A7C15ull) >> 61);
    if (cs->_useKey[h] == resource && (cs->_useValue[h] | use) == cs->_useValue[h]) return;   // already in the map
    NSNumber *old = [cs->_usage objectForKey:resource];
    // The union only grows: store it when the resource is new or gains an access (an equal value is not re-stored).
    const MTLResourceUsage now = old.unsignedIntegerValue | use;
    if (!old || now != old.unsignedIntegerValue) [cs->_usage setObject:@(now) forKey:resource];
    cs->_useKey[h] = resource; cs->_useValue[h] = now;
}
static void cs_reloc(AdrenoCS *cs, uint8_t loSpace, uint64_t lo, uint8_t hiSpace, uint64_t hi, uint8_t hiBits,
                     AdrenoAddr a) {
    if (!a.length || a.alignLog2 > ADRENO_IB_RELOC_MAX_ALIGN_LOG2) AdrenoDrawBug(@"address range or alignment");
    if (a.kind == ADRENO_IB_RELOC_RESOURCE) {
        if (!a.resource || !a.resourceID || !a.access || (a.access & ~(ADRENO_IB_ACCESS_READ | ADRENO_IB_ACCESS_WRITE)))
            AdrenoDrawBug(@"resource relocation without resource or access");
        cs_use(cs, a.resource, a.access);
    } else if (a.access != ADRENO_IB_ACCESS_READ || a.resource || a.resourceID) {
        AdrenoDrawBug(@"package/zero relocations are read-only and name no resource");
    }
    AdrenoRelocDraft d = {loSpace, hiSpace, a.kind, a.access, a.alignLog2, hiBits, a.resourceID, lo, hi, a.offset,
                          a.length};
    [cs->_relocs appendBytes:&d length:sizeof d];
    if (cs->_record) [cs->_record addObject:a.resource ?: (id)[NSNull null]];
}
static void cs_regs_relocs(AdrenoCS *cs, const AdrenoRegs *r, uint64_t first, uint64_t stride) {
    // One pass over the pairs (the last pair naming a half wins, as in a per-address scan), then the relocations in
    // address order.
    uint64_t lo[ADRENO_REGS_ADDRS], hi[ADRENO_REGS_ADDRS];
    for (uint32_t k = 0; k < r->naddr; k++) lo[k] = hi[k] = UINT64_MAX;
    for (uint32_t i = 0; i < r->n; i++) {
        int16_t k = r->p[i].addr;
        if (k < 0 || (uint32_t)k >= r->naddr) continue;
        if (r->p[i].half) hi[k] = first + stride * i; else lo[k] = first + stride * i;
    }
    for (uint32_t k = 0; k < r->naddr; k++) {
        if (lo[k] == UINT64_MAX || hi[k] == UINT64_MAX) AdrenoDrawBug(@"address register without both halves");
        cs_reloc(cs, ADRENO_SPACE_IB, lo[k], ADRENO_SPACE_IB, hi[k], r->addr[k].hiBits, r->addr[k]);
    }
}
// Packets are built in a stack buffer and appended with one call (not one message per dword).
// fd_pkt4: one PKT4 over consecutive registers.
static void cs_pkt4(AdrenoCS *cs, const AdrenoRegs *r) {
    if (!r->n || r->n > A8XX_PKT4_COUNT_MASK || r->p[0].offset > A8XX_PKT4_REG_MASK) AdrenoDrawBug(@"pkt4 shape");
    for (uint32_t i = 1; i < r->n; i++)
        if (r->p[i].offset != r->p[i - 1].offset + 1)
            AdrenoDrawBug(@"PKT4 registers not consecutive: %#x, %#x", r->p[i - 1].offset, r->p[i].offset);
    uint64_t start = cs_dwords(cs);
    uint32_t words[1 + ADRENO_REGS_MAX];
    words[0] = a8xx_pkt4_hdr(r->p[0].offset, r->n);
    for (uint32_t i = 0; i < r->n; i++) words[1 + i] = r->p[i].value;
    [cs->_w appendBytes:words length:4u * (1 + r->n)];
    cs_regs_relocs(cs, r, start + 1, 1);
}
// CP_CONTEXT_REG_BUNCH: (offset, value) pairs (fd_crb).
static void cs_crb(AdrenoCS *cs, const AdrenoRegs *r) {
    if (2u * r->n > A8XX_PKT7_COUNT_MASK) AdrenoDrawBug(@"CRB too long");
    uint64_t start = cs_dwords(cs);
    uint32_t words[1 + 2 * ADRENO_REGS_MAX];
    words[0] = a8xx_pkt7_hdr(A8XX_E_CP_CONTEXT_REG_BUNCH, 2u * r->n);
    for (uint32_t i = 0; i < r->n; i++) { words[1 + 2 * i] = r->p[i].offset; words[2 + 2 * i] = r->p[i].value; }
    [cs->_w appendBytes:words length:4u * (1 + 2 * r->n)];
    cs_regs_relocs(cs, r, start + 2, 2);
}
// CP_NON_CONTEXT_REG_BUNCH: 1, 0, then (offset, value) pairs (fd_ncrb, A7XX+).
static void cs_ncrb(AdrenoCS *cs, const AdrenoRegs *r) {
    if (2u + 2u * r->n > A8XX_PKT7_COUNT_MASK) AdrenoDrawBug(@"NCRB too long");
    uint64_t start = cs_dwords(cs);
    uint32_t words[3 + 2 * ADRENO_REGS_MAX];
    words[0] = a8xx_pkt7_hdr(A8XX_E_CP_NON_CONTEXT_REG_BUNCH, 2u + 2u * r->n);
    words[1] = 1;
    words[2] = 0;
    for (uint32_t i = 0; i < r->n; i++) { words[3 + 2 * i] = r->p[i].offset; words[4 + 2 * i] = r->p[i].value; }
    [cs->_w appendBytes:words length:4u * (3 + 2 * r->n)];
    cs_regs_relocs(cs, r, start + 4, 2);
}
// CP_EVENT_WRITE7 without a memory write (fd6 __event_write<A8XX>).
static void cs_event(AdrenoCS *cs, uint64_t event) {
    PKT7(cs, E(CP_EVENT_WRITE7), PF(CP_EVENT_WRITE7_0, EVENT, event) |
         PF(CP_EVENT_WRITE7_0, WRITE_SRC, E(EV_WRITE_USER_32B)) | PF(CP_EVENT_WRITE7_0, WRITE_DST, E(EV_DST_RAM)));
}
static void cs_wfi(AdrenoCS *cs) { cs_pkt7(cs, E(CP_WAIT_FOR_IDLE), NULL, 0); }
// fd6_set_render_mode: CP_SET_MARKER with A7XX (A6XX_CP_SET_MARKER_0) or A8XX layout.
#if defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX
static void cs_marker(AdrenoCS *cs, uint64_t mode) { PKT7(cs, E(CP_SET_MARKER), PF(A6XX_CP_SET_MARKER_0, MODE, mode)); }
#else
static void cs_marker(AdrenoCS *cs, uint64_t mode) { PKT7(cs, E(CP_SET_MARKER), PF(A8XX_CP_SET_MARKER_0, MODE, mode)); }
#endif
// The BR thread only (gallium fd6_emit_restore<A8XX>, Turnip tu7_set_thread_br_patchpoint). The kext ring selects
// CP_SET_THREAD_BOTH before CP_INDIRECT_BUFFER (compat/adreno-ib.c, as Linux a7xx/a8xx_submit), so a pass that opens
// a package runs on BV and BR until it selects BR itself: a pass that does not start with emit_restore starts with this.
static void cs_thread_br(AdrenoCS *cs) {
    PKT7(cs, E(CP_THREAD_CONTROL), PF(CP_THREAD_CONTROL_0, THREAD, E(CP_SET_THREAD_BR)) |
         PF(CP_THREAD_CONTROL_0, CONCURRENT_BIN_DISABLE, 1));
}
// A 64-byte aligned data chunk of `padded` bytes (zero after `length`); returns its data-area offset.
static uint64_t cs_data(AdrenoCS *cs, const void *bytes, uint64_t length, uint64_t padded) {
    if (padded < length || padded > ADRENO_IB_MAX_DATA) AdrenoDrawRefuse(@"%llu bytes of inline data exceed one package", padded);
    NSUInteger at = (cs->_data.length + ADRENO_IB_ALIGN - 1) & ~(NSUInteger)(ADRENO_IB_ALIGN - 1);
    [cs->_data setLength:at + (NSUInteger)padded];
    if (length) memcpy((char *)cs->_data.mutableBytes + at, bytes, (size_t)length);
    return at;
}
// An address field inside the data area (driver-table u64): data-space relocation, both halves.
static void cs_data_address(AdrenoCS *cs, uint64_t at, AdrenoAddr a) {
    cs_reloc(cs, ADRENO_SPACE_DATA, at, ADRENO_SPACE_DATA, at + 4, ADRENO_IB_HI_BITS_REG64, a);
}
