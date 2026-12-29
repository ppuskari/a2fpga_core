#!/usr/bin/env python3
"""Exercise the actual border-history RTL using measured GS2 write timing."""
import csv
import subprocess
import tempfile
from pathlib import Path

HERE=Path(__file__).resolve().parent
ROOT=HERE.parents[1]

def main():
    with (HERE/'fixture.csv').open() as f:
        rows=list(csv.DictReader(f))
    with tempfile.TemporaryDirectory() as d:
        d=Path(d)
        cases={}
        for phase in (0,129):
            for frame in (30,40,150,170):
                data=[r for r in rows if int(r['phase'])==phase and int(r['frame'])==frame]
                path=d/f'{phase}-{frame}.txt'
                path.write_text(''.join(' '.join(r[k] for k in ('line','border_h','text_h','border','text'))+'\n' for r in data))
                cases[phase,frame]=path
        for mode in range(4):
            out=d/f'm{mode}.vvp'
            subprocess.run(['iverilog','-g2012','-DR63','-s','stripes_tb',f'-Pstripes_tb.MODE={mode}','-o',str(out),
                            str(ROOT/'hdl/video/gs_border_history.sv'),str(HERE/'stripes_tb.sv')],check=True)
            chosen=list(cases) if mode==0 else [(0,30),(0,150)]
            for case in chosen:
                subprocess.run(['vvp',str(out),f'+trace={cases[case]}'],check=True)

if __name__=='__main__':
    main()
