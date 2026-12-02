#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Export a Yoga Slim 7x SNAPBOOT bundle with an authenticated IOKit BaseSystem RAMDisk."""
import argparse
from dataclasses import replace
import hashlib
import json
import shutil
import struct
import sys
import time
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SNAP_ROOT = REPO_ROOT / 'Snapintosh'
sys.path.insert(0, str(SNAP_ROOT / 'probes'))
sys.path.insert(0, str(SNAP_ROOT / 'tools'))

import xnuboot as xb  # noqa: E402
from trustcache import TrustCacheSpec, parse_v2 as parse_trustcache_v2  # noqa: E402


HOST_REGION_BASE = 0x880000000
HOST_REGION_SIZE = 32212254720  # 30 GiB measured on Yoga Slim 7x (32 GB)
HOST_COUNTER_HZ = 19200000
WORK_BYTES = 251658240  # 240 MiB (matches run55)
REPORT_BYTES = 65536


def coalesce_chunks(ordered_items):
    """Merge overlapping (pa, data) chunks in insertion order so later writes win.

    Non-overlapping chunks (such as a multi-GiB mmap'd RAMDisk) are kept as-is
    without copying. Returns a sorted list of strictly disjoint (pa, data).
    """
    # Maintain sorted disjoint list of [start, end, data]
    intervals = []
    for pa, data in ordered_items:
        n = len(data)
        if n == 0:
            continue
        start, end = pa, pa + n
        # Find any existing intervals that overlap [start, end)
        overlapping = [idx for idx, iv in enumerate(intervals)
                       if iv[0] < end and start < iv[1]]
        if not overlapping:
            intervals.append([start, end, data])
            intervals.sort(key=lambda iv: iv[0])
            continue
        # Merge all overlapping intervals plus the new write into one bytearray
        new_start = min(start, intervals[overlapping[0]][0])
        new_end = max(end, intervals[overlapping[-1]][1])
        buf = bytearray(new_end - new_start)
        for idx in overlapping:
            iv_s, iv_e, iv_d = intervals[idx]
            buf[iv_s - new_start:iv_e - new_start] = iv_d
        buf[start - new_start:end - new_start] = data
        for idx in reversed(overlapping):
            del intervals[idx]
        intervals.append([new_start, new_end, bytes(buf)])
        intervals.sort(key=lambda iv: iv[0])
    return [(iv[0], iv[2]) for iv in intervals]


def verify_snapboot_invariants(sorted_chunks, base, guest_end, entry_pa, params_pa, ttbr1_pa):
    """Mirror snapboot-boot.c load_image() checks so invalid bundles fail at build time."""
    prev_end = base
    entry_loaded = params_loaded = ttbr1_loaded = False
    for i, (pa, data) in enumerate(sorted_chunks):
        n = len(data)
        if pa < prev_end or pa >= guest_end or n == 0 or n > guest_end - pa:
            raise ValueError(
                f'chunk #{i} violates snapboot load_image invariant: '
                f'pa={pa:#x} len={n:#x} prev_end={prev_end:#x} guest_end={guest_end:#x}'
            )
        prev_end = pa + n
        if pa <= entry_pa < pa + n:
            entry_loaded = True
        if pa <= params_pa < pa + n:
            params_loaded = True
        if pa <= ttbr1_pa < pa + n:
            ttbr1_loaded = True
    if not (entry_loaded and params_loaded and ttbr1_loaded):
        raise ValueError(
            f'missing required address in chunks: '
            f'entry={entry_loaded} params={params_loaded} ttbr1={ttbr1_loaded}'
        )


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--out-dir', type=Path, required=True)
    ap.add_argument('--profile', default='j700ap-26A428-no-clpc')
    ap.add_argument('--guest-mib', type=int, default=3072)
    ap.add_argument('--ramdisk', type=Path,
                    default=SNAP_ROOT / 'downloads/extracted/j700ap/basesystem-26A428.apfs')
    ap.add_argument('--root-hash', type=Path,
                    default=SNAP_ROOT / 'downloads/extracted/j700ap/basesystem-26A428.root-hash')
    ap.add_argument('--ramdisk-mode', choices=('iokit', 'md0'), default='iokit')
    ap.add_argument('--image-sha256',
                    help='optional host-side raw APFS container SHA-256 override '
                         '(root-hash payload SHA-256 remains strictly pinned)')
    ap.add_argument('--trust-cache', type=Path,
                    help='optional static v2 trust cache payload (e.g. basesystem-26A428.trustcache)')
    ap.add_argument('--trust-cache-sha256',
                    help='expected SHA-256 of --trust-cache payload')
    ap.add_argument('--isc-image', type=Path,
                    help='optional raw APFS iBootSystemContainer (ISC) xART image for GPT RAMDisk')
    ap.add_argument('--monitor', type=Path,
                    default=REPO_ROOT / 'build/yoga-vhe-run55/xnuboot.bin')
    ap.add_argument('--resource-report-sha256',
                    default='b1b3dc9651c22c3516153f8d6d19c8dcb94402ffe88724b9f1d6a49e6c8bc2eb')
    ap.add_argument('--watchdog-seconds', type=int, default=28)
    args = ap.parse_args()

    out_dir = args.out_dir
    out_dir.mkdir(parents=True, exist_ok=True)
    image_path = out_dir / 'guest_image.bin'
    manifest_path = out_dir / 'manifest.json'
    monitor_dst = out_dir / 'xnuboot.bin'
    if image_path.exists() or manifest_path.exists():
        raise SystemExit(f'refusing to overwrite existing bundle in {out_dir}')

    if not args.monitor.is_file():
        raise SystemExit(f'monitor not found: {args.monitor}')
    monitor_bytes_data = args.monitor.read_bytes()
    monitor_sha256 = hashlib.sha256(monitor_bytes_data).hexdigest()

    xb.configure_guest(args.profile)
    if args.image_sha256:
        if xb.GUEST_PROFILE.root_hash is None:
            raise SystemExit(f'profile {args.profile} has no root_hash spec')
        xb.GUEST_PROFILE = replace(
            xb.GUEST_PROFILE,
            root_hash=replace(xb.GUEST_PROFILE.root_hash, image_sha256=args.image_sha256.lower()),
        )
    trust_cache_sha256 = None
    if args.trust_cache is not None:
        if not args.trust_cache.is_file():
            raise SystemExit(f'trust cache not found: {args.trust_cache}')
        tc_bytes = args.trust_cache.read_bytes()
        tc_sha256 = hashlib.sha256(tc_bytes).hexdigest()
        if args.trust_cache_sha256 and tc_sha256 != args.trust_cache_sha256.lower():
            raise SystemExit(
                f'trust cache sha256 mismatch: got {tc_sha256}, expected {args.trust_cache_sha256.lower()}'
            )
        parsed_tc = parse_trustcache_v2(tc_bytes)
        xb.GUEST_PROFILE = replace(
            xb.GUEST_PROFILE,
            trust_cache=TrustCacheSpec(
                filename=str(args.trust_cache.resolve()),
                component='BaseSystemTrustCache',
                member=args.trust_cache.name,
                component_sha256='',
                component_sha384='',
                payload_sha256=tc_sha256,
                entries=parsed_tc['count'],
                im4p_type='bstc',
            ),
        )
        trust_cache_sha256 = tc_sha256
    xb.HOST_TIMEBASE_HZ = HOST_COUNTER_HZ
    guest_span = args.guest_mib << 20
    xb.place(HOST_REGION_BASE, HOST_REGION_SIZE, guest_span)

    isc_sha256 = None
    isc_bytes = 0
    if args.isc_image is not None:
        if not args.isc_image.is_file():
            raise SystemExit(f'ISC image not found: {args.isc_image}')
        isc_bytes = args.isc_image.stat().st_size
        ih = hashlib.sha256()
        with args.isc_image.open('rb') as f:
            for blk in iter(lambda: f.read(1 << 22), b''):
                ih.update(blk)
        isc_sha256 = ih.hexdigest()

    built = xb.build(
        str(xb.DEFAULT_KERNELCACHE),
        ramdisk=str(args.ramdisk),
        root_hash=str(args.root_hash),
        ramdisk_mode=args.ramdisk_mode,
        isc_image=str(args.isc_image) if args.isc_image is not None else None,
    )
    built['watchdog'] = 15

    ordered_items = list(built['chunks'].items())
    for pa, page in built['tables'].chunks():
        ordered_items.append((pa, bytes(page)))
    ordered_items.append((xb.PARAMS_PA, xb.params_blob(built)))

    guest_end = xb.BOOTSTRAP_PA + xb.BOOTSTRAP_SPAN
    work_pa = (guest_end + 65535) & ~65535
    report_pa = work_pa + WORK_BYTES
    reserve_bytes = (report_pa + REPORT_BYTES) - HOST_REGION_BASE

    entry_pc = built['entry']
    entry_pa = xb.IMAGE_PA + (entry_pc - built['vmin'])

    sorted_chunks = coalesce_chunks(ordered_items)
    verify_snapboot_invariants(
        sorted_chunks, HOST_REGION_BASE, guest_end, entry_pa, xb.PARAMS_PA, built['tables'].root
    )
    print(f'Coalesced {len(ordered_items)} raw chunks -> {len(sorted_chunks)} disjoint chunks (invariants PASS)')
    header = struct.pack(
        '<8sIIQQQQQQQQQQ',
        b'SNAPBOOT',
        1,
        0,
        len(sorted_chunks),
        entry_pc,
        0,
        built['x1'],
        built['x2'],
        xb.PARAMS_PA,
        work_pa,
        WORK_BYTES,
        report_pa,
        built['tables'].root,
    )

    h = hashlib.sha256()
    total_written = 0
    with image_path.open('wb') as f:
        f.write(header)
        h.update(header)
        total_written += len(header)
        for pa, data in sorted_chunks:
            ch = struct.pack('<QQ', pa, len(data))
            f.write(ch)
            h.update(ch)
            f.write(data)
            h.update(data)
            total_written += len(ch) + len(data)

    image_sha256 = h.hexdigest()
    shutil.copyfile(args.monitor, monitor_dst)

    manifest = {
        'profile': args.profile,
        'layout_source': 'measured',
        'ramdisk_included': True,
        'isc_included': args.isc_image is not None,
        'isc_image_bytes': isc_bytes,
        'isc_image_sha256': isc_sha256,
        'trust_cache_entries': built['trust_entries'],
        'trust_cache_sha256': trust_cache_sha256,
        'framebuffer_included': False,
        'host_counter_hz': HOST_COUNTER_HZ,
        'host_region': {
            'base': f'{HOST_REGION_BASE:#x}',
            'size': HOST_REGION_SIZE,
        },
        'host_required_bytes': reserve_bytes,
        'guest_bytes': guest_span,
        'guest_and_bootstrap_end': f'{guest_end:#x}',
        'guest_time_budget_seconds': 15,
        'entry_va': f'{entry_pc:#x}',
        'entry_pa': f'{entry_pa:#x}',
        'device_tree_va': f'{built["devicetree_va"]:#x}',
        'device_tree_bytes': built['devicetree_len'],
        'ttbr1_pa': f'{built["tables"].root:#x}',
        'params_pa': f'{xb.PARAMS_PA:#x}',
        'work_pa': f'{work_pa:#x}',
        'work_bytes': WORK_BYTES,
        'report_pa': f'{report_pa:#x}',
        'report_bytes': REPORT_BYTES,
        'chunk_count': len(sorted_chunks),
        'monitor_bytes': len(monitor_bytes_data),
        'monitor_sha256': monitor_sha256,
        'resource_report_sha256': args.resource_report_sha256,
        'guest_image_bytes': total_written,
        'guest_image_sha256': image_sha256,
        'pmu_rtc_fallback_utc_epoch_us': time.time_ns() // 1000,
        'yoga_monitor_watchdog_seconds': args.watchdog_seconds,
    }
    manifest_path.write_text(json.dumps(manifest, indent=2) + '\n', encoding='utf-8')

    print(f'Wrote {image_path} ({total_written} bytes, sha256={image_sha256})')
    print(f'Wrote {manifest_path}')
    print(f'Copied {monitor_dst} ({len(monitor_bytes_data)} bytes, sha256={monitor_sha256})')
    print(f'Layout: base={HOST_REGION_BASE:#x} guest_end={guest_end:#x} '
          f'work={work_pa:#x} report={report_pa:#x} reserve={reserve_bytes / (1<<20):.1f} MiB')


if __name__ == '__main__':
    main()
