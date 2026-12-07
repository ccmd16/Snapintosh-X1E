/* SPDX-License-Identifier: MIT */
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static uint32_t acpi_u32(const uint8_t *p)
{
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static int acpi_eq(const void *a, const void *b, uint32_t n)
{
    return memcmp(a, b, n) == 0;
}

static int adt_name_is(const uint8_t *data, uint32_t bytes, const char *name)
{
    unsigned i = 0;
    while (i < bytes && name[i]) {
        if (data[i] != (uint8_t)name[i]) return 0;
        ++i;
    }
    return name[i] == '\0' && (i == bytes || data[i] == '\0');
}

static void vram_wr_le32(uint8_t *p, uint32_t v)
{
    p[0] = (uint8_t)(v & 0xffu);
    p[1] = (uint8_t)((v >> 8) & 0xffu);
    p[2] = (uint8_t)((v >> 16) & 0xffu);
    p[3] = (uint8_t)((v >> 24) & 0xffu);
}

static int vram_prop_prefix(const uint8_t name[32], const char *prefix)
{
    for (unsigned i = 0; prefix[i]; ++i) {
        if (i >= 32 || name[i] != (uint8_t)prefix[i]) return 0;
    }
    return 1;
}

static int vram_prop_suffix(const uint8_t name[32], const char *suffix)
{
    unsigned nlen = 0, slen = 0;
    while (nlen < 32 && name[nlen]) ++nlen;
    while (suffix[slen]) ++slen;
    if (nlen < slen) return 0;
    for (unsigned i = 0; i < slen; ++i) {
        if (name[nlen - slen + i] != (uint8_t)suffix[i]) return 0;
    }
    return 1;
}

static int vram_is_provider_prop(const uint8_t name[32])
{
    return vram_prop_prefix(name, "function-") ||
           vram_prop_suffix(name, "-parent") ||
           vram_prop_suffix(name, "-phandle") ||
           adt_name_is(name, 32, "msi-parent-controller") ||
           adt_name_is(name, 32, "amfm-managed-port-control") ||
           adt_name_is(name, 32, "usb-port");
}

static const char *prune_adt_dummy_vram(uint8_t *tree, uint32_t *bytes_io)
{
    if (!tree || !bytes_io || *bytes_io < 8) return "BAD ARGS";
    const uint32_t dt_bytes = *bytes_io;
    uint32_t remaining[32] = {1};
    uint32_t parent_nchildren_off[32] = {0};
    uint8_t path_state[32] = {0};
    unsigned depth = 0;
    int found = 0;
    uint32_t vram_start = 0, vram_end = 0, vram_parent_off = 0;
    int vram_has_phandle = 0;
    uint32_t vram_phandle = 0;
    const uint8_t *cursor = tree, *end = tree + dt_bytes;

    while (depth || remaining[0]) {
        if (!remaining[depth]) { --depth; continue; }
        --remaining[depth];
        if (end - cursor < 8) return "BAD TREE";
        const uint32_t node_start = (uint32_t)(cursor - tree);
        const uint32_t properties = acpi_u32(cursor);
        const uint32_t children = acpi_u32(cursor + 4);
        cursor += 8;

        const uint8_t pstate = depth ? path_state[depth - 1] : 0;
        const uint8_t *name_val = NULL;
        uint32_t name_len = 0;
        int has_phandle = 0, has_reg = 0, reg_zero16 = 0;
        uint32_t node_phandle = 0;

        for (uint32_t i = 0; i < properties; ++i) {
            if (end - cursor < 36) return "BAD TREE";
            const uint32_t length = acpi_u32(cursor + 32) & 0x7fffffffu;
            const uint32_t padded = (length + 3u) & ~3u;
            const uint8_t *value = cursor + 36;
            if ((uint64_t)(end - value) < padded) return "BAD TREE";
            if (adt_name_is(cursor, 32, "name")) {
                name_val = value;
                name_len = length;
            } else if (adt_name_is(cursor, 32, "AAPL,phandle") && length == 4) {
                has_phandle = 1;
                node_phandle = acpi_u32(value);
            } else if (adt_name_is(cursor, 32, "reg")) {
                has_reg = 1;
                if (length == 16) {
                    int all_zero = 1;
                    for (uint32_t j = 0; j < 16; ++j) {
                        if (value[j] != 0) { all_zero = 0; break; }
                    }
                    reg_zero16 = all_zero;
                }
            }
            cursor = value + padded;
        }

        uint8_t cur_state = 0;
        if (depth == 0) {
            cur_state = 1;
        } else if (pstate == 1 && name_val && name_len == 5 && acpi_eq(name_val, "vram", 5)) {
            if (found || children != 0 || !has_reg || !reg_zero16) return "UNEXPECTED";
            found = 1;
            vram_start = node_start;
            vram_end = (uint32_t)(cursor - tree);
            vram_parent_off = parent_nchildren_off[depth - 1];
            vram_has_phandle = has_phandle;
            vram_phandle = node_phandle;
        }

        if (children) {
            if (depth + 1u >= 32u) return "BAD TREE";
            path_state[depth] = cur_state;
            parent_nchildren_off[depth] = node_start + 4u;
            ++depth;
            remaining[depth] = children;
        }
    }

    if (!found) return "ABSENT";

    if (vram_has_phandle) {
        remaining[0] = 1;
        depth = 0;
        cursor = tree;
        while (depth || remaining[0]) {
            if (!remaining[depth]) { --depth; continue; }
            --remaining[depth];
            if (end - cursor < 8) return "BAD TREE";
            const uint32_t properties = acpi_u32(cursor);
            const uint32_t children = acpi_u32(cursor + 4);
            cursor += 8;
            for (uint32_t i = 0; i < properties; ++i) {
                if (end - cursor < 36) return "BAD TREE";
                const uint32_t length = acpi_u32(cursor + 32) & 0x7fffffffu;
                const uint32_t padded = (length + 3u) & ~3u;
                const uint8_t *value = cursor + 36;
                if ((uint64_t)(end - value) < padded) return "BAD TREE";
                if (length == 4 && vram_is_provider_prop(cursor) && acpi_u32(value) == vram_phandle) {
                    return "REFERENCED";
                }
                cursor = value + padded;
            }
            if (children) {
                if (depth + 1u >= 32u) return "BAD TREE";
                ++depth;
                remaining[depth] = children;
            }
        }
    }

    uint32_t cnt = acpi_u32(tree + vram_parent_off);
    if (!cnt) return "BAD PARENT";
    vram_wr_le32(tree + vram_parent_off, cnt - 1u);

    const uint32_t tail = dt_bytes - vram_end;
    for (uint32_t k = 0; k < tail; ++k) tree[vram_start + k] = tree[vram_end + k];
    const uint32_t new_bytes = dt_bytes - (vram_end - vram_start);
    for (uint32_t k = new_bytes; k < dt_bytes; ++k) tree[k] = 0;
    *bytes_io = new_bytes;
    return "OK";
}

static const char *patch_adt_srgb_gamut(uint8_t *tree, uint32_t *bytes_io, uint32_t max_bytes)
{
    if (!tree || !bytes_io || *bytes_io < 8 || *bytes_io > max_bytes) return "BAD ARGS";
    const uint32_t dt_bytes = *bytes_io;
    uint32_t remaining[32] = {1};
    unsigned depth = 0;
    const uint8_t *cursor = tree, *end = tree + dt_bytes;

    while (depth || remaining[0]) {
        if (!remaining[depth]) { --depth; continue; }
        --remaining[depth];
        if (end - cursor < 8) return "BAD TREE";
        const uint32_t properties = acpi_u32(cursor);
        const uint32_t children = acpi_u32(cursor + 4);
        cursor += 8;

        int is_product = 0;
        int gamut_found = 0;
        uint32_t gamut_len_off = 0;
        uint32_t gamut_raw_len = 0;
        uint32_t gamut_val_off = 0;

        for (uint32_t i = 0; i < properties; ++i) {
            if (end - cursor < 36) return "BAD TREE";
            const uint32_t raw_len = acpi_u32(cursor + 32);
            const uint32_t length = raw_len & 0x7fffffffu;
            const uint32_t padded = (length + 3u) & ~3u;
            const uint8_t *value = cursor + 36;
            if ((uint64_t)(end - value) < padded) return "BAD TREE";
            if (adt_name_is(cursor, 32, "name") && length == 8 && acpi_eq(value, "product", 8)) {
                is_product = 1;
            } else if (adt_name_is(cursor, 32, "artwork-display-gamut")) {
                gamut_found = 1;
                gamut_len_off = (uint32_t)(cursor + 32 - tree);
                gamut_raw_len = raw_len;
                gamut_val_off = (uint32_t)(value - tree);
            }
            cursor = value + padded;
        }

        if (depth == 1 && is_product && gamut_found) {
            const uint32_t length = gamut_raw_len & 0x7fffffffu;
            if (length == 5 && acpi_eq(tree + gamut_val_off, "sRGB", 5)) return "ALREADY_SRGB";
            if (length == 3 && acpi_eq(tree + gamut_val_off, "P3", 3)) {
                if (dt_bytes + 4u > max_bytes) return "NO_SPACE";
                const uint32_t tail_start = gamut_val_off + 4u;
                for (uint32_t k = dt_bytes; k > tail_start; --k) tree[k + 3u] = tree[k - 1u];
                vram_wr_le32(tree + gamut_len_off, (gamut_raw_len & 0x80000000u) | 5u);
                tree[gamut_val_off + 0] = 's';
                tree[gamut_val_off + 1] = 'R';
                tree[gamut_val_off + 2] = 'G';
                tree[gamut_val_off + 3] = 'B';
                tree[gamut_val_off + 4] = 0;
                tree[gamut_val_off + 5] = 0;
                tree[gamut_val_off + 6] = 0;
                tree[gamut_val_off + 7] = 0;
                *bytes_io = dt_bytes + 4u;
                return "OK";
            }
            return "UNEXPECTED";
        }

        if (children) {
            if (depth + 1u >= 32u) return "BAD TREE";
            ++depth;
            remaining[depth] = children;
        }
    }

    return "ABSENT";
}

static uint32_t count_nodes_and_verify(const uint8_t *tree, uint32_t bytes, int depth, uint32_t *off_io,
                                       int *saw_vram, int *saw_srgb_gamut)
{
    uint32_t off = *off_io;
    assert(off + 8 <= bytes);
    uint32_t props = acpi_u32(tree + off);
    uint32_t children = acpi_u32(tree + off + 4);
    off += 8;
    int is_product = 0;
    const uint8_t *gamut_val = NULL;
    uint32_t gamut_len = 0;
    for (uint32_t i = 0; i < props; ++i) {
        assert(off + 36 <= bytes);
        uint32_t len = acpi_u32(tree + off + 32) & 0x7fffffffu;
        uint32_t padded = (len + 3u) & ~3u;
        assert(off + 36 + padded <= bytes);
        if (depth == 1 && adt_name_is(tree + off, 32, "name") && len == 5 &&
            memcmp(tree + off + 36, "vram", 5) == 0) {
            *saw_vram = 1;
        }
        if (depth == 1 && adt_name_is(tree + off, 32, "name") && len == 8 &&
            memcmp(tree + off + 36, "product", 8) == 0) {
            is_product = 1;
        }
        if (adt_name_is(tree + off, 32, "artwork-display-gamut")) {
            gamut_val = tree + off + 36;
            gamut_len = len;
        }
        off += 36 + padded;
    }
    if (is_product && gamut_val) {
        assert(gamut_len == 5 && memcmp(gamut_val, "sRGB", 5) == 0);
        *saw_srgb_gamut = 1;
    }
    *off_io = off;
    uint32_t total = 1;
    for (uint32_t c = 0; c < children; ++c) {
        total += count_nodes_and_verify(tree, bytes, depth + 1, off_io, saw_vram, saw_srgb_gamut);
    }
    return total;
}

static uint32_t count_nodes_raw(const uint8_t *tree, uint32_t bytes, uint32_t *off_io)
{
    uint32_t off = *off_io;
    assert(off + 8 <= bytes);
    uint32_t props = acpi_u32(tree + off);
    uint32_t children = acpi_u32(tree + off + 4);
    off += 8;
    for (uint32_t i = 0; i < props; ++i) {
        assert(off + 36 <= bytes);
        uint32_t len = acpi_u32(tree + off + 32) & 0x7fffffffu;
        uint32_t padded = (len + 3u) & ~3u;
        assert(off + 36 + padded <= bytes);
        off += 36 + padded;
    }
    *off_io = off;
    uint32_t total = 1;
    for (uint32_t c = 0; c < children; ++c) {
        total += count_nodes_raw(tree, bytes, off_io);
    }
    return total;
}

int main(int argc, char **argv)
{
    assert(argc == 2);
    FILE *f = fopen(argv[1], "rb");
    assert(f != NULL);
    assert(fseek(f, 0, SEEK_END) == 0);
    long sz = ftell(f);
    assert(sz > 8 && sz < 4 * 1024 * 1024);
    rewind(f);

    uint32_t orig_bytes = (uint32_t)sz;
    uint8_t *buf = malloc(orig_bytes);
    assert(buf != NULL);
    assert(fread(buf, 1, orig_bytes, f) == orig_bytes);
    fclose(f);

    uint32_t raw_off = 0;
    uint32_t orig_nodes = count_nodes_raw(buf, orig_bytes, &raw_off);
    assert(raw_off == orig_bytes);

    uint32_t cur_bytes = orig_bytes;
    assert(strcmp(prune_adt_dummy_vram(buf, &cur_bytes), "OK") == 0);
    assert(cur_bytes == orig_bytes - 188u);

    /* Negative: insufficient max_bytes must fail without corrupting */
    uint8_t *tight = malloc(cur_bytes);
    memcpy(tight, buf, cur_bytes);
    uint32_t tight_bytes = cur_bytes;
    assert(strcmp(patch_adt_srgb_gamut(tight, &tight_bytes, cur_bytes + 3u), "NO_SPACE") == 0);
    assert(tight_bytes == cur_bytes);
    assert(memcmp(tight, buf, cur_bytes) == 0);
    free(tight);

    /* Positive: patch within orig_bytes */
    assert(strcmp(patch_adt_srgb_gamut(buf, &cur_bytes, orig_bytes), "OK") == 0);
    assert(cur_bytes == orig_bytes - 188u + 4u);

    uint32_t ver_off = 0;
    int saw_vram = 0, saw_srgb = 0;
    uint32_t new_nodes = count_nodes_and_verify(buf, cur_bytes, 0, &ver_off, &saw_vram, &saw_srgb);
    assert(ver_off == cur_bytes);
    assert(new_nodes == orig_nodes - 1u);
    assert(saw_vram == 0);
    assert(saw_srgb == 1);

    /* Idempotency: second call returns ALREADY_SRGB and touches nothing */
    uint8_t *snap = malloc(cur_bytes);
    memcpy(snap, buf, cur_bytes);
    uint32_t idem_bytes = cur_bytes;
    assert(strcmp(patch_adt_srgb_gamut(buf, &idem_bytes, orig_bytes), "ALREADY_SRGB") == 0);
    assert(idem_bytes == cur_bytes);
    assert(memcmp(snap, buf, cur_bytes) == 0);
    free(snap);

    /* Negative: truncated tree */
    uint32_t trunc_bytes = 12;
    assert(strcmp(patch_adt_srgb_gamut(buf, &trunc_bytes, orig_bytes), "BAD TREE") == 0);

    free(buf);
    printf("PASS test-adt-run244 orig=%u pruned_srgb=%u nodes=%u->%u\n",
           orig_bytes, cur_bytes, orig_nodes, new_nodes);
    return 0;
}
