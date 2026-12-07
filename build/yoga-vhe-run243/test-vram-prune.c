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
                    for (unsigned b = 0; b < 16; ++b) {
                        if (value[b] != 0) { all_zero = 0; break; }
                    }
                    reg_zero16 = all_zero;
                }
            }
            cursor = value + padded;
        }
        const uint32_t node_end = (uint32_t)(cursor - tree);

        if (depth == 1 && pstate == 1 && name_val && adt_name_is(name_val, name_len, "vram")) {
            if (found) return "DUPLICATE";
            if (children != 0) return "NOT LEAF";
            if (!has_reg) return "NO REG";
            if (!reg_zero16) return "NONZERO REG";
            found = 1;
            vram_start = node_start;
            vram_end = node_end;
            vram_parent_off = parent_nchildren_off[depth];
            vram_has_phandle = has_phandle;
            vram_phandle = node_phandle;
        }

        uint8_t my_state = (depth == 0) ? 1 : 0;
        if (children) {
            if (depth + 1 == sizeof(remaining) / sizeof(*remaining)) return "BAD TREE";
            path_state[depth] = my_state;
            ++depth;
            remaining[depth] = children;
            parent_nchildren_off[depth] = node_start + 4u;
        }
    }

    if ((uint32_t)(cursor - tree) != dt_bytes) return "TRAILING BYTES";
    if (!found) return "ABSENT";

    if (vram_has_phandle) {
        uint32_t rem2[32] = {1};
        unsigned d2 = 0;
        const uint8_t *c2 = tree;
        while (d2 || rem2[0]) {
            if (!rem2[d2]) { --d2; continue; }
            --rem2[d2];
            const uint32_t ns = (uint32_t)(c2 - tree);
            const uint32_t props = acpi_u32(c2);
            const uint32_t ch = acpi_u32(c2 + 4);
            c2 += 8;
            for (uint32_t i = 0; i < props; ++i) {
                const uint32_t len = acpi_u32(c2 + 32) & 0x7fffffffu;
                const uint32_t pad = (len + 3u) & ~3u;
                const uint8_t *val = c2 + 36;
                if (ns != vram_start) {
                    if (adt_name_is(c2, 32, "AAPL,phandle") && len == 4 &&
                        acpi_u32(val) == vram_phandle)
                        return "PHANDLE ALIAS";
                    if (len >= 4 && vram_is_provider_prop(c2) &&
                        acpi_u32(val) == vram_phandle)
                        return "LIVE REF";
                }
                c2 = val + pad;
            }
            if (ch) { ++d2; rem2[d2] = ch; }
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


struct dt_buf { uint8_t data[4096]; uint32_t len; };

static void push_u32(struct dt_buf *b, uint32_t v)
{
    assert(b->len + 4 <= sizeof(b->data));
    vram_wr_le32(b->data + b->len, v);
    b->len += 4;
}

static void push_prop(struct dt_buf *b, const char *name, uint32_t len_field, const void *val, uint32_t raw_len)
{
    assert(b->len + 36 <= sizeof(b->data));
    memset(b->data + b->len, 0, 32);
    size_t n = strlen(name);
    assert(n < 32);
    memcpy(b->data + b->len, name, n);
    b->len += 32;
    push_u32(b, len_field);
    uint32_t pad = (raw_len + 3u) & ~3u;
    assert(b->len + pad <= sizeof(b->data));
    memset(b->data + b->len, 0, pad);
    if (raw_len && val) memcpy(b->data + b->len, val, raw_len);
    b->len += pad;
}

static void build_tree(struct dt_buf *b, int with_vram, uint32_t reg_len_field,
                       const uint8_t reg_val[16], int vram_children, int live_ref)
{
    memset(b, 0, sizeof(*b));
    uint32_t root_children = 1 + (with_vram ? 1 : 0);
    push_u32(b, 1); /* root props: name */
    push_u32(b, root_children);
    push_prop(b, "name", 2, "/", 2);

    if (with_vram) {
        uint32_t props = 3;
        push_u32(b, props);
        push_u32(b, (uint32_t)vram_children);
        push_prop(b, "name", 5, "vram", 5);
        uint8_t ph[4] = {0x42, 0, 0, 0};
        push_prop(b, "AAPL,phandle", 4, ph, 4);
        push_prop(b, "reg", reg_len_field, reg_val, reg_len_field & 0x7fffffffu);
        for (int c = 0; c < vram_children; c++) {
            push_u32(b, 1); push_u32(b, 0);
            push_prop(b, "name", 6, "child", 6);
        }
    }

    push_u32(b, live_ref ? 2 : 1);
    push_u32(b, 0);
    push_prop(b, "name", 7, "chosen", 7);
    if (live_ref) {
        uint8_t ref[4] = {0x42, 0, 0, 0};
        push_prop(b, "display-parent", 4, ref, 4);
    }
}

int main(void)
{
    struct dt_buf b, orig;
    uint8_t zero16[16] = {0};
    uint8_t nz16[16] = {0}; nz16[0] = 1;
    uint32_t len;

    /* 1. /vram with reg=<0,0> (len 16) -> OK */
    build_tree(&b, 1, 16, zero16, 0, 0);
    len = b.len;
    assert(strcmp(prune_adt_dummy_vram(b.data, &len), "OK") == 0);
    assert(len < b.len);
    assert(acpi_u32(b.data + 4) == 1); /* root children decremented 2 -> 1 */
    for (uint32_t i = len; i < b.len; i++) assert(b.data[i] == 0);

    /* 2. /vram with placeholder reg=<0,0> (0x80000010) -> OK */
    build_tree(&b, 1, 0x80000010u, zero16, 0, 0);
    len = b.len;
    assert(strcmp(prune_adt_dummy_vram(b.data, &len), "OK") == 0);
    assert(len < b.len && acpi_u32(b.data + 4) == 1);

    /* 3. /vram with non-zero reg -> NONZERO REG, zero bytes mutated */
    build_tree(&b, 1, 16, nz16, 0, 0);
    orig = b; len = b.len;
    assert(strcmp(prune_adt_dummy_vram(b.data, &len), "NONZERO REG") == 0);
    assert(len == orig.len && memcmp(b.data, orig.data, orig.len) == 0);

    /* 4. /vram with live phandle ref -> LIVE REF, zero bytes mutated */
    build_tree(&b, 1, 16, zero16, 0, 1);
    orig = b; len = b.len;
    assert(strcmp(prune_adt_dummy_vram(b.data, &len), "LIVE REF") == 0);
    assert(len == orig.len && memcmp(b.data, orig.data, orig.len) == 0);

    /* 5. /vram with child node -> NOT LEAF, zero bytes mutated */
    build_tree(&b, 1, 16, zero16, 1, 0);
    orig = b; len = b.len;
    assert(strcmp(prune_adt_dummy_vram(b.data, &len), "NOT LEAF") == 0);
    assert(len == orig.len && memcmp(b.data, orig.data, orig.len) == 0);

    /* 6. ADT without /vram -> ABSENT, zero bytes mutated */
    build_tree(&b, 0, 0, zero16, 0, 0);
    orig = b; len = b.len;
    assert(strcmp(prune_adt_dummy_vram(b.data, &len), "ABSENT") == 0);
    assert(len == orig.len && memcmp(b.data, orig.data, orig.len) == 0);

    printf("PASS: 6/6 dummy /vram ADT prune checks passed\n");
    return 0;
}
