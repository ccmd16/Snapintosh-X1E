from pathlib import Path
import dataclasses, runpy, struct, sys
a = runpy.run_path("read-stuck-waits.py")
raw = Path(sys.argv[1]).read_bytes()
print("raw_bytes", len(raw), "header", struct.unpack_from("<IIQ", raw))
norm = a["uncompress"](raw)
print("decoded_bytes", len(norm), "header", struct.unpack_from("<IIQ", norm))
at = 0
for _ in range(8):
    t, n, tag = struct.unpack_from("<IIQ", norm, at)
    print("item", at, hex(t), n, hex(tag))
    at += 16+n