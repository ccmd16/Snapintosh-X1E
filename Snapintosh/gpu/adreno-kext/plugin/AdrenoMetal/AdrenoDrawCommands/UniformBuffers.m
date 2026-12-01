// SPDX-License-Identifier: MIT
// Uniform buffers: staging arenas recycled across command buffers (policy: AdrenoStagingPolicy.h), the mirror
// slabs and per-command-buffer UBO mirror (ADRENO_UBO_MIRROR), and a draw's application and driver UBOs.
// Part of AdrenoDrawCommands.m's translation unit, #included there in order; never compiled on its own.

// UBO staging arenas recycled across command buffers (C3), sized and trimmed so that idle ones give back their GPU
// address space (docs/PLUGIN-ARENA-TRIM-20261021.md, A1-A19; the policy is AdrenoStagingPolicy.h). Every GPU mapping of
// every process shares one 3 GiB window, and idle arenas held it (128 per process before). An arena enters the pool only
// from a command buffer's completed handler with status Completed and no error (AdrenoStagingArenasRecycle), so the
// GPU no longer reads or writes it; one taker gets it under the lock. The pool owns one +1 reference per entry; the
// arenas it lets go (aged, capped, drained, refused) are released after the unlock, never under it. A timer on a
// private queue trims while the pool holds anything; memory pressure and a failed allocation drain it.
#define ADRENO_STAGING_TICK_NS 100000000ull
static os_unfair_lock gAdrenoStagingLock = OS_UNFAIR_LOCK_INIT;
static AdrenoStagingPool gAdrenoStagingPolicy;      // under gAdrenoStagingLock, as are the two flags
static BOOL gAdrenoStagingReady, gAdrenoStagingArmed;
static dispatch_source_t gAdrenoStagingTimer, gAdrenoStagingMemory;
static _Atomic uint64_t gAdrenoStagingNew, gAdrenoStagingReused, gAdrenoStagingPooled, gAdrenoStagingDropped;
static _Atomic uint64_t gAdrenoStagingLive, gAdrenoStagingLiveBytes, gAdrenoStagingPeak, gAdrenoStagingPeakBytes,
    gAdrenoStagingPeakPooled, gAdrenoStagingFailures, gAdrenoStagingRetries, gAdrenoStagingRetryOK, gAdrenoStagingFires,
    gAdrenoStagingContinued;
static uint64_t AdrenoStagingNow(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }
static void AdrenoStagingRaise(_Atomic uint64_t *peak, uint64_t value) {
    uint64_t seen = atomic_load(peak);
    while (value > seen && !atomic_compare_exchange_weak(peak, &seen, value)) {}
}
// The live gauge: one sentinel per arena, released with it (atomics only: it may run on any thread, under any lock).
@interface AdrenoStagingSentinel : NSObject { @public uint64_t _bytes; } @end
@implementation AdrenoStagingSentinel
- (void)dealloc { atomic_fetch_sub(&gAdrenoStagingLive, 1); atomic_fetch_sub(&gAdrenoStagingLiveBytes, _bytes); }
@end
static char kAdrenoStagingSentinel;
// Caller holds the lock: arm the timer when the pool holds anything, disarm it when it is empty (A6, A7).
static void AdrenoStagingTimerLocked(void) {
    BOOL want = adreno_staging_wants_timer(&gAdrenoStagingPolicy);
    if (!gAdrenoStagingTimer || want == gAdrenoStagingArmed) return;
    gAdrenoStagingArmed = want;
    dispatch_source_set_timer(gAdrenoStagingTimer, want ? dispatch_time(DISPATCH_TIME_NOW, (int64_t)ADRENO_STAGING_TICK_NS) :
                              DISPATCH_TIME_FOREVER, ADRENO_STAGING_TICK_NS, ADRENO_STAGING_TICK_NS / 4);
}
// Caller holds the lock.
static void AdrenoStagingReadyLocked(void) {
    if (gAdrenoStagingReady) return;
    adreno_staging_init(&gAdrenoStagingPolicy, adreno_staging_default_limits());
    gAdrenoStagingReady = YES;
}
// After the unlock: release what the pool let go.
static void AdrenoStagingReleaseVictims(AdrenoStagingVictims *v) {
    for (unsigned i = 0; i < v->count; i++) (void)CFBridgingRelease(v->item[i]);
    if (v->count) atomic_fetch_add(&gAdrenoStagingDropped, v->count);
    v->count = 0;
}
static void AdrenoStagingTick(void) {
    AdrenoStagingVictims v; v.count = 0;
    os_unfair_lock_lock(&gAdrenoStagingLock);
    if (gAdrenoStagingReady) adreno_staging_trim(&gAdrenoStagingPolicy, AdrenoStagingNow(), &v);
    AdrenoStagingTimerLocked();
    os_unfair_lock_unlock(&gAdrenoStagingLock);
    atomic_fetch_add(&gAdrenoStagingFires, 1);
    AdrenoStagingReleaseVictims(&v);
}
uint64_t AdrenoStagingRelieve(void) {
    AdrenoStagingVictims v; v.count = 0;
    os_unfair_lock_lock(&gAdrenoStagingLock);
    AdrenoStagingReadyLocked();
    uint64_t bytes = adreno_staging_drain(&gAdrenoStagingPolicy, AdrenoStagingNow(), &v);
    AdrenoStagingTimerLocked();
    os_unfair_lock_unlock(&gAdrenoStagingLock);
    AdrenoStagingReleaseVictims(&v);
    return bytes;
}
// The queue, the timer and the memory-pressure source exist only in a process that pools an arena (A7, A15).
static void AdrenoStagingSetUp(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_queue_t queue = dispatch_queue_create("org.snapintosh.adreno.staging",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
        dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
        dispatch_source_set_event_handler(timer, ^{ AdrenoStagingTick(); });
        dispatch_source_set_timer(timer, DISPATCH_TIME_FOREVER, ADRENO_STAGING_TICK_NS, ADRENO_STAGING_TICK_NS / 4);
        dispatch_activate(timer);
        dispatch_source_t memory = dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, 0,
                                                          DISPATCH_MEMORYPRESSURE_WARN | DISPATCH_MEMORYPRESSURE_CRITICAL, queue);
        if (memory) {
            dispatch_source_set_event_handler(memory, ^{ (void)AdrenoStagingRelieve(); });
            dispatch_activate(memory);
        }
        os_unfair_lock_lock(&gAdrenoStagingLock);
        gAdrenoStagingTimer = timer; gAdrenoStagingMemory = memory;
        os_unfair_lock_unlock(&gAdrenoStagingLock);
    });
}
BOOL AdrenoStagingRelieveAfterFailure(void) {
    atomic_fetch_add(&gAdrenoStagingFailures, 1);
    return AdrenoStagingRelieve() != 0;
}
void AdrenoStagingRetried(BOOL succeeded) {
    atomic_fetch_add(&gAdrenoStagingRetries, 1);
    if (succeeded) atomic_fetch_add(&gAdrenoStagingRetryOK, 1);
}
// The most recent pooled arena of exactly this device and length (A12), or nil.
static id<MTLBuffer> AdrenoStagingArenaTake(id<MTLDevice> device, uint64_t length) {
    os_unfair_lock_lock(&gAdrenoStagingLock);
    void *item = gAdrenoStagingReady ? adreno_staging_take(&gAdrenoStagingPolicy, (__bridge const void *)device, length,
                                                           AdrenoStagingNow()) : NULL;
    os_unfair_lock_unlock(&gAdrenoStagingLock);
    if (!item) return nil;
    atomic_fetch_add(&gAdrenoStagingReused, 1);
    return (__bridge_transfer id<MTLBuffer>)item;
}
// A new arena (the device's own allocation, which drains the pool and retries once if IOGPU refuses it), with its gauge
// sentinel. Not inlined: harness/ca-generic.m's independent gauge finds staging allocations by this caller's name.
__attribute__((noinline)) static id<MTLBuffer> AdrenoStagingArenaNew(id<MTLDevice> device, uint64_t length) {
    id<MTLBuffer> arena = [device newBufferWithLength:(NSUInteger)length options:MTLResourceStorageModeShared];
    if (!arena) return nil;
    atomic_fetch_add(&gAdrenoStagingNew, 1);
    AdrenoStagingSentinel *sentinel = [AdrenoStagingSentinel new];
    sentinel->_bytes = arena.length;
    objc_setAssociatedObject(arena, &kAdrenoStagingSentinel, sentinel, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    AdrenoStagingRaise(&gAdrenoStagingPeak, atomic_fetch_add(&gAdrenoStagingLive, 1) + 1);
    AdrenoStagingRaise(&gAdrenoStagingPeakBytes, atomic_fetch_add(&gAdrenoStagingLiveBytes, sentinel->_bytes) + sentinel->_bytes);
    return arena;
}
#if ADRENO_UBO_MIRROR && ADRENO_UBO_MIRROR_SLABS
// ---- mirror slabs (FAILURE-MODES.md R1-R7) ----------------------------------------------------------------------------
// Allocated on first need, at most ADRENO_UBO_MIRROR_SLABS_MAX per process, never released by the plug-in: no staging-pool
// age, cap or pressure rule applies to them (R3), so a frame after an idle gap reuses the same GPU memory instead of
// allocating new arenas (b12v16: SPTM UPDATE_DISJOINT_MULTIPAGE x13). A slab returns to its device's list only from a
// command buffer's clean completion (AdrenoStagingArenasRecycle below, R1); after an error it is released with the
// command buffer, like any arena, and its sentinel gives its count back so a later take may allocate a replacement.
#define ADRENO_UBO_MIRROR_SLAB_BYTES (1ull << 20)
#ifndef ADRENO_UBO_MIRROR_SLABS_MAX
#define ADRENO_UBO_MIRROR_SLABS_MAX 24u
#endif
static os_unfair_lock gAdrenoSlabLock = OS_UNFAIR_LOCK_INIT;
static NSMutableArray *gAdrenoSlabFree;              // free slabs, most recently returned last (under gAdrenoSlabLock)
static _Atomic uint64_t gAdrenoSlabLive, gAdrenoSlabAllocated, gAdrenoSlabTakes, gAdrenoSlabReturns, gAdrenoSlabExhausted;
static char kAdrenoSlabKey;
@interface AdrenoSlabSentinel : NSObject @end
@implementation AdrenoSlabSentinel
- (void)dealloc { atomic_fetch_sub(&gAdrenoSlabLive, 1); }
@end
static BOOL AdrenoIsMirrorSlab(id arena) { return arena && objc_getAssociatedObject(arena, &kAdrenoSlabKey) != nil; }
// A free slab of this device (LIFO), else a new one while fewer than the cap are alive, else nil (R2).
static id<MTLBuffer> AdrenoMirrorSlabTake(id<MTLDevice> device) {
    id<MTLBuffer> slab = nil;
    os_unfair_lock_lock(&gAdrenoSlabLock);
    for (NSUInteger i = gAdrenoSlabFree.count; i-- > 0;)
        if ([(id<MTLBuffer>)gAdrenoSlabFree[i] device] == device) { slab = gAdrenoSlabFree[i]; [gAdrenoSlabFree removeObjectAtIndex:i]; break; }
    os_unfair_lock_unlock(&gAdrenoSlabLock);
    if (slab) { atomic_fetch_add(&gAdrenoSlabTakes, 1); return slab; }
    if (atomic_fetch_add(&gAdrenoSlabLive, 1) >= ADRENO_UBO_MIRROR_SLABS_MAX) {
        atomic_fetch_sub(&gAdrenoSlabLive, 1);
        atomic_fetch_add(&gAdrenoSlabExhausted, 1);
        return nil;
    }
    // R5: shared storage, the default (write-back) CPU cache mode, as every staging arena has always had.
    slab = [device newBufferWithLength:(NSUInteger)ADRENO_UBO_MIRROR_SLAB_BYTES
                               options:MTLResourceStorageModeShared | MTLResourceCPUCacheModeDefaultCache];
    if (!slab || !slab.contents || slab.length < ADRENO_UBO_MIRROR_SLAB_BYTES) {
        atomic_fetch_sub(&gAdrenoSlabLive, 1);
        return nil;
    }
    slab.label = @"Adreno UBO mirror slab";
    objc_setAssociatedObject(slab, &kAdrenoSlabKey, [AdrenoSlabSentinel new], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    atomic_fetch_add(&gAdrenoSlabAllocated, 1);
    atomic_fetch_add(&gAdrenoSlabTakes, 1);
    return slab;
}
static void AdrenoMirrorSlabReturn(id<MTLBuffer> slab) {
    os_unfair_lock_lock(&gAdrenoSlabLock);
    if (!gAdrenoSlabFree) gAdrenoSlabFree = [NSMutableArray array];
    if ([gAdrenoSlabFree indexOfObjectIdenticalTo:slab] == NSNotFound) [gAdrenoSlabFree addObject:slab];
    os_unfair_lock_unlock(&gAdrenoSlabLock);
    atomic_fetch_add(&gAdrenoSlabReturns, 1);
}
void AdrenoMirrorSlabCounters(uint64_t out[5]) {
    out[0] = atomic_load(&gAdrenoSlabLive); out[1] = atomic_load(&gAdrenoSlabAllocated); out[2] = atomic_load(&gAdrenoSlabTakes);
    out[3] = atomic_load(&gAdrenoSlabReturns); out[4] = atomic_load(&gAdrenoSlabExhausted);
}
#endif
void AdrenoStagingArenasRecycle(NSArray *arenas) {
    if (!arenas.count) return;
#if ADRENO_UBO_MIRROR && ADRENO_UBO_MIRROR_SLABS
    // R1, R3: mirror slabs go back to their own list, never into the staging pool.
    NSMutableArray *staging = nil;
    for (id arena in arenas) {
        if (AdrenoIsMirrorSlab(arena)) AdrenoMirrorSlabReturn(arena);
        else { if (!staging) staging = [NSMutableArray array]; [staging addObject:arena]; }
    }
    if (!staging.count) return;
    arenas = staging;
#endif
    AdrenoStagingSetUp();
    // Each arena's +1 for the pool, its device and its length, read before the lock (A4).
    enum { BATCH = 32 };
    struct { void *item; const void *owner; uint64_t bytes; } batch[BATCH];
    AdrenoStagingVictims v; v.count = 0;
    uint64_t pooled = 0;
    NSUInteger at = 0, total = arenas.count;
    while (at < total) {
        unsigned n = 0;
        for (; at < total && n < BATCH; at++) {
            id<MTLBuffer> arena = arenas[at];
            batch[n].owner = (__bridge const void *)arena.device; batch[n].bytes = arena.length;
            batch[n].item = (__bridge_retained void *)arena;
            n++;
        }
        os_unfair_lock_lock(&gAdrenoStagingLock);
        AdrenoStagingReadyLocked();
        const uint64_t now = AdrenoStagingNow();
        for (unsigned i = 0; i < n; i++)
            pooled += (uint64_t)adreno_staging_put(&gAdrenoStagingPolicy, batch[i].item, batch[i].owner, batch[i].bytes,
                                                   now, &v);
        const uint64_t bytes = gAdrenoStagingPolicy.bytes;
        AdrenoStagingTimerLocked();
        os_unfair_lock_unlock(&gAdrenoStagingLock);
        AdrenoStagingRaise(&gAdrenoStagingPeakPooled, bytes);
        AdrenoStagingReleaseVictims(&v);
    }
    atomic_fetch_add(&gAdrenoStagingPooled, pooled);
}
NSArray *AdrenoFinishedPassArenas(id<AdrenoFinishedPass> pass) {
    AdrenoCS *cs = [pass adrenoCS];
    return cs->_arenas ?: @[];
}
id<MTLBuffer> AdrenoFinishedPassStagingCursor(id<AdrenoFinishedPass> pass, uint64_t *used) {
    AdrenoCS *cs = [pass adrenoCS];
    BOOL valid = cs && cs->_staging && cs->_stagingUsed <= cs->_staging.length && !(cs->_stagingUsed & 63);
    *used = valid ? cs->_stagingUsed : 0;
    return valid ? cs->_staging : nil;
}
// A new render pass of the same command buffer stages from where the previous pass stopped (A10): its slices start at
// `used` (64-byte aligned), above every slice of the earlier passes. The arena is already on the command buffer's
// recycle list (it came from an earlier pass's _arenas), so it is not listed again; the stream's usage map records it
// when it slices it, as for any arena.
void AdrenoPassContinueStaging(AdrenoRenderPass *pass, id<MTLBuffer> arena, uint64_t used) {
    AdrenoCS *cs = [pass adrenoCS];
    if (!cs || cs->_staging || !arena || used > arena.length || (used & 63)) return;
    cs->_staging = arena;
    cs->_stagingUsed = used;
    atomic_fetch_add(&gAdrenoStagingContinued, 1);
}
void AdrenoStagingCounters(uint64_t counters[4]) {
    counters[0] = atomic_load(&gAdrenoStagingNew); counters[1] = atomic_load(&gAdrenoStagingReused);
    counters[2] = atomic_load(&gAdrenoStagingPooled); counters[3] = atomic_load(&gAdrenoStagingDropped);
}
unsigned AdrenoStagingStatistics(uint64_t *out, unsigned capacity) {
    uint64_t v[21];
    v[0] = atomic_load(&gAdrenoStagingNew); v[1] = atomic_load(&gAdrenoStagingReused);
    v[2] = atomic_load(&gAdrenoStagingPooled); v[3] = atomic_load(&gAdrenoStagingDropped);
    v[4] = atomic_load(&gAdrenoStagingLive); v[5] = atomic_load(&gAdrenoStagingLiveBytes);
    v[6] = atomic_load(&gAdrenoStagingPeak); v[7] = atomic_load(&gAdrenoStagingPeakBytes);
    os_unfair_lock_lock(&gAdrenoStagingLock);
    const AdrenoStagingPool *p = &gAdrenoStagingPolicy;
    v[8] = p->count; v[9] = p->bytes; v[11] = p->aged; v[12] = p->capped; v[13] = p->drained; v[14] = p->drains;
    v[19] = p->refused;
    os_unfair_lock_unlock(&gAdrenoStagingLock);
    v[10] = atomic_load(&gAdrenoStagingPeakPooled);
    v[15] = atomic_load(&gAdrenoStagingFailures); v[16] = atomic_load(&gAdrenoStagingRetries);
    v[17] = atomic_load(&gAdrenoStagingRetryOK); v[18] = atomic_load(&gAdrenoStagingFires);
    v[20] = atomic_load(&gAdrenoStagingContinued);
    unsigned n = capacity < 21 ? capacity : 21;
    memcpy(out, v, n * sizeof *v);
    return n;
}

// The application UBO descriptors of one stage (RD.build_ib's CONST group over B.ubo_table without the driver
// UBOs, which plan-adreno-native-triangle.py loads separately at their own index, as Mesa does).
@interface IOGPUMetalDevice (AdrenoCopyCapability)
- (BOOL)adrenoBufferCopyAvailable;
@end

#if ADRENO_UBO_MIRROR
// ================================================================================================================
// The per-command-buffer UBO mirror (agents/gpu-perf FAILURE-MODES.md U1-U13).
// A constant buffer bound at an offset that is not 64-byte aligned (Core Animation binds its 256 KiB uniform buffer at
// 16-byte offsets for every draw) used to be copied inside the pass, draw by draw, each copy bracketed by CCU and UCHE
// cleans, invalidates and two WFIs. Instead, the command buffer keeps one mirror per (source, offset mod 64): a
// 64-byte-aligned arena region holding source[phase, end), copied once by a prelude stream placed before the first
// pass that reads it. A binding at offset o reads region + (o - phase), which is 64-byte aligned. A mirror lives until
// something in the command buffer may write its source (U1); then the next reader copies again.
// ================================================================================================================
#ifndef ADRENO_UBO_MIRROR_MAX_SOURCE
#define ADRENO_UBO_MIRROR_MAX_SOURCE ((1ull << 20) - 128)   // U6: a region (+ its zero tail) stays one poolable 1 MiB arena
#endif
#ifndef ADRENO_UBO_MIRROR_MAX_BYTES
#define ADRENO_UBO_MIRROR_MAX_BYTES (8ull << 20)            // U6: source bytes mirrored per command buffer
#endif
#ifndef ADRENO_UBO_MIRROR_MAX_COPIES
#define ADRENO_UBO_MIRROR_MAX_COPIES 256u                   // U9: one prelude stays far inside one package
#endif
static _Atomic uint64_t gAdrenoMirrorCopies, gAdrenoMirrorCopyBytes, gAdrenoMirrorReads, gAdrenoMirrorFallbacks,
    gAdrenoInPassStages, gAdrenoInPassStageBytes, gAdrenoMirrorDrops;
void AdrenoUBOMirrorCounters(uint64_t out[7]) {
    out[0] = atomic_load(&gAdrenoMirrorCopies); out[1] = atomic_load(&gAdrenoMirrorCopyBytes) >> 10;
    out[2] = atomic_load(&gAdrenoMirrorReads); out[3] = atomic_load(&gAdrenoMirrorFallbacks);
    out[4] = atomic_load(&gAdrenoInPassStages); out[5] = atomic_load(&gAdrenoInPassStageBytes) >> 10;
    out[6] = atomic_load(&gAdrenoMirrorDrops);
}
// T4: ADRENO_GPU_PERF_OFF=mirror in this process's own environment (the A16 timing tool's A/B) reads every unaligned
// constant buffer the old way. WindowServer has no such variable.
static BOOL AdrenoMirrorOn(void) {
    static BOOL on; static dispatch_once_t once;
    dispatch_once(&once, ^{ const char *off = getenv("ADRENO_GPU_PERF_OFF"); on = !(off && strstr(off, "mirror")); });
    return on;
}

// One region: source[_start, _start + _length) at _arena + _offset (64-byte aligned), then at least 16 zero bytes
// (U5). A binding at offset o reads _arena + _offset + (o - _start): 64-byte aligned when o = _start (mod 64).
@interface AdrenoUBOMirror : NSObject {
@public
    __weak id<MTLBuffer> _arena;     // U7: the streams that relocate it hold it; the table never keeps an arena alive
    uint64_t _offset, _start, _length;
    BOOL _full;                      // to the end of the source (a pointer argument's copy); else one binding's bytes
    __unsafe_unretained id _owner;   // U2: the pass whose prelude copies it, until that pass ends; then nil (everyone's)
}
@end
@implementation AdrenoUBOMirror
@end

// A command buffer's mirrors (U11: one table per command buffer, used on its encoding thread).
@interface AdrenoUBOMirrors : NSObject {
@public
    NSMapTable *_entries;            // source GPU backing (identity) -> NSMutableArray of AdrenoUBOMirror, newest last
    __weak id<MTLBuffer> _arena;     // the arena new regions are cut from
    uint64_t _arenaUsed, _bytes;     // bytes cut from it; source bytes mirrored in this command buffer
}
@end
@implementation AdrenoUBOMirrors
- (instancetype)init {
    if ((self = [super init]))
        _entries = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsStrongMemory | NSPointerFunctionsObjectPointerPersonality
                                         valueOptions:NSPointerFunctionsStrongMemory];
    return self;
}
@end
static char kAdrenoUBOMirrorsKey;
static AdrenoUBOMirrors *AdrenoMirrorsOf(id commandBuffer, BOOL create) {
    AdrenoUBOMirrors *t = commandBuffer ? objc_getAssociatedObject(commandBuffer, &kAdrenoUBOMirrorsKey) : nil;
    if (!t && create && commandBuffer) {
        t = [AdrenoUBOMirrors new];
        objc_setAssociatedObject(commandBuffer, &kAdrenoUBOMirrorsKey, t, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return t;
}
static void AdrenoMirrorsDropSource(AdrenoUBOMirrors *t, id source) {
    if (!t || !source || ![t->_entries objectForKey:source]) return;
    [t->_entries removeObjectForKey:source];
    atomic_fetch_add(&gAdrenoMirrorDrops, 1);
}
// U1(b)(c): a written texture whose storage is a buffer (or a view of one) writes that buffer too.
static void AdrenoMirrorsDropWritten(AdrenoUBOMirrors *t, id resource) {
    if (!t || !resource) return;
    AdrenoMirrorsDropSource(t, resource);
    AdrenoMirrorsDropSource(t, AdrenoGPUBacking(resource));
    if ([resource conformsToProtocol:@protocol(MTLTexture)]) {
        id<MTLTexture> x = resource;
        if (x.buffer) AdrenoMirrorsDropWritten(t, x.buffer);
        if (x.parentTexture) AdrenoMirrorsDropWritten(t, x.parentTexture);
    }
}
void AdrenoMirrorsWritten(id commandBuffer, id resource) {
    AdrenoMirrorsDropWritten(AdrenoMirrorsOf(commandBuffer, NO), resource);
}
void AdrenoMirrorsDropAll(id commandBuffer) {
    AdrenoUBOMirrors *t = AdrenoMirrorsOf(commandBuffer, NO);
    if (!t || !t->_entries.count) return;
    atomic_fetch_add(&gAdrenoMirrorDrops, t->_entries.count);
    [t->_entries removeAllObjects];
}

// What a render pass hands emit_app_ubos for one draw.
typedef struct {
    __unsafe_unretained AdrenoUBOMirrors *table;   // nil: no mirror (compute, or the switch is off)
    __unsafe_unretained id pass;
    __unsafe_unretained NSMutableArray *copies;    // @[source buffer, AdrenoUBOMirror, arena] this pass's prelude copies
    __unsafe_unretained NSMutableArray *arenas;    // arenas this pass took for regions (U7: listed once)
    BOOL off;                                      // U1(a)(b): this pass may write a buffer: the in-pass copy from here on
} AdrenoMirrorContext;
#define MIRROR_PARAM , const AdrenoMirrorContext *mc
#define MIRROR_ARG(x) , (x)

// U3: the binding's address inside a region of its source, creating the region (and its prelude copy) on first use.
// NO: the caller copies inside the pass, as before. `copy` and `padded` are the bytes the in-pass path would copy and
// the descriptor size it would give. U6, bytes never exceed the in-pass path's: a pointer argument (no AIR extent) is
// copied to the end of the buffer either way, and that region then serves every later binding of the source at or
// above its start in the same 16-byte phase mod 64 (Core Animation: one copy per command buffer); a binding with a
// known extent reuses any region that holds its bytes, else gets exactly its own bytes, copied in the prelude.
#ifndef ADRENO_UBO_MIRROR_SMALL_PER_SOURCE
#define ADRENO_UBO_MIRROR_SMALL_PER_SOURCE 32u              // regions of one binding kept for reuse, per source
#endif
static BOOL AdrenoMirrorAddr(id<MTLDevice> device, const AdrenoBufferBinding *binding, uint64_t copy, uint64_t padded,
                             BOOL pointer, NSString *what, const AdrenoMirrorContext *mc, AdrenoAddr *out) {
    if (!mc || !mc->table || mc->off || !AdrenoMirrorOn()) return NO;
    id<MTLBuffer> buffer = binding->buffer;
    id source = AdrenoGPUBacking(buffer);
    if (![source isKindOfClass:[IOGPUMetalResource class]] || ![(IOGPUMetalResource *)source resourceID]) return NO;
    const uint64_t length = buffer.length, o = binding->offset;
    if (length > [(IOGPUMetalResource *)source resourceSize] || o >= length || copy > length - o || (copy & 3) || !copy ||
        padded < copy || padded - copy > 15 || (pointer && length - o > ADRENO_UBO_MIRROR_MAX_SOURCE)) {
        atomic_fetch_add(&gAdrenoMirrorFallbacks, 1);
        return NO;
    }
    AdrenoUBOMirrors *t = mc->table;
    NSMutableArray *list = [t->_entries objectForKey:source];
    AdrenoUBOMirror *m = nil;
    id<MTLBuffer> arena = nil;
    for (AdrenoUBOMirror *e in list.reverseObjectEnumerator)
        if (o >= e->_start && !((o - e->_start) & 63) && o + copy <= e->_start + e->_length &&
            (!e->_owner || e->_owner == mc->pass)) {
            arena = e->_arena;
            if (arena) { m = e; break; }
        }
    if (!m) {
        const uint64_t bytes = pointer ? length - o : copy, region = (bytes + 16 + 63) & ~63ull;
        if (t->_bytes + bytes > ADRENO_UBO_MIRROR_MAX_BYTES || mc->copies.count >= ADRENO_UBO_MIRROR_MAX_COPIES) {
            atomic_fetch_add(&gAdrenoMirrorFallbacks, 1);
            return NO;
        }
        arena = t->_arena;
        if (!arena || t->_arenaUsed > arena.length || region > arena.length - t->_arenaUsed) {
#if ADRENO_UBO_MIRROR_SLABS
            // R2, R4: a slab of this device (allocated once, never released); none free and the cap reached, or a
            // region larger than a slab: the in-pass copy.
            arena = region <= ADRENO_UBO_MIRROR_SLAB_BYTES ? AdrenoMirrorSlabTake(device) : nil;
            if (!arena) {
                atomic_fetch_add(&gAdrenoMirrorFallbacks, 1);
                return NO;
            }
            [mc->arenas addObject:arena];       // R1: returned to the slab list when the command buffer completes cleanly
#else
            const uint64_t size = adreno_staging_class(region, 0);
            arena = adreno_staging_poolable(size) ? AdrenoStagingArenaTake(device, size) : nil;
            if (!arena) arena = AdrenoStagingArenaNew(device, size);
            if (!arena || !arena.contents || arena.length < region) {
                atomic_fetch_add(&gAdrenoMirrorFallbacks, 1);
                return NO;                       // U6: the in-pass copy still works without an arena
            }
            // Pooled after the command buffer completes (a larger one, which a region never needs, would be released
            // with the streams that relocate it).
            if (adreno_staging_poolable(arena.length)) [mc->arenas addObject:arena];
#endif
            t->_arena = arena; t->_arenaUsed = 0;
        }
        m = [AdrenoUBOMirror new];
        m->_arena = arena; m->_offset = t->_arenaUsed; m->_start = o; m->_length = bytes; m->_full = pointer;
        m->_owner = mc->pass;
        t->_arenaUsed += region; t->_bytes += bytes;
        memset((uint8_t *)arena.contents + m->_offset + bytes, 0, (size_t)(region - bytes));   // U5: the zero tail
        if (!list) { list = [NSMutableArray array]; [t->_entries setObject:list forKey:source]; }
        [list addObject:m];
        if (!pointer) {                          // keep the newest few one-binding regions of this source for reuse
            NSUInteger small = 0;
            for (AdrenoUBOMirror *e in list) small += !e->_full;
            for (NSUInteger i = 0; small > ADRENO_UBO_MIRROR_SMALL_PER_SOURCE && i < list.count;)
                if (!((AdrenoUBOMirror *)list[i])->_full) { [list removeObjectAtIndex:i]; small--; } else i++;
        }
        [mc->copies addObject:@[buffer, m, arena]];      // strong until the prelude is built (U7)
    }
    // o + padded <= _start + _length + 15 < the region's end: the descriptor stays inside the region and its zero tail.
    *out = AdrenoResourceAddr(arena, m->_offset + (o - m->_start), padded, ADRENO_IB_ACCESS_READ, ADRENO_IB_ALIGN_LOG2_UBO,
                              what);
    atomic_fetch_add(&gAdrenoMirrorReads, 1);
    return YES;
}
#else
#define MIRROR_PARAM
#define MIRROR_ARG(x)
#endif

// minimum: the bytes ir3's analysed ranges read (16-byte multiple). extent: the argument's Metal-visible size from AIR
// (air.buffer_size: a `constant T&` reads only sizeof(T)), 0 when unknown (a `constant T*`).
static AdrenoAddr AdrenoUBOBindingAddr(AdrenoCS *cs, id<MTLDevice> device, const AdrenoBufferBinding *binding,
                                      uint64_t minimum, uint64_t extent, uint64_t *bytes, NSString *what MIRROR_PARAM) {
    // Inline setBytes is already padded and aligned by cs_data.
    if (binding->bytes || !binding->buffer || binding->offset >= binding->buffer.length)
        return AdrenoBindingAddr(cs, binding, minimum, ADRENO_IB_ACCESS_READ, ADRENO_IB_ALIGN_LOG2_UBO,
                                 ADRENO_UBO_MAX_BYTES, bytes, what);
    uint64_t available = MIN((uint64_t)(binding->buffer.length - binding->offset), ADRENO_UBO_MAX_BYTES);
    if (!(binding->offset & 63) && !(available & 15))
        return AdrenoBindingAddr(cs, binding, minimum, ADRENO_IB_ACCESS_READ, ADRENO_IB_ALIGN_LOG2_UBO,
                                 ADRENO_UBO_MAX_BYTES, bytes, what);
    if (available < minimum || (binding->offset & 3) || (available & 3))
        AdrenoDrawRefuse(@"%@: staging requires an in-bounds dword-aligned source", what);
    if (![(id)device respondsToSelector:@selector(adrenoBufferCopyAvailable)] ||
        ![(IOGPUMetalDevice *)device adrenoBufferCopyAvailable])
        AdrenoDrawRefuse(@"%@: unaligned UBO staging requires AdrenoIBCopyABI=1", what);
    // Copy what the shader can read (docs/USERSPACE-GRAPHICS-20261019.md, "Speed: CoreAnimation uniforms staged by the
    // kilobyte"): the AIR extent when known, and never less than ir3's ranges; otherwise everything up to the end of the
    // buffer, as before. CoreAnimation binds a 256 KB uniform buffer at 16-byte offsets for every draw.
    uint64_t copy = extent ? MIN(available, MAX(minimum, (extent + 15) & ~15ull)) : available;
    uint64_t padded = (copy + 15) & ~15ull;
#if ADRENO_UBO_MIRROR
    AdrenoAddr mirrored;
    if (AdrenoMirrorAddr(device, binding, copy, padded, !extent, what, mc, &mirrored)) { *bytes = padded; return mirrored; }
    atomic_fetch_add(&gAdrenoInPassStages, 1);
    atomic_fetch_add(&gAdrenoInPassStageBytes, copy);
#endif
    // One shared arena per command stream instead of a new buffer per binding: 64-byte slices, a new arena only when the
    // current one is full (a pointer argument still copies up to the end of its buffer, about 200 KB for
    // CoreAnimation's). A render pass continues the arena its command buffer's previous pass ended with
    // (AdrenoPassContinueStaging). A new arena is the smallest of 64 KiB, 256 KiB and 1 MiB that holds the copy and is at
    // least 4 times the full one (docs/PLUGIN-ARENA-TRIM-20261021.md); it comes from the process's pool of arenas whose
    // command buffers completed (C3), else it is allocated; larger ones (one copy above 1 MiB) are never pooled.
    if (!cs->_staging || cs->_stagingUsed > cs->_staging.length || padded > cs->_staging.length - cs->_stagingUsed) {
        const uint64_t length = adreno_staging_class(padded, cs->_staging ? cs->_staging.length : 0);
        id<MTLBuffer> arena = adreno_staging_poolable(length) ? AdrenoStagingArenaTake(device, length) : nil;
        if (!arena) arena = AdrenoStagingArenaNew(device, length);
        cs->_staging = arena;
        cs->_stagingUsed = 0;
        if (!cs->_staging || !cs->_staging.contents) AdrenoDrawRefuse(@"%@: aligned staging allocation failed", what);
        if (adreno_staging_poolable(arena.length)) {
            if (!cs->_arenas) cs->_arenas = [NSMutableArray array];
            [cs->_arenas addObject:arena];
        }
    }
    const uint64_t slice = cs->_stagingUsed;
    cs->_stagingUsed = (slice + padded + 63) & ~63ull;
    // Zero from the copied bytes to the next slice: the descriptor's padding and the gap a fresh arena held as zeros (a
    // recycled arena holds earlier copies there).
    if (cs->_stagingUsed > slice + copy)
        memset((uint8_t *)cs->_staging.contents + slice + copy, 0, (size_t)(cs->_stagingUsed - slice - copy));
    AdrenoAddr source = AdrenoResourceAddr(binding->buffer, binding->offset, copy, ADRENO_IB_ACCESS_READ, 2, what);
    AdrenoAddr destination = AdrenoResourceAddr(cs->_staging, slice, padded, ADRENO_IB_ACCESS_READ | ADRENO_IB_ACCESS_WRITE,
                                               ADRENO_IB_ALIGN_LOG2_UBO, @"aligned UBO staging");
    // Read the buffer when the GPU executes this draw, including preceding GPU
    // writes. Copying its CPU contents while encoding would change Metal semantics.
    emit_flushes(cs, (AdrenoFlushes){.ccuColor=YES, .ccuDepth=YES, .cache=YES, .wfi=YES});
    cs_pkt7(cs, E(CP_WAIT_MEM_WRITES), NULL, 0);
    uint64_t at = cs_dwords(cs);
    PKT7(cs, E(CP_MEMCPY), (uint32_t)(copy / 4), 0, 0, 0, 0);
    cs_reloc(cs, ADRENO_SPACE_IB, at + 2, ADRENO_SPACE_IB, at + 3, ADRENO_IB_HI_BITS_REG64, source);
    cs_reloc(cs, ADRENO_SPACE_IB, at + 4, ADRENO_SPACE_IB, at + 5, ADRENO_IB_HI_BITS_REG64, destination);
    cs_pkt7(cs, E(CP_WAIT_MEM_WRITES), NULL, 0);
    cs_event(cs, E(CACHE_INVALIDATE7));
    cs_wfi(cs);
    cs_pkt7(cs, E(CP_CCHE_INVALIDATE), NULL, 0);
    *bytes = padded;
    return destination;
}

static void emit_app_ubos(AdrenoCS *cs, NSDictionary *v, BOOL vertex, const AdrenoBufferBinding *bindings,
                           id<MTLDevice> device MIRROR_PARAM) {
    NSInteger count = PInt(PDict(v, @"const_state"), @"num_app_ubos");
    AdrenoUBO ubos[ADRENO_UBO_SLOTS];
    memset(ubos, 0, sizeof ubos);
    NSString *stage = vertex ? @"vertex" : @"fragment";
    BOOL used[ADRENO_UBO_SLOTS] = {NO};
    for (NSDictionary *b in Bindings(v, @"ubo")) {
        if (!BoundOrUsed(b)) continue;
        NSInteger slot = PInt(b, @"slot"), index = PInt(b, @"metal_index");
        if (slot < 0 || slot >= count) AdrenoDrawRefuse(@"%@: UBO %ld is beyond the %ld descriptors ir3 loads", stage, (long)slot, (long)count);
        if (index < 0 || index >= (NSInteger)ADRENO_DRAW_BUFFER_SLOTS) AdrenoDrawRefuse(@"%@: buffer(%ld)", stage, (long)index);
        // A declared constant buffer the code never reads (reflection `used`: the AIR argument has no uses) that the draw
        // does not bind keeps no descriptor.
        if (!Used(b) && !bindings[index].buffer && !bindings[index].bytes) continue;
        NSString *what = [NSString stringWithFormat:@"%@ constant buffer(%ld)", stage, (long)index];
        NSNumber *extent = [b[@"minimum_bytes"] isKindOfClass:[NSNumber class]] ? b[@"minimum_bytes"] : nil;
        ubos[slot].addr = AdrenoUBOBindingAddr(cs, device, &bindings[index], (AdrenoUBOMinBytes(v, slot) + 15) & ~15ull,
                                               extent.longLongValue > 0 ? (uint64_t)extent.longLongValue : 0,
                                               &ubos[slot].bytes, what MIRROR_ARG(mc));
        ubos[slot].present = used[slot] = YES;
    }
    NSInteger dt = AdrenoDriverTableUBO(v);
    // v38 (com.apple.dock.extra): device buffers that are declared but never read. ir3.stats.driver_table_ubo is -1 when
    // the code reads no table (BINDING-ABI 3.2), and ir3 then loads no descriptor for it: nothing to write.
    if (dt != -1 && PInt(PDict(PDict(PDict(v, @"sidecar"), @"ir3"), @"stats"), @"driver_table_ubo") == -1) dt = -1;
    if (dt != -1) {
        if (dt >= count || used[dt]) AdrenoDrawRefuse(@"%@: driver table UBO %ld collides or is not loaded", stage, (long)dt);
        // B.driver_table: u64 VA of device buffer n at the binding's slot (a byte offset), zero elsewhere.
        uint8_t table[ADRENO_DRIVER_TABLE_BYTES] = {0};
        uint64_t at = cs_data(cs, table, sizeof table, sizeof table);
        for (NSDictionary *b in Bindings(v, @"device_buffer")) {
            if (!BoundOrUsed(b)) continue;
            NSInteger slot = PInt(b, @"slot"), index = PInt(b, @"metal_index");
            if (slot < 0 || slot % 8 || slot + 8 > (NSInteger)ADRENO_DRIVER_TABLE_BYTES || index < 0 ||
                index >= (NSInteger)ADRENO_DRAW_BUFFER_SLOTS)
                AdrenoDrawRefuse(@"%@: device buffer(%ld) at driver-table byte %ld", stage, (long)index, (long)slot);
            if (!Used(b) && !bindings[index].buffer && !bindings[index].bytes) continue;   // never read: 0
            uint64_t bytes = 0;
            NSString *what = [NSString stringWithFormat:@"%@ device buffer(%ld)", stage, (long)index];
            AdrenoAddr a = AdrenoBindingAddr(cs, &bindings[index], 1, ADRENO_IB_ACCESS_READ | ADRENO_IB_ACCESS_WRITE,
                                             ADRENO_IB_ALIGN_LOG2_VERTEX, UINT32_MAX, &bytes, what);
            if (a.kind == ADRENO_IB_RELOC_PACKAGE) a.access = ADRENO_IB_ACCESS_READ;   // setBytes copies are read-only
            cs_data_address(cs, at + (uint64_t)slot, a);
        }
        ubos[dt].present = YES;
        ubos[dt].bytes = ADRENO_DRIVER_TABLE_BYTES;
        ubos[dt].addr = AdrenoPackageAddr(at, ADRENO_DRIVER_TABLE_BYTES, ADRENO_IB_ALIGN_LOG2_UBO);
    }
    emit_ubo_load(cs, vertex, 0, ubos, (uint32_t)count);
}
// emit_app_ubos from the stage's plan: the same loop, checks and helpers over the decoded tables.
static void emit_app_ubos_planned(AdrenoCS *cs, const AdrenoStagePlan *p, BOOL vertex, const AdrenoBufferBinding *bindings,
                                  id<MTLDevice> device MIRROR_PARAM) {
    NSInteger count = p->uboCount;
    AdrenoUBO ubos[ADRENO_UBO_SLOTS];
    memset(ubos, 0, sizeof ubos);
    NSString *stage = vertex ? @"vertex" : @"fragment";
    BOOL used[ADRENO_UBO_SLOTS] = {NO};
    for (uint32_t k = 0; k < p->nUBO; k++) {
        const AdrenoPlanBuffer *b = &p->ubo[k];
        NSInteger slot = b->slot, index = b->index;
        if (slot < 0 || slot >= count) AdrenoDrawRefuse(@"%@: UBO %ld is beyond the %ld descriptors ir3 loads", stage, (long)slot, (long)count);
        if (index < 0 || index >= (NSInteger)ADRENO_DRAW_BUFFER_SLOTS) AdrenoDrawRefuse(@"%@: buffer(%ld)", stage, (long)index);
        if (!b->used && !bindings[index].buffer && !bindings[index].bytes) continue;
        NSString *what = AdrenoSlotName(vertex ? AdrenoSlotVertexUBO : AdrenoSlotFragmentUBO, index);
        ubos[slot].addr = AdrenoUBOBindingAddr(cs, device, &bindings[index], b->minBytes, b->extent, &ubos[slot].bytes, what
                                               MIRROR_ARG(mc));
        ubos[slot].present = used[slot] = YES;
    }
    NSInteger dt = p->driverTable;
    if (dt != -1) {
        if (dt >= count || used[dt]) AdrenoDrawRefuse(@"%@: driver table UBO %ld collides or is not loaded", stage, (long)dt);
        uint8_t table[ADRENO_DRIVER_TABLE_BYTES] = {0};
        uint64_t at = cs_data(cs, table, sizeof table, sizeof table);
        for (uint32_t k = 0; k < p->nDevice; k++) {
            const AdrenoPlanBuffer *b = &p->device[k];
            NSInteger slot = b->slot, index = b->index;
            if (slot < 0 || slot % 8 || slot + 8 > (NSInteger)ADRENO_DRIVER_TABLE_BYTES || index < 0 ||
                index >= (NSInteger)ADRENO_DRAW_BUFFER_SLOTS)
                AdrenoDrawRefuse(@"%@: device buffer(%ld) at driver-table byte %ld", stage, (long)index, (long)slot);
            if (!b->used && !bindings[index].buffer && !bindings[index].bytes) continue;   // never read: 0
            uint64_t bytes = 0;
            NSString *what = AdrenoSlotName(vertex ? AdrenoSlotVertexDevice : AdrenoSlotFragmentDevice, index);
            AdrenoAddr a = AdrenoBindingAddr(cs, &bindings[index], 1, ADRENO_IB_ACCESS_READ | ADRENO_IB_ACCESS_WRITE,
                                             ADRENO_IB_ALIGN_LOG2_VERTEX, UINT32_MAX, &bytes, what);
            if (a.kind == ADRENO_IB_RELOC_PACKAGE) a.access = ADRENO_IB_ACCESS_READ;   // setBytes copies are read-only
            cs_data_address(cs, at + (uint64_t)slot, a);
        }
        ubos[dt].present = YES;
        ubos[dt].bytes = ADRENO_DRIVER_TABLE_BYTES;
        ubos[dt].addr = AdrenoPackageAddr(at, ADRENO_DRIVER_TABLE_BYTES, ADRENO_IB_ALIGN_LOG2_UBO);
    }
    emit_ubo_load(cs, vertex, 0, ubos, (uint32_t)count);
}
// The stage's UBO tables as emit_app_ubos reads them; throws where reading the export throws.
static BOOL AdrenoDecodeStage(NSDictionary *v, AdrenoStagePlan *s) {
    s->uboCount = PInt(PDict(v, @"const_state"), @"num_app_ubos");
    s->nUBO = s->nDevice = 0;
    for (NSDictionary *b in Bindings(v, @"ubo")) {
        if (!BoundOrUsed(b)) continue;
        if (s->nUBO >= ADRENO_PLAN_BINDINGS) return NO;
        AdrenoPlanBuffer *e = &s->ubo[s->nUBO++];
        e->slot = PInt(b, @"slot"); e->index = PInt(b, @"metal_index"); e->used = Used(b);
        NSNumber *extent = [b[@"minimum_bytes"] isKindOfClass:[NSNumber class]] ? b[@"minimum_bytes"] : nil;
        e->extent = extent.longLongValue > 0 ? (uint64_t)extent.longLongValue : 0;
        e->minBytes = (AdrenoUBOMinBytes(v, e->slot) + 15) & ~15ull;
    }
    NSInteger dt = AdrenoDriverTableUBO(v);
    if (dt != -1 && PInt(PDict(PDict(PDict(v, @"sidecar"), @"ir3"), @"stats"), @"driver_table_ubo") == -1) dt = -1;
    s->driverTable = dt;
    if (dt != -1)
        for (NSDictionary *b in Bindings(v, @"device_buffer")) {
            if (!BoundOrUsed(b)) continue;
            if (s->nDevice >= ADRENO_PLAN_BINDINGS) return NO;
            AdrenoPlanBuffer *e = &s->device[s->nDevice++];
            e->slot = PInt(b, @"slot"); e->index = PInt(b, @"metal_index"); e->used = Used(b);
            e->extent = e->minBytes = 0;
        }
    return YES;
}

// The driver constant-data UBOs (Mesa fd6_const.cc fd6_emit_driver_ubo; plan-adreno-native-triangle.py): one
// separate CP_LOAD_STATE6 ST6_UBO per driver UBO at its own index, pointing into the stage's code buffer.
static void emit_driver_ubos(AdrenoCS *cs, NSDictionary *v, BOOL vertex, id<MTLBuffer> code) {
    NSDictionary *cs_ = PDict(v, @"const_state"), *info = PDict(v, @"info");
    for (NSDictionary *driver in PArray(PDict(PDict(v, @"sidecar"), @"ir3"), @"driver_ubos")) {
        if (![driver[@"kind"] isEqual:@"constant_data"]) AdrenoDrawRefuse(@"driver UBO %@", driver[@"kind"]);
        NSInteger slot = PInt(driver, @"ubo");
        uint64_t size = 16 * PU(driver, @"size_vec4"), offset = PU(info, @"constant_data_offset");
        if (slot != PInt(cs_, @"consts_ubo") || slot < PInt(cs_, @"num_app_ubos") || slot >= ADRENO_UBO_SLOTS ||
            !offset || offset % 16 || !size || offset + size > PU(info, @"size"))
            AdrenoDrawRefuse(@"driver constant data UBO %ld (%llu bytes at %llu) is inconsistent", (long)slot, size, offset);
        AdrenoUBO ubo = {YES, AdrenoResourceAddr(code, offset, size, ADRENO_IB_ACCESS_READ, ADRENO_IB_ALIGN_LOG2_UBO,
                                                 vertex ? @"vertex constant data" : @"fragment constant data"), size};
        emit_ubo_load(cs, vertex, (uint32_t)slot, &ubo, 1);
    }
}
