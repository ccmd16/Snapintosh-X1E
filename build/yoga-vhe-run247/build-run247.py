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

static const char *prune_yoga_dummy_vram(const struct snapboot_header *header,
                                         uint8_t *args,
                                         uint32_t *old_bytes_out,
                                         uint32_t *new_bytes_out,
                                         const char **gamut_status_out)
{
    if (old_bytes_out) *old_bytes_out = 0;
    if (new_bytes_out) *new_bytes_out = 0;
    if (gamut_status_out) *gamut_status_out = "SKIPPED";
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
    const char *gres = "SKIPPED";
    if (acpi_eq(res, "OK", 2) || acpi_eq(res, "ABSENT", 6)) {
        gres = patch_adt_srgb_gamut((uint8_t *)(uintptr_t)dt_pa, &dt_bytes, previous_bytes);
    }
    if (gamut_status_out) *gamut_status_out = gres;
    if (new_bytes_out) *new_bytes_out = dt_bytes;
    if (acpi_eq(res, "OK", 2) || acpi_eq(gres, "OK", 2)) {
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
    const char *gamut_status = "SKIPPED";
    const char *vram_status = prune_yoga_dummy_vram(&header, boot_args, &vram_old_bytes, &vram_new_bytes, &gamut_status);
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
    }"""

fb_anchor = "    fbcon_puts(no_progress_status);"
fb_vram = '    fbcon_puts("  DT VRAM ");\n    fbcon_puts(vram_status);\n    fbcon_puts("  GAMUT ");\n    fbcon_puts(gamut_status);'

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


def read_run247(path, *args, **kwargs):
    global stage_patched
    text = orig_read_text(path, *args, **kwargs)
    if path.name == "build-run233.py":
        old = "script = prepare_stage(script, tail_lba + control, probe_bytes, probe_sha, probe_cdhash)\n"
        assert text.count(old) == 1, "Unexpected build-run233.py stage anchor"
        injection = (
            "assert script.count(" + repr(ca_prefs_anchor) + ") == 1\n"
            "script = script.replace(" + repr(ca_prefs_anchor) + ", " + repr(ca_prefs_snippet) + ", 1)\n"
        )
        text = text.replace(old, old + injection, 1)
        stage_patched += 1
    if "5d2070eef48690771db7b75c882fc2087ac5f1c2" in text:
        text = text.replace("5d2070eef48690771db7b75c882fc2087ac5f1c2", "766be195b5c9e40fb71a55535219e9ac4607677a")
    if "f009a76d3938d00b88a30efe1444a3dee2fbcf03" in text:
        text = text.replace("f009a76d3938d00b88a30efe1444a3dee2fbcf03", "adf6a57befe8905381d88e458687309a48ad3404")
    return text


def stage_run247(path, source, *args, **kwargs):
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
code = recipe.read_text(encoding="utf-8-sig").replace("240", "247")
with patch.object(Path, "read_text", read_run247), patch.object(Path, "write_text", stage_run247):
    exec(compile(code, str(recipe), "exec"), {"__file__": __file__, "__name__": "__main__"})

assert staged and loader.read_text().count("patch_adt_srgb_gamut") >= 2
assert stage_patched >= 1
guest_stage = out / "guest-stage.sh"
guest_text = guest_stage.read_text()
assert "snapdiag=247" in guest_text
assert "YOGA_CA_PREFS_SET" in guest_text
assert "CAEnableDisplayICC" in guest_text and "com.apple.coreanimation.plist" in guest_text

manifest_path = out / "manifest.json"
candidate = json.loads(manifest_path.read_text())
assert candidate["verification_run"] == "run247"
assert hashlib.sha256(guest_stage.read_bytes()).hexdigest() == candidate["gui_probe"]["script_sha256"]
for key in ("guest_image_sha256", "guest_bytes", "auxkc_sha256", "trust_cache_sha256",
            "usb_console", "full_console", "guest_time_budget_seconds"):
    assert candidate[key] == baseline[key], key
assert candidate["gui_probe"]["watchdog_s"] == baseline["gui_probe"]["watchdog_s"]
assert candidate["boot_experiment"]["cdc_keepalive_grace_seconds"] == baseline["boot_experiment"]["cdc_keepalive_grace_seconds"]
assert candidate["loader_sha256"] != baseline["loader_sha256"], "loader_sha256"
candidate["prior_install_snaplog_seq"] = 182
candidate["boot_experiment"]["parent"] = "run245"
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
    "Enable j614sap-26A428 SNAP_NATIVE_CALLS=1 + SNAP_ERET_SNAPSHOT=1 + SNAP_USER_HW_WALK=1 + "
    "SNAP_FINE_LOCKS=1 (12 vCPUs), verified in-RAM 7-page closure before EL2 entry"
)
manifest_path.write_text(json.dumps(candidate, indent=2) + "\n")
print("PASS run247 fast EFI with j614sap native calls + fine locks + hw walk", flush=True)
