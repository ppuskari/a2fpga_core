#!/usr/bin/env python3
"""Materialize exact released artifacts; never substitute a fresh FPGA build."""
import argparse
import hashlib
import json
from pathlib import Path
import zipfile

ROOT = Path(__file__).resolve().parents[1]
DEP = Path("deployment/M13-R70B")
KIT = DEP / "a2fpga-M13-R70B-P1R2-integrated.zip"
PNR = Path("boards/a2n20v2-Enhanced/impl/pnr")
MCU = Path("boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/build/build_out/a2n20_bl616_host_bl616.bin")
DISK = "M10-A2AUDIO-A7R7R2-UNIFIED-UI.po"
SHA = {
    "bin": "8a2c6a9064d2e35c2b63059516d36c49633775762466634d5687dfb853c4291c",
    "binx": "8e9ebb3f40f3d87845c27f57f23ed96f0b757878e0a7839d338fc8c0328a0b12",
    "fs": "dd4e5125f7d980681316369be73b1b2df33b744a89faa302f9ee1b46960e5e23",
    "stage2": "024f679fe17bb9667d459188028203f386dcd5c963a519c14f9ad93ab30982e9",
    "disk": "0fbdf2e8a91d3f5bb668b36a6aecf7f0ba877275f4dc4438b3df2d67f12949c1",
    "compat": "d7feca67fa6d572b9524e0d91eaf23d3db4bdd6c1c748cf7e94bad8910e8ed04",
    "oldkit": "20d8eae4d1a075f066c0becb8cf4c90b6dbb75a2a47f2de797f1951195bd7bda",
}
PREFIX = "M13-R70B/"
def digest(b): return hashlib.sha256(b).hexdigest()
def checked(b, expected):
    if digest(b) != expected:
        raise ValueError(f"hash mismatch: {digest(b)} != {expected}")
    return b
def write(path, b):
    path = ROOT / path
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(b)
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("compatibility_zip", type=Path)
    ap.add_argument("--original-kit", type=Path, default=ROOT / KIT)
    args = ap.parse_args()
    import io
    compat = checked(args.compatibility_zip.read_bytes(), SHA["compat"])
    oldkit = checked(args.original_kit.read_bytes(), SHA["oldkit"])
    with zipfile.ZipFile(io.BytesIO(compat)) as z:
        fpga = {ext: checked(z.read("R70B-Standard-P1R2." + ext), SHA[ext])
                for ext in ("bin", "binx", "fs")}
    if fpga["binx"][521:] != fpga["bin"]:
        raise ValueError("BINX does not contain the same payload")
    with zipfile.ZipFile(io.BytesIO(oldkit)) as z:
        files = {n[len(PREFIX):]: z.read(n) for n in z.namelist()
                 if n.startswith(PREFIX) and not n.endswith("/")}
    manifest = json.loads(files["manifest.json"])
    for name, info in manifest["files"].items():
        checked(files[name], info["sha256"])
        if len(files[name]) != info["size"]:
            raise ValueError(f"size mismatch: {name}")
    mcu = checked(files["mcu/bl616-stage2.bin"], SHA["stage2"])
    disk = checked(files["disk/" + DISK], SHA["disk"])
    # Keep previous logs, clearly labelled as independent build evidence.
    for name in list(files):
        if name.startswith("verification/fpga-"):
            files["verification/independent-rebuild/" + name.split("/")[-1]] = files.pop(name)
    files["verification/independent-rebuild/README.md"] = (
        "Historical timing-clean independent build, NOT the golden selected FPGA.\n"
        "Its report does not certify the hardware-approved image.\n").encode()
    for ext, b in fpga.items():
        files["fpga/R70B-Standard-P1R2." + ext] = b
    for path in ("deployment/M13-R70B/README.md", "docs/releases/M13-R70B-BUILD.md",
                 "docs/releases/M13-R70B-USER.md", "docs/releases/audit/README.md",
                 "docs/releases/audit/branch-tips.tsv", "docs/releases/audit/branch-only-paths.tsv"):
        files[path] = (ROOT / path).read_bytes()
    files["START-HERE.md"] = (
        "# M13 R70B integrated R1\n\n"
        "The FPGA is the owner's exact hardware-approved R70B P1R2; select one BIN/BINX/FS.\n"
        "Read deployment/M13-R70B/README.md and docs/releases/M13-R70B-{BUILD,USER}.md.\n"
        "Stage2 is compile-verified for example endpoint 192.168.7.74 only. Keep a working MCU.\n"
        "The ProDOS disk is unchanged. Build the native Windows rack locally.\n"
        "Full source: https://github.com/ppuskari/a2fpga_core/tree/M13-R70B-P1R2-R1\n"
        "Verify SHA256SUMS.txt before using the files.\n").encode()
    files.pop("manifest.json")
    files.pop("SHA256SUMS.txt")
    manifest["release"] = "M13-R70B-P1R2-R1"
    manifest["fpga_status"] = "owner-confirmed hardware-tested golden; all formats pinned"
    manifest["fpga_compatibility_zip_sha256"] = SHA["compat"]
    manifest["files"] = {n: {"size": len(b), "sha256": digest(b)} for n, b in sorted(files.items())}
    files["manifest.json"] = (json.dumps(manifest, indent=2) + "\n").encode()
    files["SHA256SUMS.txt"] = "".join(f"{digest(b)}  {n}\n" for n,b in sorted(files.items())).encode()
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for name, b in sorted(files.items()):
            info = zipfile.ZipInfo(PREFIX + name, (2027,1,1,0,0,0))
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o644 << 16
            z.writestr(info, b, compresslevel=9)
    outputs = {KIT: out.getvalue(), DEP / "M13-R70B-P1R2-FPGA-compatibility.zip": compat,
               MCU: mcu, DEP / DISK: disk}
    for ext, b in fpga.items():
        outputs[PNR / ("a2n20v2_enhanced_fb." + ext)] = b
    for path, b in outputs.items():
        write(path, b)
    write(DEP / "release-files.sha256", "".join(f"{digest(b)}  {p.as_posix()}\n" for p,b in sorted(outputs.items())).encode())
    assets = {p.name: b for p,b in outputs.items() if p.parent == DEP}
    write(DEP / "SHA256SUMS.txt", "".join(f"{digest(b)}  {n}\n" for n,b in sorted(assets.items())).encode())
    print("Golden SHA256, original kit manifest, BINX payload, Stage2 and disk verified.")
if __name__ == "__main__":
    main()
