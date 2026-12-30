"""Compile the production renderer, writer, history and framebuffer with Icarus."""
import argparse, csv, runpy, shutil, subprocess, tempfile
from pathlib import Path

here = Path(__file__).resolve().parent
root = here.parents[1]
base = '77170406f36e4ec2a2042eaef5c7a58f357cf743'


def main():
    p = argparse.ArgumentParser()
    p.add_argument('csv', type=Path)
    p.add_argument('start', type=int)
    p.add_argument('offset', type=int, help='HDMI y0 relative to native row zero in logic clocks')
    p.add_argument('--ref', type=Path, help='R62B checkout (otherwise use git show)')
    args = p.parse_args()
    flat = runpy.run_path(str(root/'tools/r61/replay.py'))['flat']
    with tempfile.TemporaryDirectory() as tmp:
        d = Path(tmp)
        sources = []
        for name in ('apple_video_gen', 'framebuffer_writer', 'sdram_framebuffer'):
            f = d/(name+'.sv')
            f.write_text(flat(name))
            sources.append(f)
        for name in ('sdram_framebuffer', 'gs_border_history'):
            path = Path('hdl/video')/(name+'.sv')
            raw = (args.ref/path).read_text() if args.ref else subprocess.check_output(
                ['git','show',base+':'+str(path)],cwd=root,text=True)
            (d/path).parent.mkdir(parents=True,exist_ok=True)
            (d/path).write_text(raw)
            flat.__globals__['VIDEO'] = d/'hdl/video'
            ref = flat(name) if name=='sdram_framebuffer' else raw
            out = d/('ref_'+name+'.sv')
            out.write_text(ref.replace('module '+name,'module ref_'+name).replace('module gs_cyclo_detect','module ref_cyclo'))
            sources.append(out)
        video = root/'hdl/video'
        shutil.copy(video/'gs_text.hex',d)
        sources += [video/'gs_text_rom.sv',video/'gs_border_history.sv',here/'compare_tb.sv']
        with args.csv.open() as f, (d/'events').open('w') as out:
            for r in csv.DictReader(f):
                k = int(r['frame'])-args.start
                if k>4: break
                if k>=0:
                    print(k*262+int(r['line']), (int(r['h'])+1)*53,
                          int(r['address']=='c034'), int(r['new'],16),file=out)
        subprocess.run(['iverilog','-g2012','-I',str(root/'hdl'),'-s','compare_tb','-o','cmp',*sources],cwd=d,check=True)
        with args.csv.open() as events:
            pc = next(r["pc"] for r in csv.DictReader(events) if int(r["frame"])==args.start and r["pc"] in ("2060","206d"))
        direction = int(pc=="2060")
        subprocess.run(['vvp','cmp',f'+offset={args.offset}',f'+fg={direction}'],cwd=d,check=True)


if __name__=='__main__':
    main()
