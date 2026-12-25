from pathlib import Path
import re,subprocess,json,tempfile,os,sys
root=Path.cwd()
here=Path(__file__).resolve().parent
base='a185f4cff99604e05a3b89bab424222af6b11759'
old=subprocess.check_output(['git','show',base+':hdl/video/gs_border_history.sv'],text=True)
new=root/'hdl/video/gs_border_history.sv'
assert old.split('// Sequential replay')[0]==new.read_text().split('// Sequential replay')[0]
vgc=(root/'hdl/video/vgc_gen.sv').read_text().replace('a2mem_if.slave a2mem_if,','input live_shr,').replace('video_control_if.display video_control_if,','').replace('video_control_if.shrg_mode(a2mem_if.SHRG_MODE)','live_shr').replace('a2mem_if.SHRG_MODE','live_shr')
vgc=vgc.replace('pixel_stream_if.generator pixel_stream,','input ps_pixel_clk_en,ps_hsync,ps_vsync,input [8:0] ps_scanline,output ps_active,output [7:0] ps_r,ps_g,ps_b,').replace('pixel_stream.','ps_')
mode=int(sys.argv[1])
with tempfile.TemporaryDirectory() as work:
 os.chdir(work)
 Path('base.sv').write_text(old.replace('module gs_border_history','module baseline'))
 Path('vgc.sv').write_text(vgc)
 subprocess.run(['iverilog','-g2012','-s','tb','-o','sim','base.sv',new,'vgc.sv',here/'tb.sv'],check=True)
 frames=json.loads((here/('fta.json' if mode else 'cyclo.json')).read_text())
 for i,f in enumerate(frames):
    events,scb=(f,[0]*200) if mode else f
    scb[110:114]=[32]*4
    Path('stim').write_text(' '.join(map(str,scb))+'\n'+''.join('%d %d %d\n'%tuple(e) for e in events))
    for phase in ([0,-26,26] if not mode and i==0 else [0]):
        print('frame',i,flush=True)
        subprocess.run(['vvp','sim',f'+mode={mode}',f'+phase={phase}'],check=True)
