#!/usr/bin/env python3
"""Run the actual GS2 CPU core against user-supplied disk, then phase model."""
import argparse
import subprocess
import tempfile
from pathlib import Path
import sys
HERE=Path(__file__).resolve().parent
sys.path.insert(0,str(HERE.parent/'r63'))
from trace import extract_2mg
from phase import run

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('gs2',type=Path);p.add_argument('disk',type=Path);p.add_argument('out',type=Path)
    p.add_argument('--phase',type=int,default=129);p.add_argument('--frames',type=int,default=7200)
    a=p.parse_args();src=(a.gs2/'src').resolve();r63=HERE.parent/'r63'
    a.out.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.TemporaryDirectory() as d:
        d=Path(d);demo=d/'stripes.bin';demo.write_bytes(extract_2mg(a.disk));exe=d/'gs_trace'
        subprocess.run(['g++','-std=c++20','-O0','-I',str(r63/'shim'),'-I',str(src),str(r63/'gs_trace.cpp'),
            *[str(src/f) for f in ('cpu.cpp','mmus/mmu.cpp','debugger/trace.cpp','debugger/trace_opcodes.cpp','util/HexDecode.cpp','util/EventTimer.cpp')],'-o',str(exe)],check=True)
        with a.out.open('w') as f:subprocess.run([str(exe),str(demo),str(a.phase),str(a.frames)],stdout=f,check=True)
    run(a.out)
if __name__=='__main__':main()
