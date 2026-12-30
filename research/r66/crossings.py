"""Exercise the synthesized observer source, not a rewritten state machine.
Drive only FIFO and raster events at the edges of interest. Full-cycle
operation and the FIFO-to-SDRAM connection are covered by rtl.py.
"""
from pathlib import Path
import subprocess
import sys
import tempfile
import numpy as np
from phase import load, LINE, FRAME, OUT

here = Path(__file__).resolve().parent
video = here.parents[1]/'hdl/video'


def stimulus(path, out):
    colors,direction,_ = load(path)
    frame_count=len(colors)//262
    for i in range(5,frame_count-3):
        # Select actual active transitions from the most recent source,
        # alternating between the opening, interior and closing edge.
        start = i*OUT
        gen = round((start+78936)/FRAME)
        base=gen*262
        candidates=np.flatnonzero(colors[base:base+192]!=colors[base-1:base+191])
        rows = [int(candidates[i%len(candidates)])] if len(candidates) else [i%192]
        if i%32==0:
            rows+=[0,191]
        for y in rows:
            old=base-262+y
            new=base+y
            left,right=int(colors[new-1]),int(colors[new])
            a=round(gen*FRAME+y*LINE)+77+i%29
            b=a+2232
            first=start+1716*(36 if y==0 else 46+2*y)+12
            last=first+139*(10+i%12)
            # Preserve actual phase. Additionally sweep exact ties and
            # +/-1 at both requests, plus the history RAM collision.
            trials=[(first,last)]
            if i%11==0:
                for delta in (-1,0,1):
                    trials += [(a+delta,a+1600),(b-1600,b+delta),(b+128+delta,b+1821)]
            for f,l in trials:
                snap=f-128
                # Each nibble in op is one ordered strobe. Ties read old.
                order=sorted([(a,4),(b,5),(snap,1),(f,2),(l,3)])
                ops=''.join(str(op) for t,op in order)
                expected=(left if a<f else int(colors[old-1]))*16+(right if b<l else int(colors[old]))
                print(y,colors[old-1]*16+colors[old],left*16+right,ops,expected,
                      int(direction[new]),file=out)


def main():
    with tempfile.TemporaryDirectory() as tmp:
        d=Path(tmp)
        src=(video/'sdram_framebuffer.sv').read_text()
        (d/'observer.svh').write_text(src[src.index('    // R66.'):src.index('    // Drive read port')].replace('fb_write_port.ready','write_ack'))
        with (d/'cases').open('w') as f:
            stimulus(sys.argv[1],f)
        subprocess.run(['iverilog','-g2012','-s','crossings_tb','-o','test',
                        video/'gs_border_history.sv',here/'crossings_tb.sv'],check=True,cwd=d)
        subprocess.run(['vvp','test'],check=True,cwd=d)


if __name__=='__main__':
    main()
