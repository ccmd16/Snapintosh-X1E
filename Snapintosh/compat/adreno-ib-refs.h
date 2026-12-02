/* SPDX-License-Identifier: MIT */
#pragma once

/* Address metadata from the first faulting A7xx render package. Texture matches cover level zero
 * of linear 2D views. The optional input checks read packed address tables, never their targets. */
enum ib_ref_kind {
    IB_REF_SHADER, IB_REF_UBO, IB_REF_TEXTURE, IB_REF_INDEX,
#if SNAP_ADRENO_IB_INPUT_REFS
    IB_REF_VERTEX = 4, IB_REF_DRIVER_POINTER = 5,
#endif
#if SNAP_ADRENO_IB_CHECKPOINTS >= 2
    IB_REF_COPY_SOURCE = 6, IB_REF_COPY_DESTINATION = 7,
#endif
};

struct ib_ref_state {
    uint32_t shader[2][3];     /* program base low/high and instruction length */
    uint32_t texture[3];       /* texture table base low/high and entry count */
#if SNAP_ADRENO_IB_INPUT_REFS
    uint32_t vertex[A8XX_REG_VFD_VERTEX_BUFFER_BASE__ARRAY_COUNT][3];
    uint32_t vertex_written[3];
    uint32_t fetch_slot[A8XX_REG_VFD_FETCH_INSTR_INSTR__ARRAY_COUNT], fetch_written;
    uint32_t fetch_count, fetch_count_written, driver_samples;
#endif
};

static void ib_ref_register(struct ib_ref_state *s, uint32_t reg, uint32_t value)
{
    switch (reg) {
    case A8XX_REG_SP_VS_BASE:         s->shader[0][0] = value; break;
    case A8XX_REG_SP_VS_BASE + 1:     s->shader[0][1] = value; break;
    case A8XX_REG_SP_VS_INSTR_SIZE:   s->shader[0][2] = value & A8XX_REG_SP_VS_INSTR_SIZE__VALUE__MASK; break;
    case A8XX_REG_SP_PS_BASE:         s->shader[1][0] = value; break;
    case A8XX_REG_SP_PS_BASE + 1:     s->shader[1][1] = value; break;
    case A8XX_REG_SP_PS_INSTR_SIZE:   s->shader[1][2] = value & A8XX_REG_SP_PS_INSTR_SIZE__VALUE__MASK; break;
    case A8XX_REG_SP_PS_TEXMEMOBJ_BASE:     s->texture[0] = value; break;
    case A8XX_REG_SP_PS_TEXMEMOBJ_BASE + 1: s->texture[1] = value; break;
    case A8XX_REG_SP_PS_TSIZE:              s->texture[2] = value & A8XX_REG_SP_PS_TSIZE__VALUE__MASK; break;
#if SNAP_ADRENO_IB_INPUT_REFS
    case A8XX_REG_VFD_CNTL_0:
        s->fetch_count = value & A8XX_REG_VFD_CNTL_0__FETCH_CNT__MASK;
        s->fetch_count_written = 1;
        break;
    default: {
        const uint32_t vertex = reg - A8XX_REG_VFD_VERTEX_BUFFER_BASE;
        const uint32_t stride = A8XX_REG_VFD_VERTEX_BUFFER_BASE__ARRAY_STRIDE;
        const uint32_t slot = vertex / stride, word = vertex % stride;
        if (slot < A8XX_REG_VFD_VERTEX_BUFFER_BASE__ARRAY_COUNT && word < 3) {
            s->vertex[slot][word] = value;
            s->vertex_written[word] |= UINT32_C(1) << slot;
        }
        const uint32_t fetch = reg - A8XX_REG_VFD_FETCH_INSTR_INSTR;
        const uint32_t step = A8XX_REG_VFD_FETCH_INSTR_INSTR__ARRAY_STRIDE;
        const uint32_t instr = fetch / step;
        if (instr < A8XX_REG_VFD_FETCH_INSTR_INSTR__ARRAY_COUNT && !(fetch % step)) {
            s->fetch_slot[instr] = (value & A8XX_REG_VFD_FETCH_INSTR_INSTR__IDX__MASK) >>
                                  A8XX_REG_VFD_FETCH_INSTR_INSTR__IDX__SHIFT;
            s->fetch_written |= UINT32_C(1) << instr;
        }
        break;
    }
#endif
    }
}

static void ib_ref_range(struct adreno_ib_fault_diag *d, enum ib_ref_kind kind, uint64_t base, uint64_t bytes)
{
    if (!base) return;
    uint64_t *maximum[] = {
        &d->shader_max, &d->ubo_max, &d->texture_max, &d->index_max,
#if SNAP_ADRENO_IB_INPUT_REFS
        &d->vertex_max,
#endif
#if SNAP_ADRENO_IB_CHECKPOINTS >= 2
        [IB_REF_COPY_SOURCE] = &d->copy_source_max, [IB_REF_COPY_DESTINATION] = &d->copy_destination_max,
#endif
    };
    if (base > *maximum[kind]) *maximum[kind] = base;
    if (d->far >= base && (d->far == base || d->far - base < bytes)) d->refs_matches |= UINT64_C(1) << kind;
}

static uint64_t ib_ref_address(uint32_t low, uint32_t high)
{
    return (uint64_t)high << 32 | low;
}

#if SNAP_ADRENO_IB_INPUT_REFS
static void ib_ref_vertex(struct adreno_ib_fault_diag *d, const struct ib_ref_state *s)
{
    if (!s->fetch_count_written || s->fetch_count > A8XX_REG_VFD_FETCH_INSTR_INSTR__ARRAY_COUNT) {
        d->input_refs_complete = 0;
        return;
    }
    if (!s->fetch_count) return;
    ++d->vertex_draws;
    const uint32_t programmed = s->vertex_written[0] & s->vertex_written[1] & s->vertex_written[2];
    uint32_t checked = 0;
    for (unsigned i = 0; i < s->fetch_count; ++i) {
        if (!(s->fetch_written & (UINT32_C(1) << i))) {
            d->input_refs_complete = 0;
            continue;
        }
        const unsigned slot = s->fetch_slot[i];
        const uint32_t bit = UINT32_C(1) << slot;
        if (checked & bit) continue;
        checked |= bit;
        if (!(programmed & bit)) {
            d->input_refs_complete = 0;
            continue;
        }
        const uint32_t *buf = s->vertex[slot];
        if (buf[2]) ib_ref_range(d, IB_REF_VERTEX, ib_ref_address(buf[0], buf[1]), buf[2]);
    }
}

/* AdrenoMetal graphics driver table (air2ir3/BINDING-ABI.md 3.2): 31 device addresses and a
 * zero tail. A regular UBO can have the same shape, so this reports candidates. The pointer
 * denotes a base only, so a match means the same 16 KiB page, not a resource extent. */
static void ib_ref_driver_table(struct adreno_ib_fault_diag *d, struct ib_ref_state *s,
                                uint64_t base, uint64_t bytes, uint32_t (*read)(void *, uint64_t), void *ctx)
{
    enum { DEVICE_SLOTS = 31, TABLE_BYTES = 384, MAX_SAMPLES = 64 };
    const uint64_t data = ADRENO_IB_ALIGN_UP(4ull * d->package_dwords);
    if (bytes != TABLE_BYTES || (base & (ADRENO_IB_ALIGN - 1)) ||
        base < d->package_va + data || base - d->package_va > d->package_bytes ||
        bytes > d->package_bytes - (base - d->package_va)) return;
    if (s->driver_samples == MAX_SAMPLES) {
        d->input_refs_complete = 0;
        return;
    }
    ++s->driver_samples;
    for (unsigned i = DEVICE_SLOTS * 8; i < TABLE_BYTES; i += 4)
        if (read(ctx, base + i)) return;
    ++d->driver_candidate_tables;
    for (unsigned i = 0; i < DEVICE_SLOTS; ++i) {
        const uint32_t lo = read(ctx, base + i * 8), hi = read(ctx, base + i * 8 + 4);
        const uint64_t pointer = ib_ref_address(lo, hi);
        if (!pointer) continue;
        ++d->driver_pointer_count;
        if (pointer > d->driver_pointer_max) d->driver_pointer_max = pointer;
        if (!ib_ref_pointer_mapped(ctx, pointer)) {
            if (!d->driver_pointer_unmapped) d->driver_first_unmapped = pointer;
            ++d->driver_pointer_unmapped;
        }
        if ((d->far >> 14) == (pointer >> 14)) d->refs_matches |= UINT64_C(1) << IB_REF_DRIVER_POINTER;
    }
}
#endif

static int ib_scan_refs(struct adreno_ib_fault_diag *d, uint32_t (*read)(void *, uint64_t), void *ctx)
{
    struct ib_ref_state s = {0};
    const uint64_t ib = d->package_va;
    const uint32_t words = (uint32_t)d->package_dwords;
#define WORD(i) read(ctx, ib + 4u * (i))
#define FIELD(v, f) (((v) & f##__MASK) >> f##__SHIFT)
    for (uint32_t at = 0; at < words;) {
        const uint32_t h = WORD(at), first = at + 1;
        uint32_t count;
        switch (h & 0xf0000000u) {
        case A8XX_E_CP_TYPE4_PKT: {
            const uint32_t reg = (h >> 8) & A8XX_PKT4_REG_MASK;
            count = h & A8XX_PKT4_COUNT_MASK;
            if (!count || count > words - first || h != a8xx_pkt4_hdr(reg, count)) return 0;
            for (uint32_t i = 0; i < count; ++i) ib_ref_register(&s, reg + i, WORD(first + i));
            break;
        }
        case A8XX_E_CP_TYPE7_PKT: {
            const uint32_t op = (h >> 16) & A8XX_PKT7_OPCODE_MASK;
            count = h & A8XX_PKT7_COUNT_MASK;
            if (count > words - first || h != a8xx_pkt7_hdr(op, count)) return 0;
            if (op == A8XX_E_CP_CONTEXT_REG_BUNCH) {
                if (!count || (count & 1)) return 0;
                for (uint32_t i = 0; i < count; i += 2) {
                    const uint32_t reg = WORD(first + i);
                    ib_ref_register(&s, reg, WORD(first + i + 1));
                }
            } else if (op == A8XX_E_CP_LOAD_STATE6_GEOM || op == A8XX_E_CP_LOAD_STATE6_FRAG) {
                if (count < 3) return 0;
                const uint32_t state = WORD(first);
                if (FIELD(state, A8XX_PKT_CP_LOAD_STATE6_0__STATE_TYPE) == A8XX_E_ST6_UBO &&
                    FIELD(state, A8XX_PKT_CP_LOAD_STATE6_0__STATE_SRC) == A8XX_E_SS6_DIRECT) {
                    const uint32_t units = FIELD(state, A8XX_PKT_CP_LOAD_STATE6_0__NUM_UNIT);
                    if (count != 3 + 2 * units) return 0;
                    for (uint32_t i = 0; i < units; ++i) {
                        const uint32_t low = WORD(first + 3 + 2 * i), high = WORD(first + 4 + 2 * i);
                        const uint64_t base = ib_ref_address(low, high & A8XX_DESC_A6XX_UBO_1__BASE_HI__MASK);
                        const uint64_t bytes = 16ull * FIELD(high, A8XX_DESC_A6XX_UBO_1__SIZE);
                        ib_ref_range(d, IB_REF_UBO, base, bytes);
#if SNAP_ADRENO_IB_INPUT_REFS
                        const uint32_t block = FIELD(state, A8XX_PKT_CP_LOAD_STATE6_0__STATE_BLOCK);
                        if (block == (op == A8XX_E_CP_LOAD_STATE6_GEOM ? A8XX_E_SB6_VS_SHADER : A8XX_E_SB6_FS_SHADER))
                            ib_ref_driver_table(d, &s, base, bytes, read, ctx);
#endif
                    }
                }
#if SNAP_ADRENO_IB_CHECKPOINTS >= 2
            } else if (op == A8XX_E_CP_MEMCPY) {
                if (count != 5) return 0;
                const uint64_t size = 4ull * WORD(first);
                const uint32_t src_lo = WORD(first + 1), src_hi = WORD(first + 2);
                const uint32_t dst_lo = WORD(first + 3), dst_hi = WORD(first + 4);
                if (!size) return 0;
                ++d->copy_packets;
                ib_ref_range(d, IB_REF_COPY_SOURCE, ib_ref_address(src_lo, src_hi), size);
                ib_ref_range(d, IB_REF_COPY_DESTINATION, ib_ref_address(dst_lo, dst_hi), size);
#endif
            } else if (op == A8XX_E_CP_DRAW_INDX_OFFSET) {
                if (count != 3 && count != 7) return 0;
                ++d->refs_draws;
#if SNAP_ADRENO_IB_INPUT_REFS
                ib_ref_vertex(d, &s);
#endif
                for (unsigned stage = 0; stage < 2; ++stage)
                    ib_ref_range(d, IB_REF_SHADER, ib_ref_address(s.shader[stage][0], s.shader[stage][1]),
                                 128ull * s.shader[stage][2]);
                if (count == 7) {
                    const uint32_t mode = WORD(first);
                    const uint32_t size = FIELD(mode, A8XX_PKT_CP_DRAW_INDX_OFFSET_0__INDEX_SIZE);
                    const uint64_t elem = size == A8XX_E_INDEX4_SIZE_32_BIT ? 4 : size == A8XX_E_INDEX4_SIZE_16_BIT ? 2 : 1;
                    const uint32_t base = first + A8XX_PKT_A5XX_CP_DRAW_INDX_OFFSET_INDX_BASE;
                    const uint32_t low = WORD(base), high = WORD(base + 1);
                    ib_ref_range(d, IB_REF_INDEX, ib_ref_address(low, high),
                                 elem * WORD(first + A8XX_PKT_A5XX_CP_DRAW_INDX_OFFSET_6));
                }
                const uint64_t table = ib_ref_address(s.texture[0], s.texture[1]);
                const uint64_t data = ADRENO_IB_ALIGN_UP(4ull * words), size = 64ull * s.texture[2];
                if (size && (table < ib + data || table - ib > d->package_bytes ||
                             size > d->package_bytes - (table - ib))) return 0;
                for (uint64_t pos = table; pos < table + size; pos += 64) {
                    const uint32_t low = read(ctx, pos + 16), high = read(ctx, pos + 20);
                    const uint32_t format = read(ctx, pos), dim = read(ctx, pos + 4), pitch = read(ctx, pos + 8);
                    uint64_t bytes = 0;
                    if (FIELD(format, A8XX_DESC_A6XX_TEX_MEMOBJ_0__TILE_MODE) == A8XX_E_TILE6_LINEAR &&
                        FIELD(pitch, A8XX_DESC_A6XX_TEX_MEMOBJ_2__TYPE) == A8XX_E_A6XX_TEX_2D)
                        bytes = (uint64_t)FIELD(dim, A8XX_DESC_A6XX_TEX_MEMOBJ_1__HEIGHT) *
                                 FIELD(pitch, A8XX_DESC_A6XX_TEX_MEMOBJ_2__PITCH);
                    ib_ref_range(d, IB_REF_TEXTURE,
                                 ib_ref_address(low & A8XX_DESC_A6XX_TEX_MEMOBJ_4__BASE_LO__MASK,
                                                high & A8XX_DESC_A6XX_TEX_MEMOBJ_5__BASE_HI__MASK), bytes);
                }
            }
            break;
        }
        default:
            return 0;
        }
        at = first + count;
    }
#undef FIELD
#undef WORD
    return 1;
}
