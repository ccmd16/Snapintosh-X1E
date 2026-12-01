// SPDX-License-Identifier: MIT
// Compute programs and dispatches: export checks, AdrenoComputeProgram, UBO and texture state, AdrenoComputePass.
// Part of AdrenoDrawCommands.m's translation unit, #included there in order; never compiled on its own.

// ================================================================================================================
// Compute programs and dispatches. Scope/failure inventory:
// docs/ADRENO-COMPUTE-EXECUTION-20261019.md. No entry-name whitelist or CPU shader fallback.
// ================================================================================================================
#define ADRENO_COMPUTE_SLOTS 8   // highest T#/UAV slot + 1 a compute binding may use (CoreImage: T#1, UAV0; MPS: T#0, UAV1)
// ADRENO_SETTINGS_ICONS: the CoreImage kernels iconservicesagent runs for the icons inside System Settings panes (icns
// device and display images, grey+alpha document icons, folder and Safari composites). Off: the binding contract,
// formats and packets below are exactly the ones every deployed plug-in has encoded.
#ifndef ADRENO_SETTINGS_ICONS
#define ADRENO_SETTINGS_ICONS 0
#endif
// ADRENO_CS_TABLES (needs ADRENO_SETTINGS_ICONS): CoreImage's compute state programmed the way Mesa programs every
// stage (turnip sp_xs_config, computerator a6xx) and this plug-in's fragment path does (emit_program_config):
// SP_CS_CONFIG NTEX = NSAMP = the kernel's T#/S# count (ir3 num_samp) and NUAV = its UAV count, with a sampler table of
// that many entries. Without it, CoreImage's single-input kernels sample T#1 under NTEX 1 / NSAMP 1, with NUAV 2 over
// a one-entry UAV table, and its multi-input kernels run with NTEX != NSAMP; Mesa's register database (a6xx.xml
// a6xx_sp_xs_config) notes the two fields "might be swapped", having only ever programmed them equal, in which case
// the highest T# of a multi-input kernel would lie outside the hardware's texture count. INFERRED from that
// comparison, not observed on hardware: the umbrella's tools/run-icon-pixels.py decides. MPS's T#0/S#0/UAV1 shape has
// num_samp 1 and two UAVs, so its packets are unchanged either way.
#ifndef ADRENO_CS_TABLES
#define ADRENO_CS_TABLES 0
#endif
#if ADRENO_CS_TABLES && !ADRENO_SETTINGS_ICONS
#error "ADRENO_CS_TABLES needs ADRENO_SETTINGS_ICONS"
#endif
#if ADRENO_CS_TABLES
// ADRENO_CS_TABLES=0 in a process's environment keeps the counts of a build without it, in that process only, so one
// boot can compare both encodings (the umbrella's icon-pixels check runs its probe each way) while every other process
// uses Mesa's counts. Read once per process.
static BOOL AdrenoCSTablesActive(void) {
    static BOOL active;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ const char *e=getenv("ADRENO_CS_TABLES"); active=!(e && !strcmp(e,"0")); });
    return active;
}
#endif
static uint64_t AdrenoComputeUBOMinimum(NSDictionary *v) {
    uint64_t minimum=AdrenoUBOMinBytes(v,0);
    BOOL used=NO;
    for (NSDictionary *binding in Bindings(v,@"ubo")) {
        if (binding[@"minimum_bytes"]) minimum=MAX(minimum,PU(binding,@"minimum_bytes"));
        if (PInt(binding,@"slot")==0 && Used(binding)) used=YES;
    }
    // A used UBO0 read only by ldc (CoreImage's ci_fill: no pushed block-0 range, no reflected extent) needs one vec4;
    // its descriptor spans the whole bound range (AdrenoBindingAddr) and the hardware bounds-checks reads past it.
    if (!minimum && used) minimum=16;
    if (!minimum || minimum>ADRENO_UBO_MAX_BYTES)
        AdrenoDrawRefuse(@"compute application UBO extent is absent or exceeds its descriptor");
    return minimum;
}

// The compute binding contract (docs/USERSPACE-GRAPHICS-20261019.md, v80 CoreImage compute shapes): one sampled float
// texture2d and one writable float texture2d, each at the slot equal to its Metal texture index, sampler0 and UBO0.
// MPS's image integral is T#0 / UAV1; CoreImage's generated kernels (iconservicesagent) are UAV0 / T#1. A generator
// (CoreImage's ci_fill) has the writable texture and UBO0 only: no sampled texture and no sampler (textureSlot -1).
#if !ADRENO_SETTINGS_ICONS
static void AdrenoComputeSlots(NSDictionary *v, NSInteger *textureSlot, NSInteger *imageSlot) {
    *textureSlot=*imageSlot=-1;
    BOOL sampler=NO,ubo=NO;
    for (NSDictionary *b in Bindings(v,nil)) {
        NSString *kind=b[@"kind"];
        NSInteger slot=PInt(b,@"slot"),index=PInt(b,@"metal_index");
        if (!BoundOrUsed(b) || !Used(b) || slot!=index || slot<0)
            AdrenoDrawRefuse(@"compute binding %@ is unused or its slot %ld differs from Metal index %ld",kind,(long)slot,(long)index);
        if ([kind isEqual:@"texture"]) {
            if (*textureSlot>=0 || slot>=ADRENO_COMPUTE_SLOTS || ![b[@"access"] isEqual:@"sample"] ||
                ![b[@"type"] isEqual:@"texture2d<float, sample>"])
                AdrenoDrawRefuse(@"compute requires one sampled float texture2d below texture(%d)",ADRENO_COMPUTE_SLOTS);
            *textureSlot=slot;
        } else if ([kind isEqual:@"storage_texture"]) {
            if (*imageSlot>=0 || slot>=ADRENO_COMPUTE_SLOTS || ![b[@"access"] isEqual:@"write"] ||
                ![b[@"type"] isEqual:@"texture2d<float, write>"])
                AdrenoDrawRefuse(@"compute requires one writable float texture2d below texture(%d)",ADRENO_COMPUTE_SLOTS);
            *imageSlot=slot;
        } else if ([kind isEqual:@"sampler"] && !sampler && slot==0) sampler=YES;
        else if ([kind isEqual:@"ubo"] && !ubo && slot==0) ubo=YES;
        else AdrenoDrawRefuse(@"compute has unsupported or duplicate binding %@",kind);
    }
    if (*imageSlot<0 || *textureSlot==*imageSlot || (*textureSlot>=0)!=sampler || !ubo)
        AdrenoDrawRefuse(@"compute binding contract is incomplete");
}
#endif

#if ADRENO_SETTINGS_ICONS
// The binding contract above, widened for iconservicesagent's CoreImage composites (srcOver of up to six inputs in
// one kernel): one writable float texture2d (UAV), any number of sampled float texture2ds and samplers, each at the
// slot equal to its Metal index (below ADRENO_COMPUTE_SLOTS), and UBO0. A kernel with one sampled texture and
// sampler 0, or a generator with neither, is "single": it keeps AdrenoComputeSlots' slots, checks and packets byte
// for byte, which is what runs on hardware today (MPS's T#0/UAV1 and CoreImage's T#1/UAV0).
typedef struct {
    NSInteger textureSlot, imageSlot;        // single: the sampled texture's T# (-1 for a generator); the UAV slot
    uint32_t textureMask, samplerMask;       // slots of the sampled textures and of the samplers
    uint32_t textureTable, samplerTable;     // 1 + the highest sampled texture / sampler slot (0 when none)
#if ADRENO_CS_TABLES
    uint32_t stateCount;                     // max(textureTable, samplerTable): ir3's num_samp, Mesa's NTEX and NSAMP
#endif
    BOOL multi;                              // more than one sampled texture, or a sampler other than sampler 0
} AdrenoComputeShape;
static void AdrenoComputeShapeOf(NSDictionary *v, AdrenoComputeShape *s) {
    memset(s,0,sizeof *s);
    s->textureSlot=s->imageSlot=-1;
    BOOL ubo=NO;
    for (NSDictionary *b in Bindings(v,nil)) {
        NSString *kind=b[@"kind"];
        NSInteger slot=PInt(b,@"slot"),index=PInt(b,@"metal_index");
        if (!BoundOrUsed(b) || !Used(b) || slot!=index || slot<0)
            AdrenoDrawRefuse(@"compute binding %@ is unused or its slot %ld differs from Metal index %ld",kind,(long)slot,(long)index);
        if ([kind isEqual:@"texture"]) {
            if (slot>=ADRENO_COMPUTE_SLOTS || (s->textureMask&(1u<<slot)) || ![b[@"access"] isEqual:@"sample"] ||
                ![b[@"type"] isEqual:@"texture2d<float, sample>"])
                AdrenoDrawRefuse(@"compute sampled textures must be float texture2ds at distinct slots below texture(%d)",ADRENO_COMPUTE_SLOTS);
            s->textureMask|=1u<<slot;
        } else if ([kind isEqual:@"storage_texture"]) {
            if (s->imageSlot>=0 || slot>=ADRENO_COMPUTE_SLOTS || ![b[@"access"] isEqual:@"write"] ||
                ![b[@"type"] isEqual:@"texture2d<float, write>"])
                AdrenoDrawRefuse(@"compute requires one writable float texture2d below texture(%d)",ADRENO_COMPUTE_SLOTS);
            s->imageSlot=slot;
        } else if ([kind isEqual:@"sampler"] && slot<ADRENO_COMPUTE_SLOTS && !(s->samplerMask&(1u<<slot))) {
            s->samplerMask|=1u<<slot;
        } else if ([kind isEqual:@"ubo"] && !ubo && slot==0) ubo=YES;
        else AdrenoDrawRefuse(@"compute has unsupported or duplicate binding %@",kind);
    }
    if (s->imageSlot<0 || (s->textureMask&(1u<<s->imageSlot)) || !s->textureMask!=!s->samplerMask || !ubo)
        AdrenoDrawRefuse(@"compute binding contract is incomplete");
    s->textureTable=s->textureMask ? 32u-(uint32_t)__builtin_clz(s->textureMask) : 0;
    s->samplerTable=s->samplerMask ? 32u-(uint32_t)__builtin_clz(s->samplerMask) : 0;
#if ADRENO_CS_TABLES
    s->stateCount=MAX(s->textureTable,s->samplerTable);
#endif
    s->multi=__builtin_popcount(s->textureMask)>1 || (s->samplerMask && s->samplerMask!=1u);
    if (!s->multi && s->textureMask) s->textureSlot=(NSInteger)__builtin_ctz(s->textureMask);
}
#import "../AdrenoMTLDevice.h"   // the part is #included from AdrenoMetal/AdrenoDrawCommands.m
// The kext's IB validator admits exactly one CS sampler unit per LOAD_STATE unless the AdrenoX2 publishes
// AdrenoIBComputeSamplers (built with ADRENO_IB_CS_SAMPLERS and booted with adreno_cs_samplers=1), and it refuses the
// whole package, failing the command buffer, rather than one dispatch. So a kernel needing more sampler units is
// encoded only when the property says the kext admits them; absent, as on every kext deployed so far, the limit is 1.
// A device method, so the host harnesses can stand in for a kext that publishes it.
@implementation AdrenoMTLDevice (AdrenoComputeSamplerUnits)
- (NSUInteger)adrenoComputeSamplerUnits {
    static const void *const key=&key;
    @synchronized (self) {
        NSNumber *cached=objc_getAssociatedObject(self,key);
        if (cached) return cached.unsignedIntegerValue;
        long long units=1;
        io_service_t port=[self acceleratorPort];
        CFTypeRef value=port ? IORegistryEntryCreateCFProperty(port,CFSTR("AdrenoIBComputeSamplers"),kCFAllocatorDefault,0) : NULL;
        if (value && CFGetTypeID(value)==CFNumberGetTypeID()) CFNumberGetValue((CFNumberRef)value,kCFNumberLongLongType,&units);
        if (value) CFRelease(value);
        if (units<1 || units>ADRENO_COMPUTE_SLOTS) units=1;
        objc_setAssociatedObject(self,key,@(units),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return (NSUInteger)units;
    }
}
@end
static NSUInteger AdrenoComputeSamplerUnits(id<MTLDevice> device) {
    return [(id)device respondsToSelector:@selector(adrenoComputeSamplerUnits)] ? [(AdrenoMTLDevice *)device adrenoComputeSamplerUnits] : 1;
}
#endif

static void AdrenoCheckComputeVariant(NSDictionary *v) {
    NSDictionary *sc=PDict(v,@"sidecar"), *ir3=PDict(sc,@"ir3"), *stats=PDict(ir3,@"stats");
    NSDictionary *constants=PDict(v,@"const_state"), *reflection=PDict(sc,@"reflection"), *info=PDict(v,@"info");
    NSDictionary *compute=PDict(v,@"cs");
    for (NSString *flag in @[@"force_linear_dispatch",@"round_robin_mode",@"local_size_variable"])
        if (PU(compute,flag)>1) AdrenoDrawRefuse(@"compute compiler flag %@ is not boolean",flag);
    NSArray *local=PArray(compute,@"local_size");
    if (local.count!=3) AdrenoDrawRefuse(@"compute local-size export shape");
    for (id value in local)
        if (![value isKindOfClass:[NSNumber class]] || [value doubleValue]!=floor([value doubleValue]) ||
            [value integerValue]<0 || [value unsignedLongLongValue]>1024 ||
            (!PU(compute,@"local_size_variable") && ![value unsignedLongLongValue]))
            AdrenoDrawRefuse(@"compute local-size export is invalid");
    if (![v[@"type"] isEqual:@"CS"] || ![reflection[@"stage"] isEqual:@"kernel"] ||
        ![sc[@"chip_id"] isEqual:@ADRENO_TARGET_CHIP_ID_STR] || PInt(sc,@"abi_version")!=6 ||
        PInt(reflection,@"abi_version")!=6 || PInt(stats,@"ubo_slots")!=ADRENO_UBO_SLOTS)
        AdrenoDrawRefuse(@"compute requires X2-90 CS reflection ABI 6");
    if (PInt(v,@"pvtmem_size") || PInt(PDict(ir3,@"pvtmem"),@"pvtmem_size") ||
        PInt(v,@"shared_size") || PInt(reflection,@"threadgroup_bytes") ||
        PInt(info,@"constant_data_offset") || PInt(reflection,@"constant_data_bytes"))
        AdrenoDrawRefuse(@"compute private/shared memory or constant-data allocation is not built");
    for (NSString *field in @[@"fb_read",@"has_kill",@"need_full_quad",@"need_pixlod",@"num_sampler_prefetch",
                              @"clip_mask",@"cull_mask",@"stream_outputs"])
        if (PInt(v,field)) AdrenoDrawRefuse(@"compute requires unsupported %@",field);
    NSArray *bindless=PArray(v,@"bindless");
    if (bindless.count!=4) AdrenoDrawRefuse(@"compute bindless export shape");
    for (NSNumber *b in bindless) if (b.integerValue) AdrenoDrawRefuse(@"compute bindless resources are not built");
    if (PArray(reflection,@"rt_lowering").count || PArray(reflection,@"render_targets").count ||
        PArray(reflection,@"varyings").count || PArray(v,@"outputs").count || AdrenoConstantSamplers(v).count)
        AdrenoDrawRefuse(@"compute attachment, varying or constant-sampler state is not built");
    for (NSString *key in @[@"rt_classes",@"texture_classes"])
        for (NSNumber *c in PArray(PDict(sc,@"key_inputs"),key))
            if (c.integerValue) AdrenoDrawRefuse(@"compute lowered texture/target classes are not built");
#if ADRENO_SETTINGS_ICONS
    // num_samp and ntex are the T# count, 1 + the highest sampled texture slot (0 for a generator); nsamp is 1 + the
    // highest sampler slot. For the single shape these are exactly the checks below.
    AdrenoComputeShape shape;
    AdrenoComputeShapeOf(v,&shape);
    if (PU(v,@"num_samp")!=shape.textureTable || PU(stats,@"nsamp")!=shape.samplerTable || PU(v,@"has_ssbo")!=1 ||
        PU(stats,@"ntex")!=shape.textureTable || PU(v,@"num_uavs")!=(uint64_t)shape.imageSlot+1)
        AdrenoDrawRefuse(@"compute requires sampled textures below T#%u, samplers below %u and one storage image at UAV %ld "
                         "(num_samp %llu nsamp %llu has_ssbo %llu ntex %llu num_uavs %llu)",shape.textureTable,shape.samplerTable,
                         (long)shape.imageSlot,PU(v,@"num_samp"),PU(stats,@"nsamp"),PU(v,@"has_ssbo"),PU(stats,@"ntex"),
                         PU(v,@"num_uavs"));
#else
    NSInteger textureSlot=-1,imageSlot=-1;
    AdrenoComputeSlots(v,&textureSlot,&imageSlot);
    // num_samp is the T# count (as SP_PS_TSIZE for fragments): ntex, 1 + the sampled texture's slot (0 for a generator).
    if (PU(v,@"num_samp")!=(uint64_t)(textureSlot+1) || PU(stats,@"nsamp")!=(textureSlot>=0 ? 1u : 0u) || PU(v,@"has_ssbo")!=1 ||
        PU(stats,@"ntex")!=(uint64_t)(textureSlot+1) || PU(v,@"num_uavs")!=(uint64_t)imageSlot+1)
        AdrenoDrawRefuse(@"compute requires one sampled texture at T#%ld, one storage image at UAV %ld and sampler0 "
                         "(num_samp %llu nsamp %llu has_ssbo %llu ntex %llu num_uavs %llu)",(long)textureSlot,(long)imageSlot,
                         PU(v,@"num_samp"),PU(stats,@"nsamp"),PU(v,@"has_ssbo"),PU(stats,@"ntex"),PU(v,@"num_uavs"));
#endif
    (void)AdrenoComputeUBOMinimum(v);
    if (PInt(constants,@"num_app_ubos")!=1 || PInt(constants,@"driver_params_ubo")!=1 ||
        PInt(constants,@"consts_ubo")!=-1 || PInt(constants,@"primitive_map_ubo")!=-1 ||
        PInt(constants,@"primitive_param_ubo")!=-1 || PInt(stats,@"driver_table_ubo")!=-1)
        AdrenoDrawRefuse(@"compute requires application UBO0 and driver-parameter UBO1 only");
    NSArray *drivers=PArray(ir3,@"driver_ubos");
    uint64_t doubleSize=PU(info,@"double_threadsize");
    // THREAD128 (MPS, most CoreImage kernels) or THREAD64 (CoreImage's Lanczos passes); emit_compute_program
    // programs SP_CS_CNTL_0 / WIE / WGE THREADSIZE from it and the driver ABI's subgroup size must agree.
    if (doubleSize>1 || drivers.count!=1) AdrenoDrawRefuse(@"compute requires the X2-90 THREAD64 or THREAD128 compiler variant");
    NSDictionary *driver=drivers[0];
    if (![driver[@"kind"] isEqual:@"driver_params"] || ![driver[@"struct"] isEqual:@"ir3_driver_params_cs"] ||
        PInt(driver,@"ubo")!=1 || PInt(driver,@"size_dwords")<11 || PInt(driver,@"size_dwords")>16 ||
        PInt(driver,@"subgroup_size")!=(64u<<doubleSize) || !PInt(v,@"need_driver_params"))
        AdrenoDrawRefuse(@"compute driver-parameter ABI is unsupported");
    NSInteger constlen=PInt(v,@"constlen");
    if (constlen<=0 || constlen>512 || constlen%4 || PInt(v,@"instrlen")<=0 || !PU(info,@"size") ||
        PInt(info,@"max_half_reg") < -1 || PInt(info,@"max_reg") < -1)
        AdrenoDrawRefuse(@"compute instruction, register or constant footprint is invalid");
    for (NSDictionary *range in PArray(constants,@"ubo_ranges")) {
        uint64_t start=PU(range,@"start"),end=PU(range,@"end"),offset=PU(range,@"offset");
        NSInteger block=PInt(range,@"block");
        if (PInt(range,@"bindless") || block<0 || block>1 || end<start || offset>16u*constlen ||
            end-start>16u*constlen-offset || (block==1 && end>64))
            AdrenoDrawRefuse(@"compute pushed UBO range is outside the supported allocation");
    }
    // shader_enums.h: LOCAL_INVOCATION_ID=42, WORKGROUP_ID=47. The current
    // export's sysval_regids dictionary lists graphics keys only; use inputs.
    NSMutableSet *inputs=[NSMutableSet set];
    for (NSDictionary *input in PArray(v,@"inputs")) {
        NSInteger slot=PInt(input,@"slot");
        if ((slot!=42 && slot!=47) || [inputs containsObject:@(slot)] || !PInt(input,@"sysval") ||
            PInt(input,@"half") || PInt(input,@"compmask")!=7 || PU(input,@"regid")>=INVALID_REG)
            AdrenoDrawRefuse(@"compute input slot %ld is not a supported full-width system value",(long)slot);
        [inputs addObject:@(slot)];
    }
    if (inputs.count!=2) AdrenoDrawRefuse(@"compute requires local and workgroup ID inputs");
}

@interface AdrenoComputeProgram ()
- (instancetype)initWithPipeline:(AdrenoComputePipelineState *)pipeline;
#if ADRENO_SETTINGS_ICONS
@property (nonatomic, readonly) AdrenoComputeShape shape;
#endif
@end
@implementation AdrenoComputeProgram
- (instancetype)initWithPipeline:(AdrenoComputePipelineState *)pipeline {
    if (!(self=[super init])) return nil;
    AdrenoShader *shader=pipeline.kernelCode;
    if (!shader.program || !shader.machineCode.length) AdrenoDrawRefuse(@"compute pipeline has no compiled program");
    AdrenoCheckComputeVariant(shader.program);
    _kernelProgram=shader.program;
#if ADRENO_SETTINGS_ICONS
    AdrenoComputeShapeOf(_kernelProgram,&_shape);
    _textureSlot=_shape.textureSlot; _imageSlot=_shape.imageSlot;
#else
    AdrenoComputeSlots(_kernelProgram,&_textureSlot,&_imageSlot);
#endif
    uint64_t size=PU(PDict(_kernelProgram,@"info"),@"size"),instructions=PU(_kernelProgram,@"instrlen");
    if (size!=shader.machineCode.length || size>(16u<<20) || instructions>((16u<<20)/128))
        AdrenoDrawRefuse(@"compute program extent differs from compiled bytes or exceeds 16 MiB");
    uint64_t fetch=128*instructions;
    uint64_t bytes=(MAX(size,fetch)+255)&~255ull;
    _codeBuffer=[[pipeline device] newBufferWithLength:(NSUInteger)bytes options:MTLResourceStorageModeShared];
    if (!_codeBuffer.contents || _codeBuffer.length<bytes) AdrenoDrawRefuse(@"compute shader code allocation failed");
    memset(_codeBuffer.contents,0,(size_t)bytes);
    memcpy(_codeBuffer.contents,shader.machineCode.bytes,shader.machineCode.length);
    _codeBuffer.label=@"Adreno compute code";
    return self;
}
@end

@implementation AdrenoComputePipelineState (AdrenoCompute)
- (AdrenoComputeProgram *)adrenoComputeProgram {
    static const void *const key=&key;
    @synchronized(self) {
        AdrenoComputeProgram *program=objc_getAssociatedObject(self,key);
        if (!program) {
            program=[[AdrenoComputeProgram alloc] initWithPipeline:self];
            objc_setAssociatedObject(self,key,program,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return program;
    }
}
@end

static uint32_t AdrenoComputeSysval(NSDictionary *v, NSInteger slot) {
    for (NSDictionary *input in PArray(v,@"inputs"))
        if (PInt(input,@"slot")==slot) return (uint32_t)PU(input,@"regid");
    AdrenoDrawRefuse(@"compute system value %ld is absent",(long)slot);
}

static void emit_compute_ubo(AdrenoCS *cs, uint32_t slot, AdrenoAddr address, uint64_t bytes) {
    if (slot>=ADRENO_UBO_SLOTS || !bytes || bytes>ADRENO_UBO_MAX_BYTES)
        AdrenoDrawRefuse(@"compute UBO extent or slot");
    uint64_t at=cs_dwords(cs);
    PKT7(cs,E(CP_LOAD_STATE6_FRAG),
        PF(CP_LOAD_STATE6_0,DST_OFF,slot)|PF(CP_LOAD_STATE6_0,STATE_TYPE,E(ST6_UBO))|
        PF(CP_LOAD_STATE6_0,STATE_SRC,E(SS6_DIRECT))|PF(CP_LOAD_STATE6_0,STATE_BLOCK,E(SB6_CS_SHADER))|
        PF(CP_LOAD_STATE6_0,NUM_UNIT,1),0,0,0,DF(A6XX_UBO_1,SIZE,(bytes+15)/16));
    cs_reloc(cs,ADRENO_SPACE_IB,at+4,ADRENO_SPACE_IB,at+5,ADRENO_IB_HI_BITS_DESC,address);
}

static void emit_compute_ubos(AdrenoCS *cs, NSDictionary *v, id<MTLDevice> device,
                              const AdrenoBufferBinding *binding, MTLSize groups, MTLSize threads) {
    if ((binding->buffer && binding->bytes) || (binding->bytes && (!binding->bytes.length || binding->offset)) ||
        (binding->buffer && binding->buffer.device!=device))
        AdrenoDrawRefuse(@"compute UBO0 has conflicting, empty or foreign binding state");
    // Alignment padding cannot turn an undersized API binding into valid data.
    // The bound comes from this program's reflection/pushed ranges.
    uint64_t bytes=0,minimum=AdrenoComputeUBOMinimum(v);
    if (binding->bytes && binding->bytes.length<minimum)
        AdrenoDrawRefuse(@"compute UBO0 provides %lu application bytes, program requires %llu",
                         (unsigned long)binding->bytes.length,minimum);
    AdrenoAddr app=AdrenoUBOBindingAddr(cs,device,binding,minimum,0,&bytes,@"compute UBO0" MIRROR_ARG(NULL));
    emit_compute_ubo(cs,0,app,bytes);
    // ir3_driver_params_cs (Mesa ir3_const.h): num_work_groups, work_dim,
    // base_group, subgroup_size, local_group_size, subgroup_id_shift, reserved.
    uint32_t subgroup=64u<<(unsigned)PU(PDict(v,@"info"),@"double_threadsize");
    uint32_t dimension=(groups.depth>1 || threads.depth>1)?3:(groups.height>1 || threads.height>1)?2:1;
    uint32_t driver[16]={(uint32_t)groups.width,(uint32_t)groups.height,(uint32_t)groups.depth,dimension,
                        0,0,0,subgroup,(uint32_t)threads.width,(uint32_t)threads.height,(uint32_t)threads.depth,
                        (uint32_t)__builtin_ctz(subgroup),0,0,0,0};
    uint64_t offset=cs_data(cs,driver,sizeof driver,sizeof driver);
    emit_compute_ubo(cs,1,AdrenoPackageAddr(offset,sizeof driver,ADRENO_IB_ALIGN_LOG2_UBO),sizeof driver);
}

// Compute texture formats (docs/USERSPACE-GRAPHICS-20261019.md): MPS's RGBA32Float, CoreImage's RGBA16Float
// intermediates and BGRA8 source/destination, and RGBA8.
static BOOL AdrenoComputeFormat(MTLPixelFormat f) {
    return f==MTLPixelFormatRGBA32Float || f==MTLPixelFormatRGBA16Float || f==MTLPixelFormatBGRA8Unorm ||
           f==MTLPixelFormatRGBA8Unorm;
}
#if ADRENO_SETTINGS_ICONS
// A sampled (read-only) compute texture may also have any float-sampleable format the fragment sampler encodes
// (AdrenoTexFormatOf: FMT6, swap, the format's own channel mapping and the sRGB decode bit, so an _sRGB texture reads
// linear values as Metal defines): CoreImage uploads icns and legacy images as RGBA8Unorm_sRGB and grey+alpha images
// as RG8Unorm or RG16Float. The writable side keeps the four formats the kext's storage-image check admits, and no
// sampled 32-bit float format other than MPS's RGBA32Float is added.
static BOOL AdrenoComputeSampledFormat(MTLPixelFormat f) {
    switch (f) {
        case MTLPixelFormatRGBA8Unorm_sRGB: case MTLPixelFormatBGRA8Unorm_sRGB:
        case MTLPixelFormatR8Unorm: case MTLPixelFormatRG8Unorm: case MTLPixelFormatA8Unorm:
        case MTLPixelFormatR16Float: case MTLPixelFormatRG16Float:
        case MTLPixelFormatR16Unorm: case MTLPixelFormatRG16Unorm: case MTLPixelFormatRGBA16Unorm:
        case MTLPixelFormatBGR10A2Unorm: case MTLPixelFormatRGB10A2Unorm:
            return YES;
        default: return AdrenoComputeFormat(f);
    }
}
#endif
static AdrenoAddr AdrenoComputeTextureWords(id<MTLTexture> texture, id<MTLDevice> device,
                                            BOOL writable, uint32_t words[16]) {
#if ADRENO_SETTINGS_ICONS
    if (![texture isKindOfClass:[IOGPUMetalTexture class]] || texture.device!=device ||
        ![texture respondsToSelector:@selector(adrenoGetLinearLayout:)] || texture.textureType!=MTLTextureType2D ||
        !(writable ? AdrenoComputeFormat(texture.pixelFormat) : AdrenoComputeSampledFormat(texture.pixelFormat)) ||
        texture.sampleCount!=1 || texture.mipmapLevelCount!=1 || texture.arrayLength!=1 || texture.depth!=1 ||
        (texture.usage!=MTLTextureUsageUnknown && !(texture.usage&(writable?MTLTextureUsageShaderWrite:MTLTextureUsageShaderRead)))) {
        if (writable)
            AdrenoDrawRefuse(@"compute requires a native single-level linear 2D RGBA32Float, RGBA16Float, BGRA8 or RGBA8 "
                             "writable texture (format %lu)",(unsigned long)texture.pixelFormat);
        AdrenoDrawRefuse(@"compute requires a native single-level linear 2D sampled texture of a float-sampleable format "
                         "(format %lu)",(unsigned long)texture.pixelFormat);
    }
#else
    if (![texture isKindOfClass:[IOGPUMetalTexture class]] || texture.device!=device ||
        ![texture respondsToSelector:@selector(adrenoGetLinearLayout:)] || texture.textureType!=MTLTextureType2D ||
        !AdrenoComputeFormat(texture.pixelFormat) || texture.sampleCount!=1 || texture.mipmapLevelCount!=1 ||
        texture.arrayLength!=1 || texture.depth!=1 ||
        (texture.usage!=MTLTextureUsageUnknown && !(texture.usage&(writable?MTLTextureUsageShaderWrite:MTLTextureUsageShaderRead))))
        AdrenoDrawRefuse(@"compute requires native single-level linear 2D RGBA32Float, RGBA16Float, BGRA8 or RGBA8 %@ texture (format %lu)",
                         writable?@"writable":@"sampled",(unsigned long)texture.pixelFormat);
#endif
    MTLTextureSwizzleChannels sw=texture.swizzle;
    if (sw.red!=MTLTextureSwizzleRed || sw.green!=MTLTextureSwizzleGreen ||
        sw.blue!=MTLTextureSwizzleBlue || sw.alpha!=MTLTextureSwizzleAlpha)
        AdrenoDrawRefuse(@"compute texture swizzles are not supported yet");
    AdrenoTexFormat format;
    if (!AdrenoTexFormatOf(texture.pixelFormat,&format)) AdrenoDrawBug(@"compute format %lu",(unsigned long)texture.pixelFormat);
    AdrenoLinearTextureLayout l={0};
    if (![(id<AdrenoLinearTexture>)texture adrenoGetLinearLayout:&l] || l.width!=texture.width ||
        l.height!=texture.height || l.format!=texture.pixelFormat || !l.width || !l.height ||
        l.width>16384 || l.height>16384 || l.allocationBytes!=AdrenoGPUBackingSize(texture) ||
        !l.rowBytes || l.rowBytes%64 || l.offset%64 || l.rowBytes<l.width*format.cpp || l.rowBytes>0xffffff/8 ||
        l.offset>l.allocationBytes || l.height>(l.allocationBytes-l.offset)/l.rowBytes)
        AdrenoDrawRefuse(@"compute texture layout is inconsistent, unaligned or outside its allocation "
                         "(%llux%llu row %llu offset %llu alloc %llu resource %llu, texture %lux%lu; %@)",
                         (unsigned long long)l.width,(unsigned long long)l.height,(unsigned long long)l.rowBytes,
                         (unsigned long long)l.offset,(unsigned long long)l.allocationBytes,
                         (unsigned long long)AdrenoGPUBackingSize(texture),
                         (unsigned long)texture.width,(unsigned long)texture.height,
                         [(id)texture respondsToSelector:@selector(adrenoLayoutDescription)] ?
                             [(id)texture performSelector:@selector(adrenoLayoutDescription)] : @"no layout description");
    uint64_t size=AdrenoLinearViewWords(words,&format,format.swiz,l.rowBytes,l.width,l.height,NO);
    // fdl6_view_init's a8xx storage descriptor: the texture descriptor with storage TYPE/DEPTH and the texture's own
    // FMT/SWAP/swizzle (turnip gives every colour-renderable non-depth format storage, BGRA8 included). For these
    // admitted nonarray views TYPE/DEPTH are 2D/1.
    if (writable) {
#if !(defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX)
        words[1]=DF(A8XX_TEX_MEMOBJ_1,TYPE,E(A6XX_TEX_2D))|DF(A8XX_TEX_MEMOBJ_1,DEPTH,1);
        words[3]=DF(A8XX_TEX_MEMOBJ_3,FMT,format.fmt)|DF(A8XX_TEX_MEMOBJ_3,SWAP,format.swap)|
            DF(A8XX_TEX_MEMOBJ_3,SWIZ_X,format.swiz[0])|DF(A8XX_TEX_MEMOBJ_3,SWIZ_Y,format.swiz[1])|
            DF(A8XX_TEX_MEMOBJ_3,SWIZ_Z,format.swiz[2])|DF(A8XX_TEX_MEMOBJ_3,SWIZ_W,format.swiz[3]);
#endif
    }
    return AdrenoResourceAddr(texture,l.offset,size,writable?ADRENO_IB_ACCESS_WRITE:ADRENO_IB_ACCESS_READ,
                              ADRENO_IB_ALIGN_LOG2_TEXTURE,writable?@"compute storage texture":@"compute sampled texture");
}

static void emit_compute_state_load(AdrenoCS *cs, uint32_t type, uint32_t block,
                                    uint32_t count, AdrenoAddr address) {
    uint64_t at=cs_dwords(cs);
    PKT7(cs,E(CP_LOAD_STATE6_FRAG),PF(CP_LOAD_STATE6_0,DST_OFF,0)|PF(CP_LOAD_STATE6_0,STATE_TYPE,type)|
         PF(CP_LOAD_STATE6_0,STATE_SRC,E(SS6_INDIRECT))|PF(CP_LOAD_STATE6_0,STATE_BLOCK,block)|
         PF(CP_LOAD_STATE6_0,NUM_UNIT,count),0,0);
    cs_reloc(cs,ADRENO_SPACE_IB,at+2,ADRENO_SPACE_IB,at+3,ADRENO_IB_HI_BITS_REG64,address);
}

// Tables of ntex T# and num_uavs UAV descriptors, null except the bound slots (AdrenoComputeSlots); MPS's T#0/UAV1
// tables are its one T# and two UAVs, unchanged. A generator (no sampled texture) loads one null T# and the default
// sampler, the packet shape every other kernel has; its shader samples neither.
static uint64_t AdrenoTableAlign(NSUInteger bytes) { uint64_t a=64; while (a<bytes) a<<=1; return a; }
#if ADRENO_SETTINGS_ICONS
// The sampler checks of the single shape (emit_compute_textures below), for each sampler a multi-input kernel names.
static void AdrenoComputeSamplerWords(id<MTLSamplerState> state, id<MTLDevice> device, uint32_t words[4]) {
    if (!state || state.device!=device || ![(id)state respondsToSelector:@selector(adrenoSamplerDescriptor)])
        AdrenoDrawRefuse(@"compute sampler is absent or belongs to another device");
    MTLSamplerDescriptor *descriptor=[(id)state adrenoSamplerDescriptor];
    BOOL (^filter)(MTLSamplerMinMagFilter)=^BOOL(MTLSamplerMinMagFilter f){
        return f==MTLSamplerMinMagFilterNearest || f==MTLSamplerMinMagFilterLinear; };
    BOOL (^clamp)(MTLSamplerAddressMode)=^BOOL(MTLSamplerAddressMode m){
        return m==MTLSamplerAddressModeClampToEdge || m==MTLSamplerAddressModeClampToZero; };
    if (!filter(descriptor.minFilter) || !filter(descriptor.magFilter) || descriptor.mipFilter!=MTLSamplerMipFilterNotMipmapped ||
        !clamp(descriptor.sAddressMode) || !clamp(descriptor.tAddressMode) || !clamp(descriptor.rAddressMode) ||
        descriptor.compareFunction!=MTLCompareFunctionNever || descriptor.maxAnisotropy!=1 || descriptor.lodAverage)
        AdrenoDrawRefuse(@"compute sampler requires nearest or linear clamping without mips, comparison or anisotropy");
    AdrenoSamplerWords(descriptor,words);
}
// A multi-input kernel (AdrenoComputeShape.multi): a T# table of shape.textureTable entries (each sampled slot
// relocated READ to its texture, the others null: T#0 is the null below CoreImage's T#1..N), a sampler table of
// shape.samplerTable entries (unnamed slots null) and the UAV table of the single shape. The sampler load carries
// shape.samplerTable units; more than the kext admits (AdrenoComputeSamplerUnits) is refused here, before any packet
// exists, so the dispatch is dropped (lenient) or raised (strict) instead of the kext refusing the whole package.
static void emit_compute_textures_multi(AdrenoCS *cs, id<MTLDevice> device, const AdrenoComputeBindings *b,
                                        AdrenoComputeProgram *program) {
    const AdrenoComputeShape s=program.shape;
    const NSInteger u=s.imageSlot;
    if (u<0 || u>=ADRENO_COMPUTE_SLOTS || !s.textureTable || s.textureTable>ADRENO_COMPUTE_SLOTS || !s.samplerTable ||
        s.samplerTable>ADRENO_COMPUTE_SLOTS || (s.textureMask&(1u<<u)))
        AdrenoDrawBug(@"compute multi-input shape T# %u samplers %u UAV %ld",s.textureTable,s.samplerTable,(long)u);
    const NSUInteger admitted=AdrenoComputeSamplerUnits(device);
    if (s.samplerTable>admitted)
        AdrenoDrawRefuse(@"compute kernel needs %u sampler units; the kext admits %lu (AdrenoIBComputeSamplers)",
                         s.samplerTable,(unsigned long)admitted);
    uint32_t textures[ADRENO_COMPUTE_SLOTS][16]={{0}},samplers[ADRENO_COMPUTE_SLOTS][4]={{0}},images[ADRENO_COMPUTE_SLOTS][16]={{0}};
    AdrenoAddr sources[ADRENO_COMPUTE_SLOTS]={{0}};
    const NSUInteger textureBytes=s.textureTable*sizeof textures[0],samplerBytes=s.samplerTable*sizeof samplers[0],
                     imageBytes=(NSUInteger)(u+1)*sizeof images[0];
#if ADRENO_CS_TABLES
    // NSAMP covers stateCount samplers (SP_CS_CONFIG, emit_compute_program), so the table behind SP_CS_SAMPLER_BASE
    // holds that many: the named ones, zeros above. The LOAD_STATE still carries samplerTable units, what the kext admits.
    if (s.stateCount<s.samplerTable || s.stateCount>ADRENO_COMPUTE_SLOTS)
        AdrenoDrawBug(@"compute multi-input state count %u (samplers %u)",s.stateCount,s.samplerTable);
    const NSUInteger samplerTableBytes=AdrenoCSTablesActive() ? s.stateCount*sizeof samplers[0] : samplerBytes;
#endif
    AdrenoAddr destination=AdrenoComputeTextureWords(b->textures[u],device,YES,images[u]);
    id<MTLTexture> dst=b->textures[u];
    for (uint32_t t=0;t<s.textureTable;t++) {
        if (!(s.textureMask&(1u<<t))) continue;
        sources[t]=AdrenoComputeTextureWords(b->textures[t],device,NO,textures[t]);
        id<MTLTexture> src=b->textures[t];
        if (sources[t].resourceID==destination.resourceID || (src.iosurface && src.iosurface==dst.iosurface) ||
            (src.buffer && src.buffer==dst.buffer))
            AdrenoDrawRefuse(@"compute sampled and writable textures must not share storage");
    }
    for (uint32_t k=0;k<s.samplerTable;k++)
        if (s.samplerMask&(1u<<k)) AdrenoComputeSamplerWords(b->samplers[k],device,samplers[k]);
    uint64_t ta=cs_data(cs,textures,textureBytes,AdrenoTableAlign(textureBytes));
#if ADRENO_CS_TABLES
    uint64_t sa=cs_data(cs,samplers,samplerTableBytes,AdrenoTableAlign(samplerTableBytes));
#else
    uint64_t sa=cs_data(cs,samplers,samplerBytes,AdrenoTableAlign(samplerBytes));
#endif
    uint64_t ua=cs_data(cs,images,imageBytes,AdrenoTableAlign(imageBytes));
    for (uint32_t t=0;t<s.textureTable;t++) if (s.textureMask&(1u<<t))
        cs_reloc(cs,ADRENO_SPACE_DATA,ta+64*(uint64_t)t+ADRENO_TEX_DESC_BASE_LO_OFF,
                 ADRENO_SPACE_DATA,ta+64*(uint64_t)t+ADRENO_TEX_DESC_BASE_HI_OFF,ADRENO_IB_HI_BITS_DESC,sources[t]);
    cs_reloc(cs,ADRENO_SPACE_DATA,ua+64*(uint64_t)u+ADRENO_TEX_DESC_BASE_LO_OFF,
             ADRENO_SPACE_DATA,ua+64*(uint64_t)u+ADRENO_TEX_DESC_BASE_HI_OFF,ADRENO_IB_HI_BITS_DESC,destination);
    AdrenoAddr tex=AdrenoPackageAddr(ta,textureBytes,ADRENO_IB_ALIGN_LOG2_TEXTURE);
#if ADRENO_CS_TABLES
    AdrenoAddr samp=AdrenoPackageAddr(sa,samplerTableBytes,ADRENO_IB_ALIGN_LOG2_TEXTURE);
#else
    AdrenoAddr samp=AdrenoPackageAddr(sa,samplerBytes,ADRENO_IB_ALIGN_LOG2_TEXTURE);
#endif
    AdrenoAddr uav=AdrenoPackageAddr(ua,imageBytes,ADRENO_IB_ALIGN_LOG2_TEXTURE);
    AdrenoRegs r;regs_reset(&r);
    REGADDR(&r,SP_CS_SAMPLER_BASE,0,0,samp);
    REGADDR(&r,SP_CS_TEXMEMOBJ_BASE,0,0,tex);
    REG32(&r,SP_CS_TSIZE,0,AF(SP_CS_TSIZE,VALUE,s.textureTable));
    REGADDR(&r,SP_CS_UAV_BASE,0,0,uav);
    REG32(&r,SP_CS_USIZE,0,AF(SP_CS_USIZE,VALUE,(uint32_t)u+1));
    cs_crb(cs,&r);
    emit_compute_state_load(cs,E(ST6_SHADER),E(SB6_CS_TEX),s.samplerTable,samp);
    emit_compute_state_load(cs,E(ST6_CONSTANTS),E(SB6_CS_TEX),s.textureTable,tex);
    emit_compute_state_load(cs,E(ST6_UAV),E(SB6_CS_SHADER),(uint32_t)u+1,uav);
}
#endif
static void emit_compute_textures(AdrenoCS *cs, id<MTLDevice> device, const AdrenoComputeBindings *b,
                                  AdrenoComputeProgram *program) {
#if ADRENO_SETTINGS_ICONS
    if (program.shape.multi) { emit_compute_textures_multi(cs,device,b,program); return; }
#endif
    const NSInteger t=program.textureSlot,u=program.imageSlot;
    if (t<-1 || u<0 || t>=ADRENO_COMPUTE_SLOTS || u>=ADRENO_COMPUTE_SLOTS || t>=ADRENO_DRAW_TEXTURE_SLOTS || u>=ADRENO_DRAW_TEXTURE_SLOTS)
        AdrenoDrawBug(@"compute slots T#%ld UAV %ld",(long)t,(long)u);
    uint32_t textures[ADRENO_COMPUTE_SLOTS][16]={{0}},sampler[4]={0},images[ADRENO_COMPUTE_SLOTS][16]={{0}};
    const NSUInteger tableTextures=(NSUInteger)(t<0 ? 1 : t+1);
    const NSUInteger textureBytes=tableTextures*sizeof textures[0],imageBytes=(NSUInteger)(u+1)*sizeof images[0];
    AdrenoAddr destination=AdrenoComputeTextureWords(b->textures[u],device,YES,images[u]);
    AdrenoAddr source={0};
    MTLSamplerDescriptor *descriptor;
    if (t>=0) {
        source=AdrenoComputeTextureWords(b->textures[t],device,NO,textures[t]);
        id<MTLTexture> src=b->textures[t],dst=b->textures[u];
        if (source.resourceID==destination.resourceID || (src.iosurface && src.iosurface==dst.iosurface) ||
            (src.buffer && src.buffer==dst.buffer))
            AdrenoDrawRefuse(@"compute sampled and writable textures must not share storage");
        id<MTLSamplerState> state=b->samplers[0];
        if (!state || state.device!=device || ![(id)state respondsToSelector:@selector(adrenoSamplerDescriptor)])
            AdrenoDrawRefuse(@"compute sampler0 is absent or belongs to another device");
        descriptor=[(id)state adrenoSamplerDescriptor];
    } else {
        static MTLSamplerDescriptor *standard;
        static dispatch_once_t once;
        dispatch_once(&once, ^{ standard=[MTLSamplerDescriptor new]; });   // nearest, clamp to edge, no mips
        descriptor=standard;
    }
    // Nearest or linear, clamp-to-edge or clamp-to-zero, either coordinate space (CoreImage: unnormalised linear,
    // clamp-to-edge; MPS: nearest clamp-to-zero). Compute textures are single-level: no mips, LOD averaging,
    // comparison or anisotropy.
    BOOL (^filter)(MTLSamplerMinMagFilter)=^BOOL(MTLSamplerMinMagFilter f){
        return f==MTLSamplerMinMagFilterNearest || f==MTLSamplerMinMagFilterLinear; };
    BOOL (^clamp)(MTLSamplerAddressMode)=^BOOL(MTLSamplerAddressMode m){
        return m==MTLSamplerAddressModeClampToEdge || m==MTLSamplerAddressModeClampToZero; };
    if (!filter(descriptor.minFilter) || !filter(descriptor.magFilter) || descriptor.mipFilter!=MTLSamplerMipFilterNotMipmapped ||
        !clamp(descriptor.sAddressMode) || !clamp(descriptor.tAddressMode) || !clamp(descriptor.rAddressMode) ||
        descriptor.compareFunction!=MTLCompareFunctionNever || descriptor.maxAnisotropy!=1 || descriptor.lodAverage)
        AdrenoDrawRefuse(@"compute sampler requires nearest or linear clamping without mips, comparison or anisotropy");
    AdrenoSamplerWords(descriptor,sampler);
    uint64_t ta=cs_data(cs,textures,textureBytes,AdrenoTableAlign(textureBytes));
#if ADRENO_CS_TABLES
    // NSAMP covers the T#/S# count (SP_CS_CONFIG, emit_compute_program), so the table behind SP_CS_SAMPLER_BASE holds
    // that many samplers: CoreImage's T#1 kernels get S#0 and a zero S#1. MPS (T#0) keeps its single entry, and the
    // LOAD_STATE keeps one unit, what a kext without AdrenoIBComputeSamplers admits.
    uint32_t samplerTable[ADRENO_COMPUTE_SLOTS][4]={{0}};
    memcpy(samplerTable[0],sampler,sizeof sampler);
    const NSUInteger samplerTableBytes=AdrenoCSTablesActive() ? tableTextures*sizeof samplerTable[0] : sizeof sampler;
    uint64_t sa=AdrenoCSTablesActive() ? cs_data(cs,samplerTable,samplerTableBytes,AdrenoTableAlign(samplerTableBytes))
                                       : cs_data(cs,sampler,sizeof sampler,64);
#else
    uint64_t sa=cs_data(cs,sampler,sizeof sampler,64);
#endif
    uint64_t ua=cs_data(cs,images,imageBytes,AdrenoTableAlign(imageBytes));
    if (t>=0)
        cs_reloc(cs,ADRENO_SPACE_DATA,ta+64*(uint64_t)t+ADRENO_TEX_DESC_BASE_LO_OFF,
                 ADRENO_SPACE_DATA,ta+64*(uint64_t)t+ADRENO_TEX_DESC_BASE_HI_OFF,ADRENO_IB_HI_BITS_DESC,source);
    cs_reloc(cs,ADRENO_SPACE_DATA,ua+64*(uint64_t)u+ADRENO_TEX_DESC_BASE_LO_OFF,
             ADRENO_SPACE_DATA,ua+64*(uint64_t)u+ADRENO_TEX_DESC_BASE_HI_OFF,ADRENO_IB_HI_BITS_DESC,destination);
    AdrenoAddr tex=AdrenoPackageAddr(ta,textureBytes,ADRENO_IB_ALIGN_LOG2_TEXTURE);
#if ADRENO_CS_TABLES
    AdrenoAddr samp=AdrenoPackageAddr(sa,samplerTableBytes,ADRENO_IB_ALIGN_LOG2_TEXTURE);
#else
    AdrenoAddr samp=AdrenoPackageAddr(sa,sizeof sampler,ADRENO_IB_ALIGN_LOG2_TEXTURE);
#endif
    AdrenoAddr uav=AdrenoPackageAddr(ua,imageBytes,ADRENO_IB_ALIGN_LOG2_TEXTURE);
    AdrenoRegs r;regs_reset(&r);
    REGADDR(&r,SP_CS_SAMPLER_BASE,0,0,samp);
    REGADDR(&r,SP_CS_TEXMEMOBJ_BASE,0,0,tex);
    REG32(&r,SP_CS_TSIZE,0,AF(SP_CS_TSIZE,VALUE,(uint32_t)tableTextures));
    REGADDR(&r,SP_CS_UAV_BASE,0,0,uav);
    REG32(&r,SP_CS_USIZE,0,AF(SP_CS_USIZE,VALUE,(uint32_t)u+1));
    cs_crb(cs,&r);
    // fd6_texture.cc programs table bases/counts before LOAD_STATE packets.
    emit_compute_state_load(cs,E(ST6_SHADER),E(SB6_CS_TEX),1,samp);
    emit_compute_state_load(cs,E(ST6_CONSTANTS),E(SB6_CS_TEX),(uint32_t)tableTextures,tex);
    // Non-bindless images: the complete UAV table, null below the bound slot.
    // This path is source-derived; packet encoding is not hardware proof.
    emit_compute_state_load(cs,E(ST6_UAV),E(SB6_CS_SHADER),(uint32_t)u+1,uav);
}

static void emit_compute_program(AdrenoCS *cs, AdrenoComputeProgram *program, MTLSize groups, MTLSize threads) {
    NSDictionary *v=program.kernelProgram,*info=PDict(v,@"info"),*compute=PDict(v,@"cs");
    AdrenoAddr code=AdrenoResourceAddr(program.codeBuffer,0,program.codeBuffer.length,ADRENO_IB_ACCESS_READ,
                                      ADRENO_IB_ALIGN_LOG2_SHADER,@"compute code");
    uint64_t subgroup=PInt(info,@"double_threadsize")?E(THREAD128):E(THREAD64);
    uint64_t constlen=PU(v,@"constlen");
    uint64_t constantMode=constlen<=128?E(CONSTLEN_128):constlen<=192?E(CONSTLEN_192):
                           constlen<=256?E(CONSTLEN_256):E(CONSTLEN_512);
    AdrenoRegs r;regs_reset(&r);
    REG32(&r,SP_UPDATE_CNTL,0,sp_update_all());
    REG32(&r,SP_CS_CONST_CONFIG,0,AFS(SP_CS_CONST_CONFIG,CONSTLEN,constlen)|AF(SP_CS_CONST_CONFIG,ENABLED,1));
#if ADRENO_CS_TABLES
    // NTEX = NSAMP = the T#/S# count and NUAV = the UAV count, as Mesa and emit_program_config program every stage. A
    // generator (no sampled texture) keeps 1 / 1: its tables still hold one null T# and the default sampler.
    if (AdrenoCSTablesActive()) {
        const uint32_t n=program.shape.textureMask ? program.shape.stateCount : 1u;
        REG32(&r,SP_CS_CONFIG,0,AF(SP_CS_CONFIG,ENABLED,1)|AF(SP_CS_CONFIG,NTEX,n)|AF(SP_CS_CONFIG,NSAMP,n)|
              AF(SP_CS_CONFIG,NUAV,(uint32_t)program.imageSlot+1));
    } else
#endif
    {
#if ADRENO_SETTINGS_ICONS
    // A multi-input kernel's T# and sampler counts, programmed as SP_PS_CONFIG and Mesa's fd6 compute state program
    // them. The single shape keeps the constant NTEX 1 / NSAMP 1 it has run with on hardware (unchanged, so its
    // packets stay byte-identical).
    if (program.shape.multi)
        REG32(&r,SP_CS_CONFIG,0,AF(SP_CS_CONFIG,ENABLED,1)|AF(SP_CS_CONFIG,NTEX,program.shape.textureTable)|
              AF(SP_CS_CONFIG,NSAMP,program.shape.samplerTable)|AF(SP_CS_CONFIG,NUAV,2));
    else
#endif
    REG32(&r,SP_CS_CONFIG,0,AF(SP_CS_CONFIG,ENABLED,1)|AF(SP_CS_CONFIG,NTEX,1)|
          AF(SP_CS_CONFIG,NSAMP,1)|AF(SP_CS_CONFIG,NUAV,2));
    }
    REG32(&r,SP_MODE_CNTL,0,AF(SP_MODE_CNTL,CONSTANT_DEMOTION_ENABLE,1)|AF(SP_MODE_CNTL,ISAMMODE,E(ISAMMODE_GL)));
    REG32(&r,TPL1_MODE_CNTL,0,AF(TPL1_MODE_CNTL,ISAMMODE,E(ISAMMODE_GL))|
          AF(TPL1_MODE_CNTL,TEXCOORDROUNDMODE,E(COORD_TRUNCATE))|AF(TPL1_MODE_CNTL,ARRAYCOORDROUNDMODE,E(COORD_TRUNCATE))|
          AF(TPL1_MODE_CNTL,NEARESTMIPSNAP,E(CLAMP_ROUND_TRUNCATE))|AF(TPL1_MODE_CNTL,DESTDATATYPEOVERRIDE,1)
#if !(defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX)
          | AF(TPL1_MODE_CNTL,CLAMP_DISABLE,1)
#endif
          );
    REG32(&r,SP_CS_CNTL_0,0,AF(SP_CS_CNTL_0,HALFREGFOOTPRINT,PInt(info,@"max_half_reg")+1)|
          AF(SP_CS_CNTL_0,FULLREGFOOTPRINT,PInt(info,@"max_reg")+1)|AF(SP_CS_CNTL_0,BRANCHSTACK,PU(v,@"branchstack_hw"))|
          AF(SP_CS_CNTL_0,THREADSIZE,subgroup)|AF(SP_CS_CNTL_0,COMPUTERRMODEEN,PU(compute,@"round_robin_mode"))|
          AF(SP_CS_CNTL_0,EARLYPREAMBLE,PU(v,@"early_preamble"))|AF(SP_CS_CNTL_0,MERGEDREGS,PU(v,@"mergedregs")));
    REG32(&r,SP_CS_INSTR_SIZE,0,AF(SP_CS_INSTR_SIZE,VALUE,PU(v,@"instrlen")));
    REG32(&r,SP_CS_PROGRAM_COUNTER_OFFSET,0,0);
    REGADDR(&r,SP_CS_BASE,0,0,code);
    REG32(&r,SP_CS_PVT_MEM_PARAM,0,0);REG64(&r,SP_CS_PVT_MEM_BASE,0,0);
    REG32(&r,SP_CS_PVT_MEM_SIZE,0,0);REG32(&r,SP_CS_PVT_MEM_STACK_OFFSET,0,0);REG32(&r,SP_CS_VGS_CNTL,0,0);
    REG32(&r,SP_CS_CNTL_1,0,AF(SP_CS_CNTL_1,SHARED_SIZE,1)|AF(SP_CS_CNTL_1,CONSTANTRAMMODE,constantMode));
    REG32(&r,SP_CS_HYSTERESIS,0,0);
    // A8xx's PS wave register has only VARYINGS; Mesa's generic THREAD64
    // initializer packs to zero for this XML generation.
    REG32(&r,SP_PS_WAVE_CNTL,0,0);
    REG32(&r,SP_CS_WIE_CNTL_0,0,AF(SP_CS_WIE_CNTL_0,WGIDCONSTID,AdrenoComputeSysval(v,47))|
          AF(SP_CS_WIE_CNTL_0,WGSIZECONSTID,INVALID_REG)|AF(SP_CS_WIE_CNTL_0,WGOFFSETCONSTID,INVALID_REG)|
          AF(SP_CS_WIE_CNTL_0,LOCALIDREGID,AdrenoComputeSysval(v,42)));
    REG32(&r,SP_CS_WIE_CNTL_1,0,AF(SP_CS_WIE_CNTL_1,LINEARLOCALIDREGID,INVALID_REG)|
          AF(SP_CS_WIE_CNTL_1,THREADSIZE,subgroup)|AF(SP_CS_WIE_CNTL_1,WORKITEMRASTORDER,
              PU(compute,@"force_linear_dispatch")?E(WORKITEMRASTORDER_LINEAR):E(WORKITEMRASTORDER_TILED)));
    uint64_t tileHeight=threads.height%8==0?3:threads.height%4==0?5:threads.height%2==0?9:17;
    REG32(&r,SP_CS_WGE_CNTL,0,AF(SP_CS_WGE_CNTL,LINEARLOCALIDREGID,INVALID_REG)|
          AF(SP_CS_WGE_CNTL,THREADSIZE,subgroup)|AF(SP_CS_WGE_CNTL,WORKGROUPRASTORDERZFIRSTEN,1)|
          AF(SP_CS_WGE_CNTL,WGTILEWIDTH,4)|AF(SP_CS_WGE_CNTL,WGTILEHEIGHT,tileHeight));
    uint32_t dimension=(groups.depth>1 || threads.depth>1)?3:(groups.height>1 || threads.height>1)?2:1;
    REG32(&r,SP_CS_NDRANGE_0,0,AF(SP_CS_NDRANGE_0,KERNELDIM,dimension)|
          AF(SP_CS_NDRANGE_0,LOCALSIZEX,threads.width-1)|AF(SP_CS_NDRANGE_0,LOCALSIZEY,threads.height-1)|
          AF(SP_CS_NDRANGE_0,LOCALSIZEZ,threads.depth-1));
    REG32(&r,SP_CS_NDRANGE_1,0,AF(SP_CS_NDRANGE_1,GLOBALSIZE_X,threads.width*groups.width));
    REG32(&r,SP_CS_NDRANGE_2,0,0);
    REG32(&r,SP_CS_NDRANGE_3,0,AF(SP_CS_NDRANGE_3,GLOBALSIZE_Y,threads.height*groups.height));
    REG32(&r,SP_CS_NDRANGE_4,0,0);
    REG32(&r,SP_CS_NDRANGE_5,0,AF(SP_CS_NDRANGE_5,GLOBALSIZE_Z,threads.depth*groups.depth));
    REG32(&r,SP_CS_NDRANGE_6,0,0);
    REG32(&r,SP_CS_KERNEL_GROUP_X,0,groups.width);REG32(&r,SP_CS_KERNEL_GROUP_Y,0,groups.height);
    REG32(&r,SP_CS_KERNEL_GROUP_Z,0,groups.depth);
    REG32(&r,SP_CS_NDRANGE_7,0,AF(SP_CS_NDRANGE_7,LOCALSIZEX,threads.width-1)|
          AF(SP_CS_NDRANGE_7,LOCALSIZEY,threads.height-1)|AF(SP_CS_NDRANGE_7,LOCALSIZEZ,threads.depth-1));
    cs_crb(cs,&r);
    // fd6_compute: activate direct configuration before loading constants.
    PKT7(cs,E(CP_SET_MODE),1);
}

void AdrenoComputeBindingsInit(AdrenoComputeBindings *bindings) { memset(bindings,0,sizeof *bindings); }

@implementation AdrenoComputePass {
    id<MTLDevice> _device;
    AdrenoCS *_cs;
    AdrenoComputeProgram *_program;
    BOOL _dispatched;
}
- (instancetype)initWithDevice:(id<MTLDevice>)device {
    if ((self=[super init])) {
        if (!device) AdrenoDrawRefuse(@"compute pass has no device");
        _device=device;_cs=[AdrenoCS new];
    }
    return self;
}
- (AdrenoComputeProgram *)programForPipeline:(id<MTLComputePipelineState>)pipeline {
    if (![pipeline isKindOfClass:[AdrenoComputePipelineState class]] || pipeline.device!=_device)
        AdrenoDrawRefuse(@"compute pipeline is absent or belongs to another device");
    return [(AdrenoComputePipelineState *)pipeline adrenoComputeProgram];
}
- (void)dispatchThreadgroups:(MTLSize)groups threadsPerThreadgroup:(MTLSize)threads
                    bindings:(const AdrenoComputeBindings *)bindings {
    if (_finished || _dispatched || !bindings) AdrenoDrawRefuse(@"compute pass accepts exactly one dispatch snapshot");
    if (!threads.width || !threads.height || !threads.depth || threads.width>1024 || threads.height>1024 ||
        threads.depth>1024 || threads.width*threads.height*threads.depth>1024 ||
        !groups.width || !groups.height || !groups.depth || groups.width>UINT32_MAX/threads.width ||
        groups.height>UINT32_MAX/threads.height || groups.depth>UINT32_MAX/threads.depth)
        AdrenoDrawRefuse(@"compute grid is empty or exceeds local/global hardware dimensions");
    AdrenoComputeProgram *program=[self programForPipeline:bindings->pipeline];
    NSDictionary *compute=PDict(program.kernelProgram,@"cs");
    NSArray *local=PArray(compute,@"local_size");
    if (!PU(compute,@"local_size_variable") &&
        ([local[0] unsignedLongLongValue]!=threads.width || [local[1] unsignedLongLongValue]!=threads.height ||
         [local[2] unsignedLongLongValue]!=threads.depth))
        AdrenoDrawRefuse(@"compute dispatch local size differs from the compiled fixed workgroup");
    AdrenoCS *cs=[AdrenoCS new];
    // BR first (cs_thread_br): these flushes precede emit_restore, which selects BR only after them.
    cs_thread_br(cs);
    // Clean previous render writes before restore invalidates CCU state. The
    // conservative full boundary also covers earlier compute/image stores.
    emit_flushes(cs,(AdrenoFlushes){.ccuColor=YES,.ccuDepth=YES,.cache=YES,.wfi=YES});
    emit_restore(cs,AdrenoZeroAddr());
    cs_marker(cs,E(RM6_COMPUTE));
    emit_compute_program(cs,program,groups,threads);
    emit_compute_ubos(cs,program.kernelProgram,_device,&bindings->buffers[0],groups,threads);
    emit_compute_textures(cs,_device,bindings,program);
    PKT7(cs,E(CP_EXEC_CS),0,(uint32_t)groups.width,(uint32_t)groups.height,(uint32_t)groups.depth);
    emit_flushes(cs,(AdrenoFlushes){.cache=YES,.invCache=YES,.invCche=YES,.wfi=YES});
    cs_pkt7(cs,E(CP_WAIT_MEM_WRITES),NULL,0);
    if (cs_dwords(cs)>ADRENO_IB_MAX_DWORDS || cs->_data.length>ADRENO_IB_MAX_DATA ||
        cs->_relocs.length/sizeof(AdrenoRelocDraft)>ADRENO_IB_MAX_RELOCS)
        AdrenoDrawRefuse(@"compute dispatch exceeds one IB package");
    _cs=cs;_program=program;_dispatched=YES;
}
- (void)finish { _finished=YES; }
- (BOOL)empty { return !_dispatched; }
- (void)enumerateResources:(void (^)(id resource,MTLResourceUsage usage))block {
    for (id resource in _cs->_usage) block(resource,[[_cs->_usage objectForKey:resource] unsignedIntegerValue]);
}
- (AdrenoCS *)adrenoCS { return _cs; }
@end
