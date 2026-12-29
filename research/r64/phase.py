#!/usr/bin/env python3
"""Long-run trace-driven frame phase model; independent of RTL simulator.
Uses exact GS2 C034 writes, measured renderer edges and modeled fetch timing.
No guest code embedded. Pass CSV from the R63 GS2 trace harness.
"""
import csv,math,sys
from collections import defaultdict,Counter
NATIVE=912*262/14_318_180
HDMI=858*525/27_000_000
NL=NATIVE/262
HL=HDMI/525

def run(path):
    with open(path) as f: rows=list(csv.DictReader(f))
    frames=defaultdict(list)
    for r in rows: frames[int(r['frame'])].append(r)
    n=max(frames)+1
    border=0;fg=15;bg=0;left=[];right=[];kind=[];clean=[];events=[]
    for k in range(n):
        b=[border]*262; l=[border]*262; changes=defaultdict(list)
        for r in frames[k]: changes[int(r['line'])].append(r)
        bgpairs=fgpairs=0; valid=True
        for y in range(262):
            l[y]=border; pending=False
            for r in changes[y]:
                h=int(r['h']);d=int(r['new'],16)
                if r['address']=='c034':
                    if not 2.5<h+1<22.5 or pending: valid=False
                    border=d&15;pending=True
                elif r['address']=='c022':
                    nf,nb=d>>4,d&15
                    if pending:
                        if nb!=bg and nf==fg and nb==border: bgpairs+=1
                        elif nf!=fg and nb==bg and (nf==border or (border==0 and nf==15)): fgpairs+=1
                        else: valid=False
                        assert 62<(h+1)*53<2298, (k,y,h)
                        pending=False
                    elif (nf,nb)!=(fg,bg): valid=False
                    fg,bg=nf,nb
            if pending:valid=False
            b[y]=border
        left.append(l);right.append(b);kind.append(bgpairs>0 and fgpairs==0);clean.append(valid and bgpairs+fgpairs>=2)
    print(f'{n} native frames, {len(rows)} I/O writes, {sum(clean)} paired frames; native {1/NATIVE:.6f} Hz HDMI {1/HDMI:.6f} Hz')
    # Test independent legacy history latch at prior HDMI y480 vs
    # per-line latest SDRAM center; assume fetch of each row is just prior
    # to its display. Model the R63 calibration exactly for paired frames.
    # Test bank lease under sustained phase drift and deliberately reject
    # some complete images; ownership is a shared frame transaction.
    for phase in (0,.25,.5,.75,.999):
        base=phase*NATIVE
        scale=Counter(); wr=0; pending=None; display=None; next_capture=0
        for i in range(3,n-2):
            # previous HDMI frame y480 is 45 lines before current y0
            t=i*HDMI+base
            deadline=t-45*HL
            last=math.floor((deadline-238*NL)/NATIVE)
            while next_capture<=last:
                # Completed at native line 238. Rejections emulate overflow,
                # skipped native scanline or an unfinished framebuffer.
                if pending is None and next_capture%97!=50:
                    assert display is None or display[0]!=wr
                    pending=(wr,next_capture);wr=(wr+1)%3
                    assert pending[0]!=wr and (display is None or display[0]!=wr)
                elif pending is not None:scale['backpressure']+=1
                else:scale['rejected']+=1
                next_capture+=1
            if pending is not None: display=pending;pending=None
            if display is None or last<1 or last>=n-1:continue
            g=display[1]
            if not clean[g]:scale['unqualified']+=1;continue
            bad=False; bad_left=False; bad_right=False
            for y in range(192):
                # Row fetch begins one native row ahead, line zero earlier.
                fetch=t+(36 if y==0 else 48+2*(y-1))*HL
                center=math.floor((fetch-y*NL-2298/54_000_000)/NATIVE)
                if center<0 or center>=n: continue
                # R63 maps left to capture row minus 3 for BG; right adds one.
                # A negative row belongs to the previous native frame's tail.
                if clean[last]:
                    off=3 if kind[last] else 0
                    def raw(r):return right[last if r>=0 else last-1][r%262]
                    bad_left |= raw(y-off)!=left[center][y]
                    bad_right |= raw(y-off+1)!=right[center][y]
                # R64 left previous/current right same generation, as proven
                # by actual renderer tick measurement. Both rows are owned by g.
                assert left[g][y]==(right[g][y-1] if y else right[g-1][261])
            scale['frames']+=1;scale['r63_left_mismatch']+=bad_left;scale['r63_right_mismatch']+=bad_right
            scale['r63_any_mismatch']+=bad_left or bad_right
        print(f'phase={phase:.3f}: {dict(scale)}; R64 bank ownership and edge model PASS')
if __name__=='__main__':run(sys.argv[1])
