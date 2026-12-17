#!/usr/bin/env python3
"""Merge the already-built recovery volume with the Universal input locally."""
from pathlib import Path
from tempfile import TemporaryDirectory
import sys
from package import root, extract
from merge_universal import main

def merge():
    if len(sys.argv)!=4:
        raise SystemExit("usage: merge_from_recovery.py UNIVERSAL.po RECOVERY.po OUTPUT.po")
    universal,recovery,out=map(Path,sys.argv[1:])
    assert out.resolve() not in {universal.resolve(),recovery.resolve()}
    if out.exists():
        raise FileExistsError(f"Refusing to overwrite {out}")
    rec=recovery.read_bytes()
    _,_,entries,_,_=root(rec)
    with TemporaryDirectory(prefix="a2merge-") as folder:
        mod=Path(folder)/"A2MOD.SYSTEM"
        radio=Path(folder)/"A2RADIO.SYSTEM"
        mod.write_bytes(extract(rec,entries["A2MOD.SYSTEM"]))
        radio.write_bytes(extract(rec,entries["A2RADIO.SYSTEM"]))
        saved=sys.argv
        try:
            sys.argv=[saved[0],str(universal),str(recovery),str(mod),str(radio),str(out)]
            main()
        finally:
            sys.argv=saved
if __name__=="__main__":
    merge()
