#!/usr/bin/env python3
"""Prepare/check the complete Enhanced Tang Nano 20K FPGA ROM inventory.

No manual ROM extraction: the original, redistribution-safe SSI263 banks are
tracked in Git; this verifies them against deterministic local generators.

Apple's SynthLAB sample bytes are a separate third-party work, so the exact
piano sustain ROM is derived on the developer's computer from the publicly
accessible, pinned synthLAB.po or a user-supplied offline disk image. It is
verified before any Gowin synthesis. No fake/zero piano samples are substituted.

Examples:
  python tools/prepare_enhanced_assets.py
  python tools/prepare_enhanced_assets.py --check
  python tools/prepare_enhanced_assets.py --disk C:/images/synthLAB.po
  python tools/prepare_enhanced_assets.py --offline
"""
from __future__ import annotations

import argparse
import os
import shutil
import tempfile
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
HDL = ROOT / "boards/a2n20v2-Enhanced/hdl"
EXTRACT = ROOT / "tools/extract_synthlab_piano.py"
PIANO = HDL / "piano_multisustain.mem"
ROM_CHECKS = (
    ("ssi263_voice.mem", "generate_ssi263_voice.py"),
    ("ssi263_p8_params.mem", "generate_ssi263_p8_roms.py"),
    ("ssi263_p8_coefs.mem", "generate_ssi263_p8_roms.py"),
    ("ssi263_p8_glottal.mem", "generate_ssi263_p8_roms.py"),
    ("ssi263_p9_f2nas.mem", "generate_ssi263_p9_nas_rom.py"),
    ("ssi263_p9_outfir.mem", "generate_ssi263_p9_output_fir.py"),
)

# Seven ROM images used by the Enhanced FPGA project: six SSI263 tables and
# the seven-zone SynthLAB piano ROM. Sizes refer to $readmemh words, not text
# file byte sizes. Generators/extractor verify the actual contents separately.
ROM_FORMATS = {
    "ssi263_voice.mem": (8192, 2),       # 64 phonemes x 128 PCM bytes
    "ssi263_p8_params.mem": (64, 8),
    "ssi263_p8_coefs.mem": (50, 14),
    "ssi263_p8_glottal.mem": (64, 4),
    "ssi263_p9_f2nas.mem": (256, 14),
    "ssi263_p9_outfir.mem": (193, 4),
    "piano_multisustain.mem": (1408, 8), # 5632 PCM bytes, seven sustain zones
}


def verify_seven_rom_inventory() -> None:
    expected = {name for name, _ in ROM_CHECKS} | {PIANO.name}
    if set(ROM_FORMATS) != expected:
        raise RuntimeError("Enhanced ROM inventory drift: update ROM_FORMATS")

    project = (ROOT / "boards/a2n20v2-Enhanced/a2n20v2_enhanced.gprj").read_text(
        encoding="utf-8")
    for name, (word_count, hex_width) in ROM_FORMATS.items():
        rom = HDL / name
        if not rom.is_file():
            raise RuntimeError(f"Missing required Enhanced FPGA ROM: {rom}")
        lines = rom.read_text(encoding="ascii").splitlines()
        if len(lines) != word_count:
            raise RuntimeError(
                f"{name}: {len(lines)} ROM words; expected {word_count}")
        if any(len(line) != hex_width or
               any(c not in "0123456789abcdefABCDEF" for c in line)
               for line in lines):
            raise RuntimeError(f"{name}: malformed or wrong-width hex words")
        if f'path="hdl/{name}"' not in project:
            raise RuntimeError(f"Missing Gowin project ROM dependency: hdl/{name}")
        print(f"  ROM ready: {name} ({word_count} x {hex_width * 4} bits)")
    print("PASS: all seven ROM files are valid and included in the Gowin project")


def invoke(tool: str, *args: object) -> None:
    command = [sys.executable, str(ROOT / "tools" / tool), *(str(a) for a in args)]
    cp = subprocess.run(command, cwd=ROOT, check=False)
    if cp.returncode:
        raise RuntimeError(f"ROM preparation failed: {tool} {' '.join(map(str, args))}")


def reuse_worktree_piano() -> bool:
    """Hydrate a new worktree from an already verified local asset.
    
    Only inspect registered worktrees of this repository. Never change
    another worktree or accept an unchecked PCM file. The generated ROM
    remains ignored by Git; --check remains strictly read-only.
    """
    try:
        cp = subprocess.run(
            ["git", "-C", str(ROOT), "worktree", "list", "--porcelain", "-z"],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
    except OSError:
        return False
    if cp.returncode:
        return False
    for field in cp.stdout.split(b"\0"):
        if not field.startswith(b"worktree "):
            continue
        source = Path(os.fsdecode(field[len(b"worktree "):])) / PIANO.relative_to(ROOT)
        if not source.is_file() or source.resolve() == PIANO.resolve():
            continue
        # Copy to a temporary file in this worktree, then validate that
        # exact copy. Invalid or inaccessible candidates are skipped.
        tmp = None
        try:
            with tempfile.NamedTemporaryFile(
                    dir=PIANO.parent, prefix=".piano-", suffix=".mem",
                    delete=False) as fp:
                tmp = Path(fp.name)
            shutil.copyfile(source, tmp)
            result = subprocess.run(
                [sys.executable, str(EXTRACT), "--check", "--out", str(tmp)],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
            if result.returncode:
                print(f"Skipping invalid cached SynthLAB ROM: {source}", file=sys.stderr)
                continue
            os.replace(tmp, PIANO)
            print(f"Reused verified SynthLAB ROM from {source}")
            return True
        except OSError as exc:
            print(f"Skipping inaccessible cached SynthLAB ROM: {exc}", file=sys.stderr)
        finally:
            if tmp is not None:
                tmp.unlink(missing_ok=True)
    return False


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--check", action="store_true",
                    help="verify all existing ROMs without generating/downloading anything")
    ap.add_argument("--offline", action="store_true",
                    help="reuse a verified ROM in this or another registered worktree, or --disk; never access network")
    ap.add_argument("--disk", type=Path,
                    help="local original 800KiB ProDOS-order synthLAB.po")
    opts = ap.parse_args()

    # Generate/check once per tool: P8 generates three .mem files at once.
    tools = dict.fromkeys(tool for _, tool in ROM_CHECKS)
    for tool in tools:
        paths = [HDL / name for name, source in ROM_CHECKS if source == tool]
        if all(path.is_file() for path in paths):
            invoke(tool, "--check")
        else:
            if opts.check:
                missing = ", ".join(str(path) for path in paths if not path.exists())
                raise RuntimeError("Missing SSI263 ROM(s): " + missing)
            invoke(tool)
            invoke(tool, "--check")

    disk = opts.disk
    if disk is None:
        configured = os.environ.get("A2FPGA_SYNTHLAB_DISK", "").strip()
        disk = Path(configured) if configured else None

    if PIANO.is_file():
        try:
            invoke("extract_synthlab_piano.py", "--check", "--out", PIANO)
        except RuntimeError as exc:
            if opts.check:
                raise
            print("Existing SynthLAB ROM failed verification: will re-extract"
                  " from an authenticated source", file=sys.stderr)
            PIANO.unlink()
    elif opts.check:
        raise RuntimeError(
            f"Missing {PIANO}; run python tools/prepare_enhanced_assets.py "
            "or supply --disk to prepare an offline build."
        )

    if not PIANO.is_file() and disk is None:
        reuse_worktree_piano()

    if not PIANO.is_file():
        if disk is not None:
            if not disk.is_file():
                raise RuntimeError(f"SynthLAB source disk not found: {disk}")
            invoke("extract_synthlab_piano.py", "--disk", disk, "--out", PIANO)
        elif opts.offline:
            raise RuntimeError(
                f"Offline piano ROM missing: {PIANO}\n"
                "No verified ROM in registered worktrees. Set A2FPGA_SYNTHLAB_DISK to your synthLAB.po image, or pass "
                "--disk /path/to/synthLAB.po; run once to populate local cache."
            )
        else:
            invoke("extract_synthlab_piano.py", "--download", "--out", PIANO)
        invoke("extract_synthlab_piano.py", "--check", "--out", PIANO)

    if not PIANO.is_file():
        raise RuntimeError("Piano ROM missing after preparation; aborting FPGA build")
    verify_seven_rom_inventory()
    print("PASS ENHANCED: six SSI263 ROM tables and authentic "
          "7-zone SynthLAB piano ROM verified before synthesis")


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError) as exc:
        sys.exit("ERROR: " + str(exc))
