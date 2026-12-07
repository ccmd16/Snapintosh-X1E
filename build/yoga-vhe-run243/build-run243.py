#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build run243 with PMGR FRC0/FRC1 and strict dummy /vram ADT pruning."""

import json
from pathlib import Path
from unittest.mock import patch


out = Path(__file__).resolve().parent
baseline = json.loads((out.parent / "yoga-vhe-run242/manifest.json").read_text())
assert baseline["verification_run"] == "run242"
loader = out / "generated/snapboot-boot.c"
write_text = Path.write_text

fn_anchor = "static void show_iboot_timing("
vram_helpers = r"""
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

static const char *prune_yoga_dummy_vram(const struct snapboot_header *header,
                                         uint8_t *args,
                                         uint32_t *old_bytes_out,
                                         uint32_t *new_bytes_out)
{
    if (old_bytes_out) *old_bytes_out = 0;
    if (new_bytes_out) *new_bytes_out = 0;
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
    if (old_bytes_out) *old_bytes_out = dt_bytes;
    const char *res = prune_adt_dummy_vram((uint8_t *)(uintptr_t)dt_pa, &dt_bytes);
    if (new_bytes_out) *new_bytes_out = dt_bytes;
    if (acpi_eq(res, "OK", 2)) {
        vram_wr_le32(args + 0x68, dt_bytes);
        flush_code(dt_pa, previous_bytes);
        flush_code(args_pa + 0x68, sizeof(uint32_t));
    }
    return res;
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
    const char *vram_status = prune_yoga_dummy_vram(&header, boot_args, &vram_old_bytes, &vram_new_bytes);
    if (acpi_eq(vram_status, "OK", sizeof("OK"))) {
        say(st, L"YOGA DT VRAM PRUNED\\r\\n");
    } else if (acpi_eq(vram_status, "ABSENT", sizeof("ABSENT"))) {
        say(st, L"YOGA DT VRAM ABSENT\\r\\n");
    } else {
        say(st, L"YOGA DT VRAM PRUNE INVALID\\r\\n");
        return EFI_COMPROMISED_DATA;
    }"""

fb_anchor = "    fbcon_puts(no_progress_status);"
fb_vram = '    fbcon_puts("  DT VRAM ");\n    fbcon_puts(vram_status);'

staged = 0


def stage_run243(path, source, *args, **kwargs):
    global staged
    if path == loader:
        if source.count(anchor) != 1 or source.count(fn_anchor) != 1 or source.count(fb_anchor) != 1:
            raise ValueError("Unexpected generated loader source anchors")
        if "prune_adt_dummy_vram" not in source:
            source = source.replace(fn_anchor, vram_helpers + "\n" + fn_anchor, 1)
            source = source.replace(anchor, anchor + "\n" + symbols_and_vram, 1)
            source = source.replace(fb_anchor, fb_anchor + "\n" + fb_vram, 1)
        if source.count("prune_adt_dummy_vram") < 2 or "iotrace=0x20" in source:
            raise ValueError("Unexpected kernel diagnostics in generated loader")
        staged += 1
    return write_text(path, source, *args, **kwargs)


recipe = out.parent / "yoga-vhe-run240/build-run240.py"
code = recipe.read_text(encoding="utf-8-sig").replace("240", "243")
with patch.object(Path, "write_text", stage_run243):
    exec(compile(code, str(recipe), "exec"), {"__file__": __file__, "__name__": "__main__"})
assert staged and loader.read_text().count("prune_yoga_dummy_vram") >= 2
assert "snapdiag=243" in (out / "guest-stage.sh").read_text()

manifest_path = out / "manifest.json"
candidate = json.loads(manifest_path.read_text())
assert candidate["verification_run"] == "run243"
for key in ("guest_image_sha256", "guest_bytes", "auxkc_sha256", "trust_cache_sha256",
            "usb_console", "full_console", "guest_time_budget_seconds"):
    assert candidate[key] == baseline[key], key
assert candidate["gui_probe"]["watchdog_s"] == baseline["gui_probe"]["watchdog_s"]
assert candidate["boot_experiment"]["cdc_keepalive_grace_seconds"] == baseline["boot_experiment"]["cdc_keepalive_grace_seconds"]
for key in ("monitor_sha256", "loader_sha256"):
    assert candidate[key] != baseline[key], key
candidate["prior_install_snaplog_seq"] = 177
candidate["boot_experiment"]["parent"] = "run242"
candidate["boot_experiment"]["display_diagnostics"] = ["keepsyms=1"]
candidate["boot_experiment"]["pmgr_fix"] = "T6041 FRC0/FRC1 backed by 24MHz guest clock + perf-group zero readback"
candidate["boot_experiment"]["gui_fix"] = "Prune dummy /vram (reg=<0,0>) in UEFI ADT to unblock IOSurfaceRoot::lookupMemoryRegion"
manifest_path.write_text(json.dumps(candidate, indent=2) + "\n")
print("PASS run243 EFI with PMGR FRC + /vram prune", flush=True)
