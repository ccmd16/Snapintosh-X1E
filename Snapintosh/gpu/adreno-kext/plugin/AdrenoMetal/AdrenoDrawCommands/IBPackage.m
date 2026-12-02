// SPDX-License-Identifier: MIT
// The ADRENO_KCMD_IB package (AdrenoIBPackage): finished passes' streams gathered and encoded for submission.
// Part of AdrenoDrawCommands.m's translation unit, #included there in order; never compiled on its own.

// ================================================================================================================
// The ADRENO_KCMD_IB package (compat/adreno-submit.h)
// ================================================================================================================
@interface AdrenoRenderPass (Package)
- (AdrenoCS *)adrenoCS;
@end

static uint64_t AdrenoAlign64(uint64_t v) { return ADRENO_IB_ALIGN_UP(v); }

// The package keeps its passes' finished streams and copies each once, into the kernel reservation (C7): pass k's
// dwords follow the earlier passes' dwords, its data starts at the earlier data length rounded up to 64.
@implementation AdrenoIBPackage {
    NSMutableArray<AdrenoCS *> *_streams;
    NSMutableData *_bases;          // per stream: uint64_t word base, data base
    uint64_t _dwords, _dataLength;  // the dwords and data bytes the streams fill (the data of the last ends at _dataLength)
    NSMutableData *_relocs;
}
- (instancetype)initWithFillsBefore:(NSUInteger)fills {
    if ((self = [super init])) {
        _fillsBefore = fills;
        _streams = [NSMutableArray array]; _bases = [NSMutableData data]; _relocs = [NSMutableData data];
    }
    return self;
}
- (BOOL)canAppendPass:(id<AdrenoFinishedPass>)pass {
    AdrenoCS *cs = [pass adrenoCS];
    uint64_t dwords = _dwords + cs->_w.length / 4;
    uint64_t data = AdrenoAlign64(_dataLength) + AdrenoAlign64(cs->_data.length);
    uint64_t relocs = _relocs.length / sizeof(AdrenoRelocDraft) + cs->_relocs.length / sizeof(AdrenoRelocDraft);
    return pass.finished && dwords && dwords <= ADRENO_IB_MAX_DWORDS && data <= ADRENO_IB_MAX_DATA &&
           relocs <= ADRENO_IB_MAX_RELOCS;
}
- (void)appendPass:(id<AdrenoFinishedPass>)pass {
    if (![self canAppendPass:pass]) AdrenoDrawBug(@"pass does not fit its package");
    AdrenoCS *cs = [pass adrenoCS];
    uint64_t wordBase = _dwords;
    uint64_t dataBase = AdrenoAlign64(_dataLength);
    [_streams addObject:cs];
    const uint64_t bases[2] = {wordBase, dataBase};
    [_bases appendBytes:bases length:sizeof bases];
    _dwords = wordBase + cs->_w.length / 4;
    _dataLength = dataBase + cs->_data.length;
#if ADRENO_PERF_COUNTERS
    atomic_fetch_add(&gAdrenoPerfDwords, cs->_w.length / 4);
    if (![(id)pass isKindOfClass:[AdrenoRenderPass class]] && ![(id)pass isKindOfClass:[AdrenoPassSegment class]])
        atomic_fetch_add(&gAdrenoPerfOtherPasses, 1);
#endif
    const AdrenoRelocDraft *drafts = cs->_relocs.bytes;
    const NSUInteger count = cs->_relocs.length / sizeof *drafts, at = _relocs.length;
    [_relocs setLength:at + count * sizeof *drafts];          // one resize, then the shifted drafts in place
    AdrenoRelocDraft *out = (AdrenoRelocDraft *)((uint8_t *)_relocs.mutableBytes + at);
    for (NSUInteger i = 0; i < count; i++) {
        AdrenoRelocDraft d = drafts[i];
        d.lo += d.loSpace == ADRENO_SPACE_IB ? wordBase : dataBase;
        if (d.hiSpace != ADRENO_SPACE_NONE) d.hi += d.hiSpace == ADRENO_SPACE_IB ? wordBase : dataBase;
        if (d.kind == ADRENO_IB_RELOC_PACKAGE) d.offset += dataBase;
        out[i] = d;
    }
    _passCount++;
}
- (NSUInteger)commandBytes {
    return (NSUInteger)adreno_ib_command_bytes((uint32_t)_dwords, (uint32_t)AdrenoAlign64(_dataLength),
                                               (uint32_t)(_relocs.length / sizeof(AdrenoRelocDraft)));
}
- (void)encodeInto:(void *)destination capacity:(NSUInteger)capacity {
    const uint32_t ibDwords = (uint32_t)_dwords, dataBytes = (uint32_t)AdrenoAlign64(_dataLength);
    const uint32_t relocCount = (uint32_t)(_relocs.length / sizeof(AdrenoRelocDraft));
    const uint64_t dataOffset = adreno_ib_data_offset(ibDwords), packageBytes = adreno_ib_package_bytes(ibDwords, dataBytes);
    if (!destination || capacity != self.commandBytes || !ibDwords || ibDwords > ADRENO_IB_MAX_DWORDS ||
        dataBytes > ADRENO_IB_MAX_DATA || relocCount > ADRENO_IB_MAX_RELOCS)
        AdrenoDrawBug(@"package reservation or limits");
    // Written straight into the reservation (which IOGPU does not zero): header, IB dwords, zeros up to the data area,
    // data, zeros up to its 64-byte-aligned size, relocations. A builder bug below throws before the command buffer
    // commits, so a partly written reservation is never submitted.
    uint8_t *dst = destination;
    struct adreno_ib_command header = {{ADRENO_KCMD_IB, (uint32_t)capacity}, ADRENO_IB_COMMAND_VERSION, 0, ibDwords,
                                       dataBytes, relocCount, 0, {0, 0}};
    memcpy(dst, &header, sizeof header);
    uint8_t *p = dst + sizeof header;
    const uint64_t *bases = _bases.bytes;
    uint64_t dataEnd = 0;
    for (NSUInteger k = 0; k < _streams.count; k++) {
        AdrenoCS *cs = _streams[k];
        const uint64_t wordBase = bases[2 * k], dataBase = bases[2 * k + 1];
        memcpy(p + 4 * wordBase, cs->_w.bytes, cs->_w.length);
        memset(p + dataOffset + dataEnd, 0, (size_t)(dataBase - dataEnd));        // the rounding gap before this pass's data
        memcpy(p + dataOffset + dataBase, cs->_data.bytes, cs->_data.length);
        dataEnd = dataBase + cs->_data.length;
    }
    memset(p + 4 * (uint64_t)ibDwords, 0, (size_t)(dataOffset - 4 * (uint64_t)ibDwords));
    memset(p + dataOffset + dataEnd, 0, (size_t)(dataBytes - dataEnd));
    struct adreno_ib_reloc *out = (struct adreno_ib_reloc *)(p + packageBytes);
    // Every patched dword at most once: one bit per package dword (the bounds check comes first).
    uint64_t *targets = calloc((size_t)(packageBytes / 4 + 63) / 64, sizeof *targets);
    if (!targets) AdrenoDrawBug(@"reloc target map allocation");
#define ADRENO_TARGET_TAKEN(byte) ((targets[(byte) / 256] >> (((byte) / 4) % 64)) & 1)
#define ADRENO_TARGET_TAKE(byte) (targets[(byte) / 256] |= 1ull << (((byte) / 4) % 64))
    const AdrenoRelocDraft *drafts = _relocs.bytes;
    @try {
        for (uint32_t i = 0; i < relocCount; i++) {
            const AdrenoRelocDraft *d = &drafts[i];
            uint64_t lo = d->loSpace == ADRENO_SPACE_IB ? 4 * d->lo : dataOffset + d->lo;
            uint64_t hi = d->hiSpace == ADRENO_SPACE_NONE ? ADRENO_IB_RELOC_NO_HI
                        : d->hiSpace == ADRENO_SPACE_IB ? 4 * d->hi : dataOffset + d->hi;
            uint64_t offset = d->kind == ADRENO_IB_RELOC_PACKAGE ? dataOffset + d->offset : d->offset;
            // The kext's rules (adreno-submit.h), checked here so a builder bug never leaves the plug-in.
            uint32_t loWord, hiWord = 0;
            if (lo % 4 || lo + 4 > packageBytes || ADRENO_TARGET_TAKEN(lo)) AdrenoDrawBug(@"reloc %u lo target", i);
            ADRENO_TARGET_TAKE(lo);
            memcpy(&loWord, p + lo, 4);
            if (loWord & ~((1u << d->alignLog2) - 1)) AdrenoDrawBug(@"reloc %u lo placeholder %#x", i, loWord);
            if (hi != ADRENO_IB_RELOC_NO_HI) {
                if (hi % 4 || hi + 4 > packageBytes || ADRENO_TARGET_TAKEN(hi) || !d->hiBits || d->hiBits > 32)
                    AdrenoDrawBug(@"reloc %u hi target", i);
                ADRENO_TARGET_TAKE(hi);
                memcpy(&hiWord, p + hi, 4);
                if (hiWord & (uint32_t)((1ull << d->hiBits) - 1)) AdrenoDrawBug(@"reloc %u hi placeholder %#x", i, hiWord);
            }
            if (d->kind == ADRENO_IB_RELOC_PACKAGE && (offset > packageBytes || d->length > packageBytes - offset))
                AdrenoDrawBug(@"reloc %u package range", i);
            if (d->kind == ADRENO_IB_RELOC_ZERO && (offset > ADRENO_IB_ZERO_BYTES || d->length > ADRENO_IB_ZERO_BYTES - offset))
                AdrenoDrawBug(@"reloc %u zero-page range", i);
            struct adreno_ib_reloc row = {(uint32_t)lo, (uint32_t)hi, d->kind, d->access, d->alignLog2,
                                          d->hiSpace == ADRENO_SPACE_NONE ? 0 : d->hiBits, d->resourceID, offset, d->length};
            memcpy(&out[i], &row, sizeof row);          // the reservation is 4-aligned only
        }
    }
    @finally { free(targets); }
#undef ADRENO_TARGET_TAKEN
#undef ADRENO_TARGET_TAKE
}
@end
