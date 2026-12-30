"""Reproduce both source and asynchronous framebuffer seams in seconds."""
import runpy,shutil,subprocess,tempfile
from pathlib import Path
here=Path(__file__).resolve().parent
root=here.parents[1]
flat=runpy.run_path(str(root/'tools/r61/replay.py'))['flat']
with tempfile.TemporaryDirectory() as tmp:
    d=Path(tmp)
    sources=[]
    for name in ('apple_video_gen','framebuffer_writer','sdram_framebuffer'):
        f=d/(name+'.sv')
        f.write_text(flat(name))
        sources.append(f)
    video=root/'hdl/video'
    shutil.copy(video/'gs_text.hex',d)
    for top in ('native_tb','cross_tb'):
        subprocess.run(['iverilog','-g2012','-I',str(root/'hdl'),'-s',top,'-o',top,*sources,
                        video/'gs_text_rom.sv',video/'gs_border_history.sv',here/(top+'.sv')],cwd=d,check=True)
    for delay in (0,1376):
        for up in (0,1):
            for h in (range(18,24) if up else range(19,25)):
                subprocess.run(['vvp','native_tb',f'+delay={delay}',f'+h={h}',f'+up={up}'],cwd=d,check=True)
    for phase in (45,44):
        subprocess.run(['vvp','cross_tb',f'+phase={phase}'],cwd=d,check=True)
