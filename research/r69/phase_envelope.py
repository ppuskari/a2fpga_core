"""Trace-driven timing envelope: isolate source palette split from row generation split.
This is a model, not a proof of all SDRAM arbitration schedules.
"""
import csv, sys
import numpy as np
LINE=912*54_000_000/14_318_180
FRAME=262*LINE
OUT=858*525*2
rows=list(csv.DictReader(open(sys.argv[1])))
n=int(rows[-1]['frame'])+1
colors=np.zeros(n*262,dtype=np.uint8)
events=np.zeros(n*262,dtype=bool)
for r in rows:
    if r['address']=='c034':
        pos=int(r['frame'])*262+int(r['line'])
        colors[pos]=int(r['new'],16)&15
        events[pos]=1
colors=colors[np.maximum.accumulate(np.where(events,np.arange(n*262),0))]
print('frames',n,'C034 events',events.sum())
for delay in (0,1376):
    for phase in (0,.25,.5,.875):
        for stride in (10,15,22):
            source=fetch=displaced=frames=0
            for start in range(5,n-3,512):
                t=np.arange(start,min(start+512,n-3))[:,None]*OUT+round(phase*FRAME)
                row=np.arange(192)[None,:]
                first=t+1716*np.where(row==0,36,46+2*row)+12
                last=first+139*stride
                g0=np.floor((first-row*LINE-(78+delay))/FRAME).astype(int)
                g1=np.floor((last-row*LINE-(2310+delay))/FRAME).astype(int)
                left=colors[g0*262+row-(delay==0)]
                right=colors[g1*262+row]
                different=left!=right
                source+=int((different&(g0==g1)).sum())
                fetch+=int((different&(g0!=g1)).sum())
                displaced+=int(different.sum())
                frames+=int(np.any(different,axis=1).sum())
            print(f'delay={delay:4} phase={phase:5} stride={stride:2} split_rows={displaced:6} same_generation={source:6} cross_generation={fetch:5} affected_frames={frames:5}')
