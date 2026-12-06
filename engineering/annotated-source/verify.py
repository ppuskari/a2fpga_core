#!/usr/bin/env python3
"""Compare this educational mirror to Git blob IDs in the pinned manifest."""
import hashlib
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parent
MARKER = b"// EDU: "
manifest = json.loads((ROOT / "manifest.json").read_text(encoding="utf-8"))
annotated = {}
for index in ("fpga-annotations.json", "mcu-annotations.json", "integration-annotations.json", "support-annotations.json", "audio-support-annotations.json"):
    for entry in json.loads((ROOT / index).read_text(encoding="utf-8")):
        annotated[entry["path"]] = entry
failed = []
for entry in manifest["files"]:
    path = entry["path"]
    copy = ROOT / "source" / path
    if not copy.is_file():
        failed.append(f"MISSING {path}")
        continue
    data = copy.read_bytes()
    if path in annotated:
        data = b"".join(line for line in data.splitlines(keepends=True) if not line.startswith(MARKER))
    # Git autocrlf may change checkout bytes. Check exact bytes first,
    # then normal LF checkout normalization only if necessary.
    def blob_sha(b):
        return hashlib.sha1(b"blob " + str(len(b)).encode("ascii") + bytes([0]) + b).hexdigest()
    if blob_sha(data) != entry["sha"] and blob_sha(data.replace(b"\r\n", b"\n")) != entry["sha"]:
        failed.append(f"MISMATCH {path}")
if failed:
    print("\n".join(failed))
    raise SystemExit(1)
print(f"PASS {len(manifest['files'])} source/reference files; {len(annotated)} annotated")
