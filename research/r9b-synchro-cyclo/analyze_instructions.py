#!/usr/bin/env python3
"""Derive actual executed loop cycles and IRQ cadence from instrumented GSplus."""
import csv, collections, sys
from pathlib import Path
root=Path(sys.argv[1])
T=65536
reg=collections.Counter()
scb=[]
frames=collections.defaultdict(list)
clears=collections.defaultdict(list)
vbl=[]
last=None
lags=collections.defaultdict(collections.Counter)
with open(root/'raster.csv') as f:
    for row in csv.DictReader(f):
        a=row['address'][-4:]; op=row['op']; pc=row['pc']; t=int(row['tick']); k=int(row['vbl_tick'])
        if a in ('c019','c023','c029','c02b','c02e','c02f','c032','c041','c046','c047'): reg[op,a,pc,row['value']]+=1
        if a=='9db1' and op=='P':scb.append((pc,row['value'],(t-k)/T))
        if a=='c019' and op=='R': vbl.append((t,k,row['value']))
        if a=='c034' and op=='W':
            frames[k].append(t); last=t
        if a=='c032' and op=='W':clears[k].append(t)
        if op=='P' and a in ('9e00','9e01') and last is not None and 0<=t-last<30*T:
            lags[a][(t-last)/T]+=1
print('register accesses (count, op, register, PC, value):')
for k,n in reg.most_common():print(n,*k)
print('SCB177 writes',scb)
print('C019 polls',len(vbl),'frames',len({k for t,k,v in vbl}))
print('border writes',sum(map(len,frames.values())),'frames',len(frames))
print('palette write delays',lags)
irq_count=collections.Counter(); latency=collections.Counter(); clear_delay=collections.Counter()
with open(root/'irq.csv') as f:
    for r in csv.DictReader(f):
        t=int(r['tick']); k=int(r['vbl_tick']); irq_count[r['event'],r['irq_pending'],int((t-k)/T)//65]+=1
        for key, dest in ((frames,latency),(clears,clear_delay)):
            after=[v for v in key.get(k,[]) if v>t]
            if after:dest[round((after[0]-t)/T,3)]+=1
print('IRQ count by line',irq_count)
print('IRQ to first C034',latency,'IRQ to C032',clear_delay)
# Choose the first *complete* loop in any sampled native frame.
rows=[]; begin=None
with open(root/'instructions.csv') as f:
    for r in csv.DictReader(f):
        if r['pc']=='000a1e':
            if begin is not None:
                if (int(r['tick'])-int(begin['tick']))/T==58:
                    rows.append(r);break
                rows=[] 
            begin=r
        if begin is not None:rows.append(r)
if len(rows)<2:raise SystemExit('No complete 58-cycle loop in sampled instruction records')
print('Measured instruction loop (native bus cycle units; counts include the software delay loop):')
table=collections.defaultdict(lambda:[0,0.0])
for a,b in zip(rows,rows[1:]):
    key=(a['pc'],a['opcode']);table[key][0]+=1;table[key][1]+=(int(b['tick'])-int(a['tick']))/T
for (pc,opcode),(count,cycles) in table.items():print(pc,opcode,count,round(cycles,5))
print('total',round(sum(x[1] for x in table.values()),5))
