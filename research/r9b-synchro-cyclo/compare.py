#!/usr/bin/env python3
"""Replay C034 writes from GSplus at 54 MHz; compare side-window sampling.

Reference A = documented GSplus geometry (left h21..24, right h0..3).
Reference B = effective integer timestamp mapping in video.c's renderer
(fixed-point reciprocal rounds the event one cycle earlier and +64 wrap);
left h22..25, right h2..5. Neither is a physical measurement.
"""
import csv, sys, collections, bisect, json
from pathlib import Path
T=65536; LINE=65; FRAME=262*LINE; CLOCKS=3432
def read_events(path):
    frames=collections.defaultdict(list); cnt=collections.Counter(); lags=collections.defaultdict(collections.Counter); last=None
    with open(path) as f:
        for r in csv.DictReader(f):
            a=r['address'];t=int(r['tick']);v=int(r['value'],16); pc=r['pc']; op=r['op']
            if a.endswith('c034') and op=='W':
                frames[int(r['vbl_tick'])].append((t,v&15));cnt[pc]+=1;last=t
            elif op=='P' and a in ('e19e00','e19e01') and last is not None and 0<=t-last<30*T:lags[a][(t-last)/T]+=1
    return frames,cnt,lags
def events_for_frame(frames, f):
    timeline=[]
    # End of previous frame and start of target frame, with leading state.
    for vf, events in frames.items():
        if f-2*FRAME*T<=vf<=f+FRAME*T:
            timeline.extend(((t-f)/T,v) for t,v in events)
    return sorted(timeline)
def samples(rows, timeline, mode, leftshift=0, rightshift=0):
    ts=[t for t,c in timeline]; cs=[c for t,c in timeline]
    def at(t):
        p=bisect.bisect_right(ts,t)-1
        return cs[p] if p>=0 else 0
    out={}
    for row in rows:
        for k in range(40):
            if mode=='nominal': left=21+k//10; right=0+k//10
            elif mode=='effective': left=22+k//10; right=2+k//10
            else: raise ValueError(mode)
            out[row,k]=at(row*65+left+leftshift)
            out[row,680+k]=at((row+1)*65+right+rightshift)
    return out
def main():
    frames,pcs,lags=read_events(sys.argv[1])
    fs=sorted(frames)
    print('Border PCs:',pcs,'paired palette latency:',lags)
    runs=collections.Counter(round((b-a)/T,5) for ev in frames.values() for (a,_),(b,_) in zip(ev,ev[1:]))
    print('Most common intervals:',runs.most_common(8))
    # Capture full R9A7 window, using consecutive frames around the first full animated frames.
    chosen=[fs[i] for i in (20,40,60,80,100,120) if i<len(fs)-1]
    for i,f in enumerate(chosen):
        timeline=events_for_frame(frames,f)
        pre=[(t,c) for t,c in timeline if t<-20*65]
        events=[(-20*CLOCKS,pre[-1][1] if pre else 0)]+[(round(t*CLOCKS/65),c) for t,c in timeline if -20*65<=t<242*65+1]
        with open(f'stim{i}.txt','w') as w:
            for t,c in events:w.write(f'{t} {c}\n')
        with open(f'ref{i}.csv','w') as w:
            w.write('row,x,nominal,effective\n')
            a=samples(range(200),timeline,'nominal');b=samples(range(200),timeline,'effective')
            for (r,x),c in a.items():w.write(f'{r},{x},{c},{b[r,x]}\n')
        print('frame',i,'vbl_tick',f,'events',len(events))
if __name__=='__main__': main()
