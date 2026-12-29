#!/usr/bin/env python3
"""R64 renderer, trace-derived edge/rail, and continuous bank/reader RTL tests."""
import argparse,csv,importlib.util,shutil,subprocess,tempfile
from pathlib import Path
HERE=Path(__file__).resolve().parent;ROOT=HERE.parents[1];VIDEO=ROOT/'hdl/video'

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--continuous',action='store_true',help='Also run multi-frame framebuffer integration (several minutes in Icarus)')
    a=p.parse_args()
    spec=importlib.util.spec_from_file_location('r61',ROOT/'tools/r61/replay.py');m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
    with tempfile.TemporaryDirectory() as d:
        d=Path(d)
        def run(top,sources,extra=(),parameters=()):
            out=d/(top+'.vvp')
            subprocess.run(['iverilog','-g2012','-I',str(ROOT/'hdl'),'-s',top,*parameters,'-o',str(out),*map(str,sources)],check=True,cwd=d)
            for args in extra or [()]:subprocess.run(['vvp',str(out),*args],check=True,cwd=d)
        for name in ('apple_video_gen','framebuffer_writer','sdram_framebuffer'):
            (d/(name+'.sv')).write_text(m.flat(name))
        shutil.copy(VIDEO/'gs_text.hex',d)
        run('renderer_tb',[d/'apple_video_gen.sv',d/'framebuffer_writer.sv',VIDEO/'gs_text_rom.sv',HERE/'renderer_tb.sv'])
        with (HERE.parent/'r63/fixture.csv').open() as f:rows=list(csv.DictReader(f))
        traces=[]
        for phase in (0,129):
            for frame in (30,40,150,170):
                trace=d/f'{phase}-{frame}.txt';trace.write_text(''.join(' '.join(r[k] for k in ('line','border_h','text_h','border','text'))+'\n' for r in rows if int(r['phase'])==phase and int(r['frame'])==frame));traces.append([f'+trace={trace}'])
        run('paired_tb',[VIDEO/'gs_border_history.sv',HERE/'paired_tb.sv'],traces,['-DR63'])
        run('mixed_rails_tb',[VIDEO/'gs_border_history.sv',HERE/'mixed_rails_tb.sv'],[[f'+trace={HERE/"mixed-fixture.txt"}']])
        if a.continuous:
            run('sync_tb',[VIDEO/'gs_border_history.sv',d/'sdram_framebuffer.sv',HERE/'sync_tb.sv'])
if __name__=='__main__':main()
