#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Export a kernel-only SNAPBOOT bundle to a new local build directory."""
import argparse
import hashlib
import json
import re
import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'probes'))

import monitor_work
import xnuboot as xb

MIB = 1 << 20
UEFI_PAGE_SIZE = 4096
WORK_ALIGNMENT = 1 << 16
REPORT_BYTES = WORK_ALIGNMENT  # REPORT_RESERVE in probes/run.py
PROFILE = 'j700ap-26A428'
HEADER = struct.Struct('<8sII10Q')  # SNAPBOOT v1
CHUNK = struct.Struct('<QQ')


def parse_resources(raw):
    """Read the five resource fields printed by q1n1 --yoga-resources."""
    if raw.startswith((b'\xff\xfe', b'\xfe\xff')):
        report = raw.decode('utf-16')
    elif b'\0' in raw:
        report = raw.decode('utf-16-le')
    else:
        report = raw.decode('utf-8-sig')
    if ('\0' in report or 'UEFI MEMORY MAP ERROR' in report
            or 'NO ALIGNED UEFI RAM CANDIDATE' in report):
        raise ValueError('resource report has no valid UEFI RAM candidate')

    report_lines = report.splitlines()

    def read_field(label):
        lines = [line for line in report_lines if line.startswith(label + ' ')]
        if len(lines) != 1:
            raise ValueError(f'resource report needs one {label} field')
        match = re.fullmatch(r'0x[0-9a-fA-F]{16}', lines[0][len(label) + 1:])
        if match is None:
            raise ValueError(f'resource report has an invalid {label} field')
        return int(match[0], 16)

    mmfr2 = read_field('MMFR2 EL1')
    nv = read_field('NV FIELD')
    if nv != ((mmfr2 >> 24) & 15):
        raise ValueError('NV FIELD does not match MMFR2 EL1 in the resource report')

    base = read_field('UEFI RAM CANDIDATE BASE')
    size = read_field('UEFI RAM CANDIDATE BYTES')
    if size % UEFI_PAGE_SIZE:
        raise ValueError('UEFI RAM candidate size is not a whole number of pages')
    return base, size, read_field('COUNTER HZ')


def export(args):
    guest_size = args.guest_mib * MIB
    report = args.resource_report.read_bytes() if args.resource_report else None
    if report is None:
        region_base, region_size = args.region_base, args.region_mib * MIB
        counter_hz = args.counter_hz
    else:
        region_base, region_size, counter_hz = parse_resources(report)
    region_end = region_base + region_size
    if not 0 < counter_hz < 1 << 32:
        raise ValueError('the host counter must be a nonzero 32-bit frequency')
    if region_base < 0 or region_size <= 0 or region_end > 1 << xb.STAGE2_IPA_BITS:
        raise ValueError('the host memory region must fit 36-bit physical addressing')
    if guest_size <= 0:
        raise ValueError('guest memory must be positive')
    if not 1 <= args.timeout <= 30:
        raise ValueError('the guest time budget must be between 1 and 30 seconds')

    monitor_bytes = args.monitor.read_bytes()
    if not 0 < len(monitor_bytes) <= 0x470000 - 0x3fc000:
        raise ValueError('monitor exceeds the code reservation in probes/run.py')
    output = (ROOT / 'build' / args.name).resolve()
    if output.parent != (ROOT / 'build').resolve() or output.exists():
        raise ValueError('choose a fresh directory name inside Snapintosh/build')

    xb.configure_guest(PROFILE, args.firmware_dir)
    xb.HOST_TIMEBASE_HZ = counter_hz
    xb.FRAMEBUFFER = None
    xb.place(region_base, region_size, guest_size)
    guest_end = xb.BOOTSTRAP_PA + xb.BOOTSTRAP_SPAN
    work_pa = (guest_end + WORK_ALIGNMENT - 1) & -WORK_ALIGNMENT
    report_pa = work_pa + monitor_work.WORK_SIZE
    if report_pa + REPORT_BYTES > region_end:
        raise ValueError('host memory does not fit guest RAM, work area and report')

    built = xb.build(xb.DEFAULT_KERNELCACHE)
    built.update(watchdog=args.timeout, let_panic=True)
    tables = built['tables']
    # Match the probe's ascending-address upload order. The builder inserts
    # overlays into larger handoff chunks. Fold those writes into one region
    # so the exported chunks have no dependence on write order.
    staged = dict(built['chunks'])
    staged.update(tables.chunks())
    staged[xb.PARAMS_PA] = xb.params_blob(built)
    chunks = []
    for pa, data in sorted(staged.items()):
        if not data or pa < region_base or pa + len(data) > guest_end:
            raise ValueError(f'guest chunk outside owned memory at {pa:#x}')
        if chunks and pa < chunks[-1][0] + len(chunks[-1][1]):
            base, previous = chunks[-1]
            section = bytearray(previous)
            offset = pa - base
            section[offset:offset + len(data)] = data
            chunks[-1] = (base, section)
        else:
            chunks.append((pa, data))

    entry_pa = tables.walk(built['entry'])
    required = (entry_pa, tables.walk(built['x1']), tables.walk(built['x2']),
                tables.walk(built['devicetree_va']), xb.PARAMS_PA, tables.root)
    for destination in required:
        if destination is None or not any(pa <= destination < pa + len(data) for pa, data in chunks):
            raise ValueError(f'unbacked XNU entry or handoff address: {destination!r}')

    header = HEADER.pack(b'SNAPBOOT', 1, 0, len(chunks), built['entry'], 0,
                         built['x1'], built['x2'], xb.PARAMS_PA, work_pa,
                         monitor_work.WORK_SIZE, report_pa, tables.root)
    record = {
        'profile': PROFILE,
        'layout_source': args.layout_source or ('measured' if report is not None else 'reference'),
        'ramdisk_included': False,
        'framebuffer_included': False,
        'host_counter_hz': counter_hz,
        'host_region': {'base': hex(region_base), 'size': region_size},
        'host_required_bytes': report_pa + REPORT_BYTES - region_base,
        'guest_bytes': guest_size,
        'guest_and_bootstrap_end': hex(guest_end),
        'guest_time_budget_seconds': args.timeout,
        'entry_va': hex(built['entry']),
        'entry_pa': hex(entry_pa),
        'device_tree_va': hex(built['devicetree_va']),
        'device_tree_bytes': built['devicetree_len'],
        'ttbr1_pa': hex(tables.root),
        'params_pa': hex(xb.PARAMS_PA),
        'work_pa': hex(work_pa),
        'work_bytes': monitor_work.WORK_SIZE,
        'report_pa': hex(report_pa),
        'report_bytes': REPORT_BYTES,
        'chunk_count': len(chunks),
        'monitor_bytes': len(monitor_bytes),
        'monitor_sha256': hashlib.sha256(monitor_bytes).hexdigest(),
    }
    if report is not None:
        record['resource_report_sha256'] = hashlib.sha256(report).hexdigest()

    output.mkdir(parents=True, exist_ok=False)
    records = output / 'guest_image.bin'
    monitor = output / 'xnuboot.bin'
    manifest = output / 'manifest.json'
    try:
        monitor.write_bytes(monitor_bytes)
        digest = hashlib.sha256()
        with records.open('xb') as image:
            image.write(header)
            digest.update(header)
            for pa, data in chunks:
                entry = CHUNK.pack(pa, len(data))
                image.write(entry)
                image.write(data)
                digest.update(entry)
                digest.update(data)
        record['guest_image_bytes'] = records.stat().st_size
        record['guest_image_sha256'] = digest.hexdigest()
        manifest.write_text(json.dumps(record, indent=2) + '\n', encoding='utf-8')
    except BaseException:
        for path in (manifest, records, monitor):
            path.unlink(missing_ok=True)
        output.rmdir()
        raise
    print(output)
    print(json.dumps(record, indent=2))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--name', required=True, help='new directory inside Snapintosh/build')
    parser.add_argument('--monitor', type=Path, required=True)
    parser.add_argument('--firmware-dir', type=Path)
    parser.add_argument('--resource-report', type=Path, help='yoga-resources.txt from the UEFI survey')
    parser.add_argument('--region-base', type=lambda text: int(text, 0))
    parser.add_argument('--region-mib', type=int)
    parser.add_argument('--guest-mib', type=int, default=384)
    parser.add_argument('--counter-hz', type=int)
    parser.add_argument('--layout-source', choices=('reference', 'measured'),
                        help='defaults to measured for a resource report and reference for explicit values')
    parser.add_argument('--timeout', type=int, default=15)
    args = parser.parse_args()
    reference = (args.region_base, args.region_mib, args.counter_hz)
    if args.resource_report is not None:
        if any(value is not None for value in reference):
            parser.error('--resource-report cannot be combined with explicit layout values')
    elif args.layout_source == 'measured' or any(value is None for value in reference):
        parser.error('use --resource-report or supply --region-base, --region-mib and --counter-hz for a reference layout')
    try:
        export(args)
    except (OSError, ValueError) as exc:
        parser.error(str(exc))


if __name__ == '__main__':
    main()
