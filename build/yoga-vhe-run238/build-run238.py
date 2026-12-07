#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build Yoga's CDC watchdog lease into the EFI sources selected for run238."""
import json
from pathlib import Path
import subprocess

out = Path(__file__).resolve().parent
base = out.parent / "yoga-vhe-run237"
uefi = out.parent.parent / "q1n1/platform/uefi"
gate = "SNAPBOOT_YOGA_CDC_LEASE"
audited = set()


def replace(text, before, after):
    if text.count(before) != 1:
        raise ValueError(f"Expected one run238 anchor: {before!r}")
    return text.replace(before, after, 1)


def guarded(body):
    return f"#ifdef {gate}\n{body}#endif\n"


def install_cdc_lease(staged):
    header = staged / "yoga-usb-console.h"
    usb = staged / "yoga-usb-console.c"
    loader = staged / "snapboot-boot.c"

    fields = "    uint64_t lease_announced;\n    unsigned lease_pending;\n"
    declaration = "int yoga_usb_console_heartbeat(struct yoga_usb_console *, uint64_t now, uint64_t hz);\n"
    api = replace(header.read_text(), "    uint64_t next_shell_notice;\n",
                  "    uint64_t next_shell_notice;\n" + guarded(fields))
    api = replace(api, "void yoga_usb_console_stop(struct yoga_usb_console *);\n",
                  guarded(declaration) + "void yoga_usb_console_stop(struct yoga_usb_console *);\n")

    canonical = (uefi / usb.name).read_text()
    start = canonical.index(f"#ifdef {gate}\n/* The host command channel")
    end = canonical.index("#endif\n", start) + len("#endif\n")
    lease = canonical[start:end]
    lease = replace(lease, "    if (!s->lease_announced) return;\n", "")
    lease = replace(lease, "            s->lease_pending = 1;\n",
                    "            if (s->lease_announced) s->lease_pending = 1;\n")
    lease = replace(lease, "        struct qdwc3_ring *tx = &s->device.pipe[CDC_PIPE].device2host;\n",
                    "        struct qdwc3 *device = yoga_usb_console_backend(s);\n"
                    "        const struct qdwc3_ring *tx = &device->pipe[CDC_PIPE].device2host;\n")
    lease = replace(lease,
                    "        if (tx->size - (tx->head - tx->tail) >= sizeof(ready) - 1) {\n"
                    "            qdwc3_write(&s->device, CDC_PIPE, ready, sizeof(ready) - 1);\n"
                    "            s->lease_announced = now;\n"
                    "        }\n",
                    "        if (tx->size - (tx->head - tx->tail) >= sizeof(ready) - 1 &&\n"
                    "            yoga_single_user_cdc_write(device, ready, sizeof(ready) - 1) == sizeof(ready) - 1)\n"
                    "            s->lease_announced = now;\n")
    transport = replace(usb.read_text(), "void yoga_usb_console_poll(",
                        lease + "\nvoid yoga_usb_console_poll(")
    transport = replace(transport,
                        "        s->next_shell_notice = 0;\n        s->input_seen = 0;\n",
                        "        s->next_shell_notice = 0;\n" +
                        guarded("        s->lease_announced = 0;\n        s->lease_pending = 0;\n") +
                        "        s->input_seen = 0;\n")
    transport = replace(transport, "    s->ready = 1;\n    if (input_enabled) observe_shell(s, v);",
                        "    s->ready = 1;\n" +
                        guarded("    yoga_usb_console_consume_lease(s, rx);\n") +
                        "    if (input_enabled) observe_shell(s, v);")
    callback = replace(loader.read_text(), "    if (!yoga_cdc.echo_seen) return 0;\n",
                       "    if (!yoga_cdc.echo_seen) {\n" +
                       guarded("        if (yoga_usb_console_heartbeat(&yoga_cdc, now, hz))\n"
                               "            return Q1N1_CALL_CDC_RENEW;\n") +
                       "        return 0;\n    }\n")
    header.write_text(api)
    usb.write_text(transport)
    loader.write_text(callback)


required = {
    "snapboot-boot.c": ("yoga_usb_console_heartbeat(&yoga_cdc, now, hz)",),
    "yoga-usb-console.c": ("YOGA_CDC_LEASE_BULK", "yoga_usb_console_consume_lease(s, rx);",
                           "yoga_single_user_cdc_write(device, ready, sizeof(ready) - 1)"),
}


def audit_cdc_lease(common, source):
    if source.name not in required:
        return
    if source.parent.resolve() != (out / "generated").resolve() or source.name in audited:
        raise RuntimeError(f"Unexpected active CDC translation unit: {source}")
    if f"-D{gate}=1" not in common:
        raise RuntimeError(f"CDC lease switch is missing from {source.name}")
    expanded = subprocess.run([*common, "-E", source], check=True, capture_output=True).stdout
    for symbol in required[source.name]:
        if symbol.encode("ascii") not in expanded:
            raise RuntimeError(f"{source.name} is missing active CDC code: {symbol}")
    audited.add(source.name)
    print(f"EFI_AUDIT compiled source={source.relative_to(out)} CDC lease active", flush=True)


# Wire the same generated source directory that the inherited EFI build uses.
# The two anchors are in the final C compile and link, after all stage overlays.
before_compiler = r'''
install_cdc_lease(staged)
source = replace(source,
                 '        subprocess.run([*common, "-c", source, "-o", obj], check=True)',
                 '        audit_cdc_lease(common, source)\n'
                 '        subprocess.run([*common, "-c", source, "-o", obj], check=True)')
source = replace(source, '"/entry:efi_main", "/nodefaultlib",',
                 '"/entry:efi_main", "/include:yoga_usb_console_heartbeat", "/nodefaultlib",')
'''.lstrip()
attach_generated = (
    "final_entry = 'sys.argv = [str(recipe), \"--observe-installed=228\"]'\n"
    f"loader = replace(loader, final_entry, {before_compiler!r} + final_entry)\n"
    "final_env = '\"probe_metadata\": probe_metadata,'\n"
    "loader = replace(loader, final_env, final_env + ' \"audit_cdc_lease\": audit_cdc_lease,')\n"
)

parent_recipe = base / "build-run237.py"
source = parent_recipe.read_text(encoding="utf-8-sig")
for old, new in (("run237", "run238"), ("YOGA237", "YOGA238"), ('"233", "237"', '"233", "238"')):
    source = source.replace(old, new)
source = replace(source, '"yoga-vhe-run236"', '"yoga-vhe-run237"')
source = replace(source, '"parent": "run236"', '"parent": "run237"')
source = replace(source, 'assert pins["monitor_sha256"] != baseline["monitor_sha256"]',
                 'assert pins["monitor_sha256"] == baseline["monitor_sha256"]')

run233_entry = 'exec(compile(loader, str(recipe), "exec"),'
run233_env = '"__name__": "__main__", "prepare_stage": prepare_stage})'
source = replace(source, 'exec(compile(source, str(recipe), "exec"),',
                 f'source = replace(source, {run233_entry!r}, {attach_generated!r} + {run233_entry!r})\n'
                 f'source = replace(source, {run233_env!r}, '
                 """'"__name__": "__main__", "prepare_stage": prepare_stage, '
                        '"install_cdc_lease": install_cdc_lease, "audit_cdc_lease": audit_cdc_lease})')\n"""
                 'exec(compile(source, str(recipe), "exec"),')
source = replace(source, '"refine_observer": refine_observer})',
                 '"refine_observer": refine_observer, "install_cdc_lease": install_cdc_lease, '
                 '"audit_cdc_lease": audit_cdc_lease})')
exec(compile(source, str(parent_recipe), "exec"),
     {"__file__": __file__, "__name__": "__main__", "install_cdc_lease": install_cdc_lease,
      "audit_cdc_lease": audit_cdc_lease})

if audited != set(required):
    raise RuntimeError(f"Missing actual CDC compiler inputs: {set(required) - audited}")
manifest_path = out / "manifest.json"
manifest = json.loads(manifest_path.read_text())
manifest["boot_experiment"]["efi_cdc_sources"] = sorted(audited)
manifest["boot_experiment"]["efi_cdc_link_symbol"] = "yoga_usb_console_heartbeat"
manifest_path.write_text(json.dumps(manifest, indent=2) + "\n")
print("PASS run238 active EFI console preprocessing and required heartbeat link symbol", flush=True)
