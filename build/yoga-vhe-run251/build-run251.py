#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build run245 with PMGR FRC0/FRC1, /vram ADT prune, /product sRGB gamut, and CA compression + DisplayICC disabled."""

import hashlib
import json
from pathlib import Path
from unittest.mock import patch


out = Path(__file__).resolve().parent
baseline = json.loads((out.parent / "yoga-vhe-run245/manifest.json").read_text())
assert baseline["verification_run"] == "run245"
loader = out / "generated/snapboot-boot.c"
orig_write_text = Path.write_text
orig_read_text = Path.read_text

fn_anchor = "static void show_iboot_timing("
j614sap_native_helper = r"""

static int yoga_arm_j614sap_native_calls(uint64_t *params)
{
    static const uint64_t pages[7] = {
        0x885665000ULL, 0x885666000ULL, 0x885667000ULL,
        0x885668000ULL, 0x8856a0000ULL,
        0x884ce2000ULL, 0x884ce3000ULL,
    };
    static const struct { uint32_t page, off, word; } sites[6] = {
        { 5, 0xae8, 0xd5184033U },
        { 5, 0xb08, 0xd5184032U },
        { 6, 0x9f4, 0xd5184002U },
        { 6, 0xbfc, 0xd5184002U },
        { 6, 0xc58, 0xd518402cU },
        { 6, 0xe70, 0xd5184002U },
    };
    if (!params || params[3] != 0xfffffe000c624000ULL) return 0;
    unsigned calls = 0, writers = 0;
    for (unsigned n = 0; n < 7; ++n) {
        const uint32_t *words = (const uint32_t *)(uintptr_t)pages[n];
        unsigned nc = 0, nw = 0;
        for (unsigned i = 0; i < 1024; ++i) {
            const uint32_t w = words[i];
            if (w == 0x00201420U || w == 0xd4e00000U) ++nc;
            if ((w & ~31U) == 0xd5184000U || (w & ~31U) == 0xd5184020U) ++nw;
        }
        if (n < 5 ? (!nc || nw) : (!nw || nc)) return 0;
        calls += nc;
        writers += nw;
    }
    if (calls != 348 || writers != 10) return 0;
    for (unsigned i = 0; i < 6; ++i) {
        const uint32_t *w = (const uint32_t *)(uintptr_t)(pages[sites[i].page] + sites[i].off);
        if (*w != sites[i].word) return 0;
    }
    for (unsigned n = 0; n < 7; ++n) params[8 + n] = pages[n];
    params[15] = 0;
    params[7] = 7ULL | (1ULL << 63);
    return 1;
}
"""

vram_and_gamut_helpers = r"""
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


static const char *patch_adt_yoga_touchpad(uint8_t *tree, uint32_t *bytes_io, uint32_t max_bytes)
{
    if (!tree || !bytes_io || *bytes_io < 8 || *bytes_io > max_bytes) return "BAD ARGS";
    const uint32_t dt_bytes = *bytes_io;
    uint32_t remaining[32] = {1};
    uint8_t path_state[32] = {0};
    unsigned depth = 0;
    const uint8_t *cursor = tree, *end = tree + dt_bytes;

    uint32_t armio_nchild_off = 0;
    int found_kbd = 0;
    uint32_t kbd_start = 0, kbd_end = 0;
    int has_name = 0, has_addr = 0, has_desc = 0, has_prod = 0;
    uint32_t name_rel = 0, addr_rel = 0, desc_rel = 0, prod_rel = 0;

    while (depth || remaining[0]) {
        if (!remaining[depth]) { --depth; continue; }
        --remaining[depth];
        if (end - cursor < 8) return "BAD TREE";
        const uint32_t node_start = (uint32_t)(cursor - tree);
        const uint32_t properties = acpi_u32(cursor);
        const uint32_t children = acpi_u32(cursor + 4);
        cursor += 8;

        const uint8_t pstate = depth ? path_state[depth - 1u] : 0;
        const uint8_t *name_val = NULL;
        uint32_t name_len = 0, name_off = 0;
        int cur_addr_ok = 0, cur_desc_ok = 0, cur_prod_ok = 0;
        uint32_t cur_addr_off = 0, cur_desc_off = 0, cur_prod_off = 0;

        for (uint32_t i = 0; i < properties; ++i) {
            if (end - cursor < 36) return "BAD TREE";
            const uint32_t length = acpi_u32(cursor + 32) & 0x7fffffffu;
            const uint32_t padded = (length + 3u) & ~3u;
            const uint8_t *value = cursor + 36;
            if ((uint64_t)(end - value) < padded) return "BAD TREE";
            if (adt_name_is(cursor, 32, "name")) {
                name_val = value;
                name_len = length;
                name_off = (uint32_t)(value - tree);
            } else if (adt_name_is(cursor, 32, "snapintosh,hid-address") && length == 4 && acpi_u32(value) == 0x3au) {
                cur_addr_ok = 1;
                cur_addr_off = (uint32_t)(value - tree);
            } else if (adt_name_is(cursor, 32, "snapintosh,hid-descriptor-reg") && length == 4 && acpi_u32(value) == 0x01u) {
                cur_desc_ok = 1;
                cur_desc_off = (uint32_t)(value - tree);
            } else if (adt_name_is(cursor, 32, "snapintosh,hid-product") && length == 29 &&
                       acpi_eq(value, "Lenovo Yoga Slim 7x Keyboard", 29)) {
                cur_prod_ok = 1;
                cur_prod_off = (uint32_t)(value - tree);
            }
            cursor = value + padded;
        }

        uint8_t cur_state = 0;
        if (depth == 0) {
            cur_state = 1;
        } else if (depth == 1 && pstate == 1 && name_val && name_len == 7 && acpi_eq(name_val, "arm-io", 7)) {
            cur_state = 2;
            armio_nchild_off = node_start + 4u;
        } else if (depth == 2 && pstate == 2 && name_val) {
            if (name_len == 12 && acpi_eq(name_val, "i2c-hid-tpd", 12)) {
                return "ALREADY_PRESENT";
            }
            if (name_len == 12 && acpi_eq(name_val, "i2c-hid-kbd", 12)) {
                if (found_kbd || children != 0) return "UNEXPECTED";
                found_kbd = 1;
                kbd_start = node_start;
                kbd_end = (uint32_t)(cursor - tree);
                has_name = 1;
                has_addr = cur_addr_ok;
                has_desc = cur_desc_ok;
                has_prod = cur_prod_ok;
                name_rel = name_off - kbd_start;
                addr_rel = cur_addr_off - kbd_start;
                desc_rel = cur_desc_off - kbd_start;
                prod_rel = cur_prod_off - kbd_start;
            }
        }

        if (children) {
            if (depth + 1u >= 32u) return "BAD TREE";
            path_state[depth] = cur_state;
            ++depth;
            remaining[depth] = children;
        }
    }

    if (!found_kbd || !armio_nchild_off || !has_name || !has_addr || !has_desc || !has_prod) {
        return "UNEXPECTED";
    }
    const uint32_t kbd_len = kbd_end - kbd_start;
    if (kbd_len == 0 || kbd_len > max_bytes || dt_bytes > max_bytes - kbd_len) {
        return "NO_SPACE";
    }
    for (uint32_t k = dt_bytes; k > kbd_end; --k) {
        tree[k - 1u + kbd_len] = tree[k - 1u];
    }
    for (uint32_t k = 0; k < kbd_len; ++k) {
        tree[kbd_end + k] = tree[kbd_start + k];
    }
    uint8_t *tpd = tree + kbd_end;
    static const char tpd_name[12] = "i2c-hid-tpd";
    static const char tpd_prod[29] = "Lenovo Yoga Slim 7x Touchpad";
    for (uint32_t i = 0; i < 12; ++i) tpd[name_rel + i] = (uint8_t)tpd_name[i];
    vram_wr_le32(tpd + addr_rel, 0x2cu);
    vram_wr_le32(tpd + desc_rel, 0x20u);
    for (uint32_t i = 0; i < 29; ++i) tpd[prod_rel + i] = (uint8_t)tpd_prod[i];

    vram_wr_le32(tree + armio_nchild_off, acpi_u32(tree + armio_nchild_off) + 1u);
    *bytes_io = dt_bytes + kbd_len;
    return "OK";
}

static const char *prune_yoga_dummy_vram(const struct snapboot_header *header,
                                         uint8_t *args,
                                         uint32_t *old_bytes_out,
                                         uint32_t *new_bytes_out,
                                         const char **gamut_status_out,
                                         const char **touchpad_status_out)
{
    if (old_bytes_out) *old_bytes_out = 0;
    if (new_bytes_out) *new_bytes_out = 0;
    if (gamut_status_out) *gamut_status_out = "SKIPPED";
    if (touchpad_status_out) *touchpad_status_out = "SKIPPED";
    if (!args) return "BOOT ARGS INVALID";
    const uint64_t args_pa = (uint64_t)(uintptr_t)args;
    const uint64_t virt_base = acpi_u64(args + 8);
    const uint64_t dt_va = acpi_u64(args + 0x60);
    uint32_t dt_bytes = acpi_u32(args + 0x68);
    if (dt_va < header->x1 || dt_va > virt_base || dt_bytes < 8 ||
        dt_va - header->x1 > pins.guest_end - args_pa ||
        dt_bytes > virt_base - dt_va)
        return "BOOT ARGS INVALID";
    const uint64_t dt_pa = args_pa + (dt_va - header->x1);
    if (dt_bytes > pins.guest_end - dt_pa) return "BOOT ARGS INVALID";
    const uint32_t previous_bytes = dt_bytes;
    uint32_t max_dt_bytes = (previous_bytes + 0x3fffu) & ~0x3fffu;
    if (max_dt_bytes > virt_base - dt_va) max_dt_bytes = (uint32_t)(virt_base - dt_va);
    if ((uint64_t)max_dt_bytes > pins.guest_end - dt_pa) max_dt_bytes = (uint32_t)(pins.guest_end - dt_pa);
    if (old_bytes_out) *old_bytes_out = dt_bytes;
    const char *res = prune_adt_dummy_vram((uint8_t *)(uintptr_t)dt_pa, &dt_bytes);
    const char *gres = "SKIPPED";
    const char *tres = "SKIPPED";
    if (acpi_eq(res, "OK", 2) || acpi_eq(res, "ABSENT", 6)) {
        gres = patch_adt_srgb_gamut((uint8_t *)(uintptr_t)dt_pa, &dt_bytes, max_dt_bytes);
    }
    if ((acpi_eq(res, "OK", 2) || acpi_eq(res, "ABSENT", 6)) &&
        (acpi_eq(gres, "OK", 2) || acpi_eq(gres, "ALREADY_SRGB", 12))) {
        tres = patch_adt_yoga_touchpad((uint8_t *)(uintptr_t)dt_pa, &dt_bytes, max_dt_bytes);
    }
    if (gamut_status_out) *gamut_status_out = gres;
    if (touchpad_status_out) *touchpad_status_out = tres;
    if (new_bytes_out) *new_bytes_out = dt_bytes;
    if (acpi_eq(res, "OK", 2) || acpi_eq(gres, "OK", 2) || acpi_eq(tres, "OK", 2)) {
        vram_wr_le32(args + 0x68, dt_bytes);
        flush_code(dt_pa, dt_bytes > previous_bytes ? dt_bytes : previous_bytes);
        flush_code(args_pa + 0x68, sizeof(uint32_t));
    }
    return res;
}

static const char *patch_yoga_i2c_kbd_report_id(void)
{
    static const uint64_t addrs[4] = {
        0x88fe9cf68ULL, /* SnapI2CHIDBus::publish: mov w2, #0x36 -> #0x32 */
        0x88fea432cULL, /* hid_kbd_translate:      cmp w8, #0x36 -> #0x32 */
        0x88fe9fb74ULL, /* setElementValue buf[0]: mov w9, #0x36 -> #0x32 */
        0x88fe9fb98ULL, /* setElementValue req:    mov w9, #0x3602 -> #0x3202 */
    };
    static const uint32_t repl[4] = {
        0x52800642u,
        0x7100c91fu,
        0x52800649u,
        0x52864049u,
    };
    for (unsigned i = 0; i < 4; ++i) {
        if (addrs[i] < 0x880000000ULL || addrs[i] + 16ULL > pins.guest_end) return "OUT_OF_RANGE";
    }
    volatile const uint32_t *w0 = (volatile const uint32_t *)(uintptr_t)addrs[0];
    volatile const uint32_t *w1 = (volatile const uint32_t *)(uintptr_t)addrs[1];
    volatile const uint32_t *w2 = (volatile const uint32_t *)(uintptr_t)addrs[2];
    volatile const uint32_t *w3 = (volatile const uint32_t *)(uintptr_t)addrs[3];
    if (w0[-1] != 0x52800001u || w0[0] != 0x528006c2u || w0[1] != 0x940014cau || w0[2] != 0x7100241fu) return "UNEXPECTED";
    if (w1[-3] != 0x39400028u || w1[-2] != 0x7100dd1fu || w1[0] != 0x7100d91fu || w1[2] != 0x7100245fu) return "UNEXPECTED";
    if (w2[0] != 0x528006c9u || w2[1] != 0x79005fe9u) return "UNEXPECTED";
    if (w3[0] != 0x5286c049u || w3[1] != 0x79006be9u) return "UNEXPECTED";

    for (unsigned i = 0; i < 4; ++i) {
        *(volatile uint32_t *)(uintptr_t)addrs[i] = repl[i];
        flush_code(addrs[i], 4);
    }
    return "OK";
}
"""

anchor = "    const char *no_progress_status = set_boot_arg(boot_args, no_progress_flag, sizeof(no_progress_flag));"
symbols_and_vram = """    static const char keep_symbols[] = "keepsyms=1";
    const char *symbol_status = set_boot_arg(boot_args, keep_symbols, sizeof(keep_symbols));
    if (!acpi_eq(symbol_status, "ADDED", sizeof("ADDED")) &&
        !acpi_eq(symbol_status, "PRESENT", sizeof("PRESENT"))) {
        say(st, L"YOGA KERNEL SYMBOL BOOT ARG HANDOFF INVALID\\r\\n");
        return EFI_COMPROMISED_DATA;
    }
    uint32_t vram_old_bytes = 0, vram_new_bytes = 0;
    const char *gamut_status = "SKIPPED";
    const char *touchpad_status = "SKIPPED";
    const char *vram_status = prune_yoga_dummy_vram(&header, boot_args, &vram_old_bytes, &vram_new_bytes, &gamut_status, &touchpad_status);
    if (acpi_eq(vram_status, "OK", sizeof("OK"))) {
        say(st, L"YOGA DT VRAM PRUNED\\r\\n");
    } else if (acpi_eq(vram_status, "ABSENT", sizeof("ABSENT"))) {
        say(st, L"YOGA DT VRAM ABSENT\\r\\n");
    } else {
        say(st, L"YOGA DT VRAM PRUNE INVALID\\r\\n");
        return EFI_COMPROMISED_DATA;
    }
    if (acpi_eq(gamut_status, "OK", sizeof("OK"))) {
        say(st, L"YOGA DT GAMUT SRGB\\r\\n");
    } else if (acpi_eq(gamut_status, "ALREADY_SRGB", sizeof("ALREADY_SRGB"))) {
        say(st, L"YOGA DT GAMUT ALREADY SRGB\\r\\n");
    } else {
        say(st, L"YOGA DT GAMUT PATCH INVALID\\r\\n");
        return EFI_COMPROMISED_DATA;
    }
    if (acpi_eq(touchpad_status, "OK", sizeof("OK"))) {
        say(st, L"YOGA DT TOUCHPAD ADDED\\r\\n");
    } else if (acpi_eq(touchpad_status, "ALREADY_PRESENT", sizeof("ALREADY_PRESENT"))) {
        say(st, L"YOGA DT TOUCHPAD ALREADY PRESENT\\r\\n");
    } else {
        say(st, L"YOGA DT TOUCHPAD PATCH INVALID\\r\\n");
        return EFI_COMPROMISED_DATA;
    }
    const char *kbd50_status = patch_yoga_i2c_kbd_report_id();
    if (acpi_eq(kbd50_status, "OK", sizeof("OK"))) {
        say(st, L"YOGA I2C KBD ID50 PATCHED\\r\\n");
    } else {
        say(st, L"YOGA I2C KBD ID50 PATCH INVALID\\r\\n");
        return EFI_COMPROMISED_DATA;
    }"""

fb_anchor = "    fbcon_puts(no_progress_status);"
fb_vram = (
    '    fbcon_puts("  DT VRAM ");\n    fbcon_puts(vram_status);\n'
    '    fbcon_puts("  GAMUT ");\n    fbcon_puts(gamut_status);\n'
    '    fbcon_puts("  TPD ");\n    fbcon_puts(touchpad_status);\n'
    '    fbcon_puts("  KBD50 ");\n    fbcon_puts(kbd50_status);'
)

ca_prefs_anchor = "printf 'YOGA_A7XX_ALREADY_INSTALLED\\n'"
ca_prefs_snippet = (
    "printf 'YOGA_A7XX_ALREADY_INSTALLED\\n'\n"
    'for pref in "$data/Library/Preferences/com.apple.coreanimation.plist" "$data/Library/Preferences/.GlobalPreferences.plist" "$data/Library/Preferences/com.apple.WindowServer.plist"; do\n'
    '    [ -f "$pref" ] || /usr/bin/plutil -create xml1 "$pref"\n'
    '    for key in CAEnableDisplayICC CAEnableIOSurfaceCompression CAEnableFramebufferCompression CAEnableDeepFramebuffer; do\n'
    '        /usr/bin/plutil -replace "$key" -bool false "$pref"\n'
    '    done\n'
    '    /bin/chmod 0644 "$pref"\n'
    'done\n'
    "printf 'YOGA_CA_PREFS_SET\\n'"
)

staged = 0
stage_patched = 0


def read_run251(path, *args, **kwargs):
    global stage_patched
    text = orig_read_text(path, *args, **kwargs)
    if path.name == "build-run233.py":
        old = "script = prepare_stage(script, tail_lba + control, probe_bytes, probe_sha, probe_cdhash)\n"
        assert text.count(old) == 1, "Unexpected build-run233.py stage anchor"
        obs_anchor = "export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C\numask 077\n"
        obs_no_sleep = (
            "export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C\n"
            "umask 077\n"
            "[ -x /usr/bin/caffeinate ] && /usr/bin/caffeinate -d -i -m -s </dev/null >/dev/null 2>&1 &\n"
            "[ -x /usr/bin/pmset ] && /usr/bin/pmset -a sleep 0 displaysleep 0 disksleep 0 >/dev/null 2>&1 || :\n"
        )
        injection = (
            "assert script.count(" + repr(ca_prefs_anchor) + ") == 1\n"
            "script = script.replace(" + repr(ca_prefs_anchor) + ", " + repr(ca_prefs_snippet) + ", 1)\n"
            "assert script.count(" + repr(obs_anchor) + ") == 1\n"
            "script = script.replace(" + repr(obs_anchor) + ", " + repr(obs_no_sleep) + ", 1)\n"
        )
        text = text.replace(old, old + injection, 1)
        stage_patched += 1
    if "5d2070eef48690771db7b75c882fc2087ac5f1c2" in text:
        text = text.replace("5d2070eef48690771db7b75c882fc2087ac5f1c2", "766be195b5c9e40fb71a55535219e9ac4607677a")
    if "f009a76d3938d00b88a30efe1444a3dee2fbcf03" in text:
        text = text.replace("f009a76d3938d00b88a30efe1444a3dee2fbcf03", "adf6a57befe8905381d88e458687309a48ad3404")
    return text


def stage_run251(path, source, *args, **kwargs):
    global staged
    if path == loader:
        if source.count(anchor) != 1 or source.count(fn_anchor) != 1 or source.count(fb_anchor) != 1:
            raise ValueError("Unexpected generated loader source anchors")
        if "patch_adt_srgb_gamut" not in source:
            source = source.replace(fn_anchor, vram_and_gamut_helpers + "\n" + fn_anchor, 1)
            source = source.replace(anchor, anchor + "\n" + symbols_and_vram, 1)
            source = source.replace(fb_anchor, fb_anchor + "\n" + fb_vram, 1)
            ep_anchor = "static int enable_yoga_panel_console("
            assert source.count(ep_anchor) == 1
            source = source.replace(ep_anchor, j614sap_native_helper + "\n" + ep_anchor, 1)
            nc_anchor = "    params[PARAM_FB_SPAN] = panel_span;"
            assert source.count(nc_anchor) == 1
            source = source.replace(nc_anchor, nc_anchor + "\n    if (!yoga_arm_j614sap_native_calls(params)) return 0;", 1)
        if source.count("patch_adt_srgb_gamut") < 2 or "iotrace=0x20" in source:
            raise ValueError("Unexpected kernel diagnostics in generated loader")
        staged += 1
    return orig_write_text(path, source, *args, **kwargs)


recipe = out.parent / "yoga-vhe-run240/build-run240.py"
code = recipe.read_text(encoding="utf-8-sig").replace("240", "251")
with patch.object(Path, "read_text", read_run251), patch.object(Path, "write_text", stage_run251):
    exec(compile(code, str(recipe), "exec"), {"__file__": __file__, "__name__": "__main__"})

assert staged and loader.read_text().count("patch_adt_srgb_gamut") >= 2
assert stage_patched >= 1
guest_stage = out / "guest-stage.sh"
guest_text = guest_stage.read_text()
assert "snapdiag=251" in guest_text
assert "YOGA_CA_PREFS_SET" in guest_text
assert "caffeinate -d -i -m -s" in guest_text
assert "pmset -a sleep 0" in guest_text
assert "CAEnableDisplayICC" in guest_text and "com.apple.coreanimation.plist" in guest_text

manifest_path = out / "manifest.json"
candidate = json.loads(manifest_path.read_text())
assert candidate["verification_run"] == "run251"
assert hashlib.sha256(guest_stage.read_bytes()).hexdigest() == candidate["gui_probe"]["script_sha256"]
for key in ("guest_image_sha256", "guest_bytes", "auxkc_sha256", "trust_cache_sha256",
            "usb_console", "full_console", "guest_time_budget_seconds"):
    assert candidate[key] == baseline[key], key
assert candidate["gui_probe"]["watchdog_s"] == baseline["gui_probe"]["watchdog_s"]
assert candidate["boot_experiment"]["cdc_keepalive_grace_seconds"] == baseline["boot_experiment"]["cdc_keepalive_grace_seconds"]
assert candidate["loader_sha256"] != baseline["loader_sha256"], "loader_sha256"
candidate["prior_install_snaplog_seq"] = 187
candidate["boot_experiment"]["parent"] = "run250"
candidate["boot_experiment"]["stop_evidence"] = "Full console: initiating vCPU, saved frame, page-table guards and watchdog deadline"
candidate["boot_experiment"]["display_diagnostics"] = ["keepsyms=1"]
candidate["boot_experiment"]["pmgr_fix"] = baseline["boot_experiment"]["pmgr_fix"]
candidate["boot_experiment"]["gui_fix"] = (
    "Prune dummy /vram, patch /product/artwork-display-gamut P3->sRGB in UEFI ADT, "
    "and disable CAEnableDisplayICC/CAEnableIOSurfaceCompression/CAEnableFramebufferCompression/CAEnableDeepFramebuffer "
    "in com.apple.coreanimation.plist, .GlobalPreferences.plist, and com.apple.WindowServer.plist before WindowServer starts"
)
manifest_path.write_text(json.dumps(candidate, indent=2) + "\n")
new_pins = json.loads((out / "monitor-pins.json").read_text())
assert candidate["monitor_sha256"] == new_pins["monitor_sha256"]
assert candidate["monitor_bytes"] == new_pins["monitor_bytes"]
assert "766be195b5c9e40fb71a55535219e9ac4607677a" in guest_text
assert "adf6a57befe8905381d88e458687309a48ad3404" in guest_text
assert "rm -rf" not in guest_text.split("YOGA_CA_PREFS_SET")[0]
candidate["boot_experiment"]["startup_optimization"] = (
    "Enable j614sap-26A428 SNAP_NATIVE_CALLS=1 + SNAP_ERET_SNAPSHOT=0 + SNAP_USER_HW_WALK=1 + "
    "SNAP_FINE_LOCKS=1 (12 vCPUs), verified in-RAM 7-page closure before EL2 entry; allow-listed j614sap pmgr hw-dpe-reg (AFR/GPU-SRAM/GPU) zero-read fallback"
)
candidate["boot_experiment"]["input_and_sleep_fix"] = (
    "Patch SnapI2CHID keyboard report ID 0x36->0x32 in AuxKC RAM, clone /device-tree/arm-io/i2c-hid-tpd (0x2C, desc 0x20) on shared I2C1, "
    "and keep macOS awake via caffeinate -d -i -m -s + pmset sleep 0"
)
manifest_path.write_text(json.dumps(candidate, indent=2) + "\n")
print("PASS run251 fast EFI with j614sap native calls + fine locks + hw walk", flush=True)
