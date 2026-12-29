#!/usr/bin/env python3
"""Replay R61's measured LowerPlanes bus writes through R64's actual mixed renderers and bank writer."""
import argparse,csv,importlib.util,shutil,subprocess,tempfile
from pathlib import Path
HERE=Path(__file__).resolve().parent;ROOT=HERE.parents[1];VIDEO=ROOT/'hdl/video'
def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('snapshot',nargs='?',type=Path);a=p.parse_args()
    spec=importlib.util.spec_from_file_location('r61',ROOT/'tools/r61/replay.py');m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
    with tempfile.TemporaryDirectory() as d:
        d=Path(d)
        if a.snapshot:m.snapshot(d,a.snapshot.read_bytes())
        board=(ROOT/'boards/a2n20v2-Enhanced/hdl/top.sv').read_text()
        control=m.between(board,'    // VDP raster counter','    apple_video_gen #(')+m.between(board,'    wire narrow_shr','    // SDRAM framebuffer:')
        for k,v in {'a2bus_if.sw_gs':'gs','video_control_if.enable':'console','a2mem_if.TEXT_MODE':'txt','a2mem_if.SHRG_MODE':'shr'}.items():control=control.replace(k,v)
        (d/'control.svh').write_text(control)
        for mod in ('vgc_gen','apple_video_gen','framebuffer_writer','sdram_framebuffer'):(d/(mod+'.sv')).write_text(m.flat(mod))
        shutil.copy(VIDEO/'gs_text.hex',d)
        changes={}
        with (ROOT/'tools/r61/tlp.csv').open() as f:
            for r in csv.DictReader(f):
                if r['pass']!='2':continue
                signal={'E0C029':'shr','E0C034':'border','E0C022':'colors'}.get(r['address'])
                if not signal:continue
                value=int(r['new'],16);value=value>>7 if signal=='shr' else value
                changes.setdefault(int(r['line']),[]).append((int(r['h65'])*53,signal,value))
        lines=[]
        for n in [*range(238,262),*range(238)]:
            lines.append(f'line_start({n});');last=0
            for t,k,v in changes.get(n,[]):lines.append(f'repeat({t-last}) @(negedge clk); {k}={v};');last=t
            lines.append(f'expected[{n}]=border; repeat({3441-2-last}) @(negedge clk);')
        (d/'events.svh').write_text('\n'.join(lines))
        subprocess.run(['iverilog','-g2012','-I',str(ROOT/'hdl'),'-s','mixed_bank_tb','-o','mix',*map(str,sorted(d.glob('*.sv'))),str(VIDEO/'gs_text_rom.sv'),str(VIDEO/'gs_border_history.sv'),str(HERE/'mixed_bank_tb.sv')],check=True,cwd=d)
        subprocess.run(['vvp','mix']+(['+snapshot'] if a.snapshot else []),check=True,cwd=d)
if __name__=='__main__':main()
