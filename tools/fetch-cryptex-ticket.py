#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Fetch an official Apple TSS Cryptex1,Ticket (IM4M) using exact BuildManifest.plist fields."""
import argparse
import plistlib
import urllib.request
import uuid
from pathlib import Path


def _pi(v):
    if isinstance(v, int):
        return v
    if isinstance(v, str) and v.startswith(("0x", "0X")):
        return int(v, 16)
    return v


def send_tss(req):
    body = plistlib.dumps(req, fmt=plistlib.FMT_XML)
    http_req = urllib.request.Request(
        "http://gs.apple.com/TSS/controller?action=2",
        data=body,
        headers={
            "Content-Type": "text/xml; charset=utf-8",
            "User-Agent": "InetURL/1.0",
        },
        method="POST",
    )
    with urllib.request.urlopen(http_req, timeout=20) as resp:
        raw = resp.read().decode("utf-8", errors="replace")
    first = raw.splitlines()[0][:140]
    if "REQUEST_STRING=" in raw:
        res = plistlib.loads(raw.split("REQUEST_STRING=", 1)[1].encode("utf-8"))
        return first, res
    return first, None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--manifest", type=Path,
                    default=Path("/mnt/c/Users/12/Documents/工程机/Snapintosh-X1E/build/yoga-vhe-run120/BuildManifest.plist"))
    ap.add_argument("--device-class", default="j614sap")
    ap.add_argument("--ecid", type=lambda s: int(s, 0), default=0)
    ap.add_argument("--out", type=Path, required=True)
    args = ap.parse_args()

    bm = plistlib.loads(args.manifest.read_bytes())
    bi_j = next(b for b in bm["BuildIdentities"]
                if b["Info"].get("DeviceClass") == args.device_class and b["Info"].get("RestoreBehavior") == "Erase")
    bi_v = next(b for b in bm["BuildIdentities"]
                if b["Info"].get("DeviceClass") == "vma2macosap" and b["Info"].get("RestoreBehavior") == "Erase")

    print("=== Cryptex1 fields: j614sap vs vma2macosap ===")
    for k in sorted(set(list(bi_j.keys()) + list(bi_v.keys()))):
        if k.startswith("Cryptex1,"):
            print(f"  {k}: {args.device_class}={bi_j.get(k)!r}  vma2macosap={bi_v.get(k)!r}")

    # Check if manifest Cryptex1 digests are identical between j614sap and vma2macosap
    same_digests = all(
        bi_j["Manifest"].get(k, {}).get("Digest") == bi_v["Manifest"].get(k, {}).get("Digest")
        for k in bi_j["Manifest"] if k.startswith("Cryptex1,")
    )
    print(f"  Manifest Cryptex1 digests identical (j614sap == vma2macosap): {same_digests}")

    # Try libtatsu-style Cryptex1 TSS requests
    base_manifest = {}
    for k, v in bi_j["Manifest"].items():
        if k.startswith("Cryptex1,"):
            base_manifest[k] = {ik: iv for ik, iv in v.items() if ik != "Info"}

    for label, overrides in [
        ("v1-raw-bi-strings-n32", {"raw": True, "nlen": 32, "drop_ap": False}),
        ("v2-raw-bi-strings-n48", {"raw": True, "nlen": 48, "drop_ap": False}),
        ("v3-int-n48-no-ap", {"raw": False, "nlen": 48, "drop_ap": True}),
        ("v4-int-n32-no-ap-no-keyalg", {"raw": False, "nlen": 32, "drop_ap": True, "drop_ka": True}),
        ("v5-int-n48-with-ap-no-keyalg", {"raw": False, "nlen": 48, "drop_ap": False, "drop_ka": True}),
        ("v6-libtatsu-exact", {"libtatsu": True}),
    ]:
        req = {
            "@HostPlatformInfo": "mac",
            "@VersionInfo": "libauthinstall-1033.0.0",
            "@UUID": str(uuid.uuid4()).upper(),
            "@Cryptex1,Ticket": True,
        }
        if overrides.get("libtatsu"):
            req.update({
                "ApECID": args.ecid,
                "Cryptex1,ChipID": _pi(bi_j["Cryptex1,ChipID"]),
                "Cryptex1,Type": _pi(bi_j["Cryptex1,Type"]),
                "Cryptex1,SubType": _pi(bi_j["Cryptex1,SubType"]),
                "Cryptex1,ProductClass": _pi(bi_j["Cryptex1,ProductClass"]),
                "Cryptex1,NonceDomain": _pi(bi_j["Cryptex1,NonceDomain"]),
                "Cryptex1,Nonce": bytes(32),
                "Cryptex1,Version": bi_j["Cryptex1,Version"],
                "Cryptex1,PreauthorizationVersion": bi_j["Cryptex1,PreauthorizationVersion"],
                "Cryptex1,ProductionMode": True,
                "Cryptex1,UseProductClass": True,
                "Cryptex1,FakeRoot": False,
                "Cryptex1,UDID": uuid.uuid4().bytes,
            })
        else:
            req["ApECID"] = args.ecid
            req["ApProductionMode"] = True
            req["ApSecurityDomain"] = _pi(bi_j.get("ApSecurityDomain", 1))
            req["ApSecurityMode"] = True
            if not overrides.get("drop_ap"):
                req["ApBoardID"] = _pi(bi_j["ApBoardID"])
                req["ApChipID"] = _pi(bi_j["ApChipID"])
            req["Cryptex1,Nonce"] = bytes(overrides["nlen"])
            req["Cryptex1,ProductionMode"] = True
            req["Cryptex1,UseProductClass"] = True
            req["Cryptex1,FakeRoot"] = False
            for k, v in bi_j.items():
                if k.startswith("Cryptex1,"):
                    if overrides.get("drop_ka") and k == "Cryptex1,KeyAlgorithm":
                        continue
                    req[k] = v if overrides.get("raw") else _pi(v)
        req.update(base_manifest)
        first, res = send_tss(req)
        print(f"  [{label}] -> {first}")
        if res and "Cryptex1,Ticket" in res:
            tk = res["Cryptex1,Ticket"]
            args.out.parent.mkdir(parents=True, exist_ok=True)
            args.out.write_bytes(tk)
            print(f"SUCCESS! Saved Cryptex1,Ticket ({len(tk)} bytes) -> {args.out}")
            return
    raise SystemExit("All TSS variants failed")


if __name__ == "__main__":
    main()
