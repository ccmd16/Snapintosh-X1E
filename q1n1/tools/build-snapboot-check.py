#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build an AArch64 UEFI preflight app pinned to a local SNAPBOOT manifest."""

import argparse
import json
import subprocess
import tempfile
from pathlib import Path

UEFI = Path(__file__).resolve().parents[1] / 'platform' / 'uefi'


def write_pins(manifest, path, *, allow_ramdisk=False):
    base = int(manifest['host_region']['base'], 16)
    guest_end = int(manifest['guest_and_bootstrap_end'], 16)
    reserve = manifest['host_required_bytes']
    entry = int(manifest['entry_pa'], 16)
    monitor_bytes = manifest['monitor_bytes']
    image_bytes = manifest['guest_image_bytes']
    max_image_bytes = (4 << 30) - 1 if allow_ramdisk else (1 << 30)
    if (not 0 < base < guest_end <= base + reserve - (1 << 16)
            or (base | guest_end | reserve) & 4095
            or reserve > manifest['host_region']['size'] or base + reserve > 1 << 36
            or not base <= entry < guest_end or not 0 < monitor_bytes <= 1 << 20
            or not 96 < image_bytes <= max_image_bytes
            or (manifest['ramdisk_included'] and not allow_ramdisk)
            or manifest['framebuffer_included']):
        raise ValueError('manifest does not describe a supported SNAPBOOT layout')

    fields = {'base': base, 'guest_end': guest_end, 'reserve_bytes': reserve,
              'entry_pa': entry, 'monitor_bytes': monitor_bytes, 'image_bytes': image_bytes}
    lines = ['static const struct snapboot_pins pins = {']
    for name, value in fields.items():
        lines.append(f'    .{name} = UINT64_C({value:#x}),')

    for name, key in (('monitor_sha', 'monitor_sha256'), ('image_sha', 'guest_image_sha256')):
        digest = bytes.fromhex(manifest[key])
        if len(digest) != 32:
            raise ValueError(f'invalid digest in {key}')
        lines.append(f'    .{name} = {{')
        for offset in range(0, len(digest), 8):
            values = ', '.join(f'0x{byte:02x}' for byte in digest[offset:offset + 8])
            lines.append(f'        {values},')
        lines.append('    },')

    lines.extend(('};', ''))
    path.write_text('\n'.join(lines), encoding='ascii')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('manifest', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--source', default='snapboot-check',
                        help='source stem under platform/uefi to build and link')
    parser.add_argument('--define', action='append', default=[],
                        help='extra preprocessor definition for the build')
    parser.add_argument('--extra-source', action='append', default=[],
                        help='extra C source stem under platform/uefi to compile and link')
    parser.add_argument('--allow-ramdisk', action='store_true',
                        help='allow manifests with ramdisk_included=true (up to 4 GiB-1)')
    parser.add_argument('--clang', default='clang')
    parser.add_argument('--lld-link', default='lld-link')
    args = parser.parse_args()
    if args.output.exists():
        parser.error(f'choose a fresh output path: {args.output}')

    try:
        manifest = json.loads(args.manifest.read_text(encoding='utf-8'))
        with tempfile.TemporaryDirectory() as name:
            scratch = Path(name)
            write_pins(manifest, scratch / 'snapboot-pins.h', allow_ramdisk=args.allow_ramdisk)
            objects = []
            sources = (args.source, 'sha256', 'fbcon') if args.source.startswith('snapboot-boot') else (args.source, 'sha256')
            sources = (*sources, *args.extra_source)
            for source in sources:
                obj = scratch / f'{source}.obj'
                subprocess.run([
                    args.clang, '--target=aarch64-pc-windows-msvc', '-O2',
                    '-ffreestanding', '-fno-builtin', '-fno-stack-protector', '-fshort-wchar',
                    '-mgeneral-regs-only', '-Wall', '-Wextra', '-Werror', '-I', str(scratch),
                    *[f'-D{define}' for define in args.define],
                    '-c', str(UEFI / f'{source}.c'), '-o', str(obj),
                ], check=True)
                objects.append(str(obj))

            app = scratch / (args.source + '.efi')
            subprocess.run([
                args.lld_link, '/subsystem:efi_application', '/entry:efi_main',
                '/nodefaultlib', '/machine:arm64', '/dynamicbase', f'/out:{app}', *objects,
            ], check=True)
            with args.output.open('xb') as output:
                output.write(app.read_bytes())
    except (OSError, ValueError, TypeError, KeyError, subprocess.CalledProcessError) as exc:
        parser.error(str(exc))


if __name__ == '__main__':
    main()
