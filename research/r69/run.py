import argparse,csv,runpy,shutil,subprocess
from pathlib import Path
p=argparse.ArgumentParser()
p.add_argument('csv',type=Path);p.add_argument('start',type=int);p.add_argument('offset',type=int);p.add_argument('late',type=int);p.add_argument('out',type=Path)
p.add_argument('--auto',action='store_true')
a=p.parse_args(); root=Path(__file__).resolve().parents[2]; d=a.out.resolve(); d.mkdir(parents=True,exist_ok=True)
flat=runpy.run_path(str(root/'tools/r61/replay.py'))['flat']
sources=[]
for name in ('apple_video_gen','framebuffer_writer','sdram_framebuffer'):
 f=d/(name+'.sv');f.write_text(flat(name));sources.append(f)
video=root/'hdl/video';shutil.copy(video/'gs_text.hex',d)
top='beam_auto_tb' if a.auto else 'beam_tb'
sources += [video/'gs_text_rom.sv',video/'gs_border_history.sv',root/'research/r69'/(top+'.sv')]
with a.csv.open() as f,(d/'events').open('w') as out:
 for r in csv.DictReader(f):
  k=int(r['frame'])-a.start
  if k>4:break
  if k>=0:print(k*262+int(r['line']),(int(r['h'])+1)*53,int(r['address']=='c034'),int(r['new'],16),file=out)
with a.csv.open() as f: pc=next(r['pc'] for r in csv.DictReader(f) if int(r['frame'])==a.start and r['pc'] in ('2060','206d'))
subprocess.run(['iverilog','-g2012','-I',str(root/'hdl'),'-s',top,'-o','beam',*sources],cwd=d,check=True)
subprocess.run(['vvp','beam',f'+offset={a.offset}',f'+fg={int(pc=="2060")}',f'+late={a.late}'],cwd=d,check=True)
