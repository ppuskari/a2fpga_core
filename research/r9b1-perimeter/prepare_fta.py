#!/usr/bin/env python3
"""Select eight Split Demo fixtures from the previously captured CSV."""
import collections,csv,sys
frames=collections.defaultdict(list)
with open(sys.argv[1],newline='') as f:
    for r in csv.DictReader(f):
        a=int(r['address'],16);v=int(r['value'],16);vf=int(r['vbl_tick'])
        t=(int(r['tick'])-vf)/65536
        frames[vf].append((t,a,v))
valid=[]
for i,events in enumerate(frames.values()):
    key=tuple((int(t//65),int(t%65),v%16) for t,a,v in events if 160*65<=t<186*65 and a==52)
    if sum(v==1 for l,t,v in key)==5:valid.append((i,key,events))
if len(valid)<8:raise SystemExit("Need at least eight FTA fixtures")
for n in range(8):
    i,key,events=valid[n*(len(valid)-1)//7]
    with open(f'fta{n}.txt','w') as out:
        for t,a,v in events:print(round(t*52.8),a,v,file=out)
    print(n,i,tuple(l for l,t,v in key if v==1))
