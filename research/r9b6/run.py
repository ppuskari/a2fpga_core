"""Replay measured Cyclo and FTA events through the board's actual RTL."""
import json, subprocess, tempfile, sys
from pathlib import Path
root = Path.cwd()
here = Path(__file__).resolve().parent
video = root/'hdl/video'
mode = int(sys.argv[1])
if mode not in (0, 1, 2):
    raise SystemExit("Use 0 for Cyclo, 1 for Split or 2 for the forced playback control")
forced = mode == 2
def fixture(rev, path):
    return json.loads(subprocess.check_output(['git','show',rev+':'+path]))
if mode == 1:
    frames = fixture('f9398c010e31b332026d96fe62d13e692f39ed9c','research/r9b4/fta.json')
else:
    frames = fixture('ae311f93d36595b31c80d225772b3c02d344fdb1','research/cyclo-audit/cyclo.json')
assert len(frames) == (8 if mode == 1 else 6)
# Never insert an IRQ acknowledgment or a synthetic bus strobe.
# The detector only sees the registered border color and native line.
vgc = (video/'vgc_gen.sv').read_text().replace('a2mem_if.slave a2mem_if,','input live_shr,').replace('video_control_if.display video_control_if,','').replace('video_control_if.shrg_mode(a2mem_if.SHRG_MODE)','live_shr').replace('a2mem_if.SHRG_MODE','live_shr')
vgc = vgc.replace('pixel_stream_if.generator pixel_stream,','input ps_pixel_clk_en,ps_hsync,ps_vsync,input [8:0] ps_scanline,output ps_active,output [7:0] ps_r,ps_g,ps_b,').replace('pixel_stream.','ps_')
fb = (video/'sdram_framebuffer.sv').read_text()
for port in ('fb_read_port','fb_write_port'):
    fb=fb.replace('mem_port_if.client  '+port+',',f"""input {port}_available, {port}_ready, input [31:0] {port}_q,
        output [20:0] {port}_addr, output [31:0] {port}_data, output [3:0] {port}_byte_en,
        output {port}_wr, {port}_rd, {port}_burst,""").replace(port+'.',port+'_')
with tempfile.TemporaryDirectory() as tmp:
    wd=Path(tmp)
    (wd/'vgc.sv').write_text(vgc)
    (wd/'fb.sv').write_text(fb)
    subprocess.run(['iverilog','-g2012','-s','tb','-Ptb.SIDES='+str(2 if forced else 1),'-o','sim',video/'gs_border_history.sv','vgc.sv','fb.sv',here/'tb.sv'],cwd=wd,check=True)
    for i,f in enumerate(frames):
        if len(sys.argv)>2 and i%3!=int(sys.argv[2]):continue
        events,scb=(f,[0]*200) if mode == 1 else f
        scb[110:114]=[32]*4
        cases=['normal']
        if forced:
            if i: continue
            cases=['badrail']
        elif not mode:
            cases += {0:['stretch'], 1:['badrail'], 2:['early']}.get(i,[])
        for case in cases:
            trial=[]
            slot=-1
            for t,a,v in events:
                if t>=179*3432 and a==52:
                    slot+=1
                    if case=='badrail' and slot==15:
                        v=5
                if case=='stretch':
                    t+=round(max(slot,0)*105.6)
                if case=='early' and t>=179*3432:
                    t-=10*3432
                trial.append((t,a,v))
            (wd/'stim').write_text(' '.join(map(str,scb))+'\n'+''.join('%d %d %d\n'%e for e in sorted(trial)))
            print('mode',mode,'frame',i,case,flush=True)
            yes=int(mode==0 and case in ('normal','stretch'))
            subprocess.run(['vvp','sim',f'+expect_lock={yes}',f'+mode={mode}'],cwd=wd,check=True)
