#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Observe the native display stack around WindowServer and compositor startup."""

from pathlib import Path
import runpy

previous = runpy.run_path(str(Path(__file__).resolve().parents[1] / "yoga-vhe-run227/gui-observer.py"))
WATCHDOG = previous["WATCHDOG"]
OBSERVER_SECONDS = previous["OBSERVER_SECONDS"]
NETWORK_SAMPLES = previous["NETWORK_SAMPLES"]
USB_ROLE_SECONDS = previous["USB_ROLE_SECONDS"]
DISPLAY_SAMPLES = (300, 440, 550)


def configure(observer: str) -> str:
    observer = previous["configure"](observer)

    def replace(old: str, new: str) -> None:
        nonlocal observer
        if observer.count(old) != 1:
            raise ValueError(f"expected one run228 observer anchor: {old!r}")
        observer = observer.replace(old, new, 1)

    before = " ".join(map(str, previous["DISPLAY_SAMPLES"]))
    after = " ".join(map(str, DISPLAY_SAMPLES))
    replace(f"display_targets=({before})", f"display_targets=({after})")
    replace('category == "DisplayState" OR message CONTAINS[c] "digital mode"',
            'category == "DisplayState" OR message CONTAINS[c] "digital mode"'
            ' OR message CONTAINS[c] "relbuf" OR message CONTAINS[c] "IOFB"'
            ' OR message CONTAINS[c] "vsync" OR message CONTAINS[c] "TimingEnable"')
    replace('name == "loginwindow" || name ~', 'name == "loginwindow" || name == "Finder"'
            ' || name == "Dock" || name == "SystemUIServer" || name ~')
    replace('AdrenoScanoutRowBytes|DisplayWidth|DisplayHeight|DPTimingModeId|IOFBOnline',
            'AdrenoScanoutRowBytes|AdrenoScanoutWidth|AdrenoScanoutHeight|DisplayWidth|DisplayHeight'
            '|DPTimingModeId|IOFBOnline|IOFBCurrentDisplayMode|IOFBCurrentPixelDepth')
    replace('AdrenoScanoutRowBytes DisplayWidth DisplayHeight DPTimingModeId IOFBOnline',
            'AdrenoScanoutRowBytes AdrenoScanoutWidth AdrenoScanoutHeight DisplayWidth DisplayHeight'
            ' DPTimingModeId IOFBOnline IOFBCurrentDisplayMode IOFBCurrentPixelDepth')
    return observer
