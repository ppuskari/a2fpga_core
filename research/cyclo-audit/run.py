from pathlib import Path
import re,subprocess,json,tempfile,os,sys
root=Path.cwd()
here=Path(__file__).resolve().parent
base='a185f4cff99604e05a3b89bab424222af6b11759'
old=subprocess.check_output(['git','show',base+':hdl/video/gs_border_history.sv'],text=True)
def historical(path):
    return subprocess.check_output(['git','show','f9398c010e31b332026d96fe62d13e692f39ed9c:'+path],text=True,cwd=root)
b4=historical('hdl/video/gs_border_history.sv')
assert old.split('// Sequential replay')[0]==b4.split('// Sequential replay')[0]
vgc=(root/'hdl/video/vgc_gen.sv').read_text().replace('a2mem_if.slave a2mem_if,','input live_shr,').replace('video_control_if.display video_control_if,','').replace('video_control_if.shrg_mode(a2mem_if.SHRG_MODE)','live_shr').replace('a2mem_if.SHRG_MODE','live_shr')
vgc=vgc.replace('pixel_stream_if.generator pixel_stream,','input ps_pixel_clk_en,ps_hsync,ps_vsync,input [8:0] ps_scanline,output ps_active,output [7:0] ps_r,ps_g,ps_b,').replace('pixel_stream.','ps_')
mode=int(sys.argv[1])
with tempfile.TemporaryDirectory() as work:
 os.chdir(work)
 new=Path('b4.sv')
 new.write_text(b4)
 Path('base.sv').write_text(old.replace('module gs_border_history','module baseline'))
 Path('vgc.sv').write_text(vgc)
 subprocess.run(['iverilog','-g2012','-s','tb','-o','sim','base.sv',new,'vgc.sv',here/'tb.sv'],check=True)
 frames=json.loads(historical('research/r9b4/fta.json') if mode else (here/'cyclo.json').read_text())
 for i,f in enumerate(frames):
    events,scb=(f,[0]*200) if mode else f
    scb[110:114]=[32]*4
    Path('stim').write_text(' '.join(map(str,scb))+'\n'+''.join('%d %d %d\n'%tuple(e) for e in events))
    for phase in ([0,-26,26] if not mode and i==0 else [0]):
        print('frame',i,flush=True)
        subprocess.run(['vvp','sim',f'+mode={mode}',f'+phase={phase}'],check=True)

    if not mode and i==0:
        # Counterfactual stimulus only. Leave first C034 and the
        # intra-slot palette spacing intact. Stretch from slot 0 on
        # row 179 to the end of this fixture, which ends on row 219.
        trial=[]
        slot=-1
        for t,a,v in events:
            if t>=179*3432 and a==52:
                slot+=1
            trial.append((t+round(max(slot,0)*105.6),a,v))
        assert slot>=20
        Path('stim').write_text(' '.join(map(str,scb))+'\n'+''.join('%d %d %d\n'%e for e in trial))
        subprocess.run(['vvp','sim','+mode=0','+phase=0','+stretch'],check=True)
