"""Native row comparisons. No pixel or bus timings inferred from photographs."""
import numpy as np
import csv, json
from collections import Counter
globals().update(np.load('data.npz'))
T=65536
def at(ts,vs,q):
    i=np.searchsorted(ts,q,side='right')-1
    assert (i>=0).all()
    return vs[i]
def border(q):return lut[at(tb,vb,q)&15]
def palette(q):return at(tl,vl,q)+256*(at(th,vh,q)&15)
def lead(q):return (border(q+51*T)&255)|(border(q+47*T)&3840)
def tick(j):return np.rint(j*T/52.8).astype('int64')
# Logs of the actual store operands. Keep each IRQ as one unit across VBL.
starts=np.r_[0,np.flatnonzero(np.diff(tb)!=58*T)+1]
assert (np.diff(starts)==133).all()
print('full / partial',len(starts)-1,len(tb)-starts[-1])
for name,ts,delay in [('lo',tl,7),('hi',th,11)]:
    i=np.searchsorted(ts,tb)
    print(name,np.sum(ts[i[i<len(ts)]]-tb[i<len(ts)]==delay*T))
blocks=[]
for rec in open('run/log'):
    if not rec.startswith('STEP,'): continue
    _,time,pc,a,x,y,args=rec.strip().split(',')
    if pc=='0a3c':
        blocks.append([int(time),np.zeros(133,int),{},[]])
    if pc in ('0a62','0a76','0a8a','0a8d'):
        pos={'0a62':84,'0a76':84,'0a8a':19,'0a8d':67}[pc]+int(y if pc=='0a8d' else x,16)
        blocks[-1][1][pos]=int(a,16)&15
        if pc in ('0a62','0a76') and int(y,16)==0:blocks[-1][2][pc]=pos-84
        blocks[-1][3].append(pos)
assert len(blocks)==len(starts)-1
mismatch=Counter()
for k,(time,b,off,ix) in enumerate(blocks):
    assert tb[starts[k]+132]<time<tb[starts[k+1]] and len(ix)==70
    i=starts[k+1]
    for j in range(19,min(len(tb)-i,133)):
        if b[j]!=(vb[i+j]&15):mismatch[j]+=1
print('all regenerated slots 19..132 mismatches',mismatch)
assert not mismatch
print('verified outputs',sum(min(133,len(tb)-i)-19 for i in starts[1:]))
off=np.array([[b[2]['0a62'],b[2]['0a76']] for b in blocks])
first=np.array([next(iter(b[2]))=='0a62' for b in blocks])
print('first pass A62',first.sum(),'A76',(~first).sum(),'switches',np.count_nonzero(np.diff(first)))
print('initial switches',np.flatnonzero(np.diff(first))[:15]+1)
print('top table 84..132 rows relative next VBL')
for j in [84,93,94,131,132]:
    print(j,divmod(int(tb[starts[1]+j]-t[0,0])//T,65))
for j in range(2):
    print('ramp',j,'offset range',off[:,j].min(),off[:,j].max(),'first 32',*off[:32,j])
print('overlap IRQs',np.sum(abs(off[:,0]-off[:,1])<19))
print('first and last edge nonzero samples',np.count_nonzero(px[:,:56],axis=(0,1)),np.count_nonzero(px[:,184:193],axis=(0,1)))
assert (sc[:,179:]==sc[0,179:]).all() and (bg[:,184:193]==9).all()
assert (sc[:,:56]==0).all()
print('sampled edges, SCB8 background, first 56 SCBs verified')
n=len(t)
assert (t[1:,0]-t[:-1,0]==262*65*T).all()
# Upper row zero is produced by the burst launched before this VBL.
burst=np.searchsorted(tb[starts],t[:,0])-1
assert (burst>0).all()
pos=off[burst-1]
print('upper burst indices',min(burst),max(burst))
with open('motion.csv','w') as f:
    print('frame,burst,ramp1_start,ramp2_start,first_write_line,first_write_cycle,first_ramp_pc',file=f)
    for k,i in enumerate(burst):
        l,h=divmod(int(tb[starts[i]]-t[k,0])//T+262*65,65)
        print(k,i,*pos[k],l,h,next(iter(blocks[i-1][2])),sep=',',file=f)
# Project R9B2 capture bins, ideal sequential replay, both sides independently.
def score(rows):
    r=np.array(list(rows))
    s=t[:,r]
    ref=np.where(sc[:,r]==8,9,palette(s+tick(6)))
    print('rows',r[0],r[-1],'observations',ref.size)
    for side,js in [('L',[1194+int(np.ceil((x+1)*53/16)) for x in range(1,40)]),
                    ('R',[3432+min(132,int(np.ceil((x+1)*53/16))) for x in range(40)])]:
        b2=np.stack([border(s+tick(j)) for j in js],axis=-1)
        b4=np.where((r<192)[None,:,None],border(s+tick(2682))[:,:,None],b2)
        for label,trial in [('B2',b2),('B4',b4)]:
            d=trial!=ref[:,:,None]
            print(side,label,'pixels',d.sum(),'/',d.size,'rows with any error',d.any(axis=-1).sum())
    for j in (6,20,40,60,100):
        q=s+tick(j)
        truth=np.where(sc[:,r]==8,9,palette(q))
        fixed=border(s+tick(2682))
        predictive=np.where(sc[:,r]==8,9,lead(q))
        print('tick',j,'mismatched rows middle, +47 only, split, split 1 frame stale, non-LUT colors',
              (fixed!=truth).sum(),(border(q+47*T)!=truth).sum(),(predictive!=truth).sum(),
              (predictive[:-1]!=truth[1:]).sum(),(~np.isin(truth,lut)).sum())
for rows in [range(56),range(179,184),range(184,193),range(193,195),range(195,200)]: score(rows)
a=palette(t[:,:56]+tick(6))
for i in range(2):
    for sign in [-1,0,1]:
        mask=np.sign(np.diff(pos[:,i]))==sign
        print('motion ramp',i,sign,'frames',sum(mask),'stale mismatches',np.sum(a[1:][mask]!=a[:-1][mask]))
print('row,scb,ref_tick6,L_h23,mid_h50.8,R_h66,split_adjusted')
for row in range(179,195):
    q=t[:,row]
    def h(v):return '/'.join('%03X'%x for x in np.unique(v))
    print(row,sc[0,row],h(np.where(sc[:,row]==8,9,palette(q+tick(6)))),h(border(q+23*T)),h(border(q+tick(2682))),h(border(q+66*T)),h(np.where(sc[:,row]==8,9,lead(q+tick(6)))),sep=',')
# Timing sensitivity. For transitions into and out of light blue, find
# first affected sample on each side. Native row phase at h23 and h66.
print('model only. first C034 at line 179 h54. left,right rows at slot 1,13,15,16')
for interval in (57,58,59,60,61,62,63,64,65):
    print(interval,*[(179+(54+j*interval-23+64)//65,179+(54+j*interval-66+64)//65) for j in [1,13,15,16]])
print('trace signatures')
ack=np.array([int(r.split(',')[0]) for r in open('run/raster.csv') if ',W,00c032,' in r])
assert len(ack)==len(starts)
print('ack -> first C034',Counter((tb[starts]-ack)//T))
assert np.all(tb[starts]-ack==46*T)
for j in (0,1,4,13,14,15,16,19,67,84,93,132):
    dt=(tb[starts[burst]+j]-t[:,0])//T
    print('slot',j,'line/h',[(divmod(int(x),65),n) for x,n in Counter(dt%(262*65)).items()])
print('C034 adjacent writes / changes',len(tb)-1,np.count_nonzero(np.diff(vb)))
# Evaluate a simple cadence check on the archived FTA control (no palette trace).
from pathlib import Path
if Path('fta.json').exists():
    for k,fixture in enumerate(json.load(open('fta.json'))):
        z=np.diff([e[0] for e in fixture if e[1]==52])
        print('FTA',k,'adjacent',len(z),'58 +/- 1 slow cycles',np.sum(abs(z/52.8-58)<=1))
# Perturb only the loop interval, holding the first write and byte leads.
# Apply R9B4's actual row boundary. Counts are native rows, not HDMI pixels.
def sensitivity(h0,period):
    tt=179*65+h0+period*np.arange(19)
    colors=lut[vb[starts[1]:starts[1]+20]&15]
    def b(x):return at(tt,colors[:-1],x)
    def result(r):
        x=r*65
        center=9 if 184<=r<=192 else ((at(tt+7,colors[1:],x+6/52.8)&255)|
                                      (at(tt+11,colors[1:],x+6/52.8)&3840))
        left=[b(x+(2682 if r<192 else 1194+int(np.ceil((j+1)*53/16)))/52.8) for j in range(1,40)]
        right=[b(x+(2682 if r<192 else 3432+min(132,int(np.ceil((j+1)*53/16))))/52.8) for j in range(40)]
        return center,left,right
    for r in (180,181,182,183,191,192,193,194):
        c,l,u=result(r)
        print(h0,period,r,'%03x'%c,*[','.join('%03x(%d)'%(k,n) for k,n in Counter(z).items()) for z in [l,u]])
print('first_h period row SHR left right')
for h0 in (53,54):
    for period in (58,60):sensitivity(h0,period)
