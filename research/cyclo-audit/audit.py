import numpy as np, csv
from collections import Counter,defaultdict
a=np.memmap('run/instructions.bin',dtype='<u4',mode='r').reshape(-1,4)
print('instructions',len(a))
with open('calls.csv','w') as f:
 print('opcode,source,destination,executions',file=f)
 for op in (0x20,0x22,0xfc,0x40,0x60,0x6b,0x4c,0x5c,0x6c,0x7c,0xdc):
  i=np.where(a[:-1,3]==op)[0];c=Counter(zip(a[i,2],a[i+1,2]))
  for (x,y),n in c.most_common():print(f'{op:02x},{x:06x},{y:06x},{n}',file=f)
T=65536;L=65*T;F=L*262
lut=[int(x,16) for x in "000 d03 009 d2d 072 555 22f 6af 850 f60 aaa f98 1d0 ff0 4f9 fff".split()]
regs=Counter(); ev=defaultdict(list); yidx=defaultdict(Counter); writes=Counter(); irqs=Counter()
for r in csv.DictReader(open('run/irq.csv')):
 t=int(r['tick']);b=int(r['vbl_tick']);irqs[(t-b)//L]+=1
for row in open('run/raster.csv'):
 if row.startswith('tick'):continue
 t,b,op,ad,v,pc,_,_,_,_,_,y,*_=row.split(',')
 if op=='R' and ad.endswith(('c000','c010')):continue
 t=int(t);b=int(b);v=int(v,16);ad=int(ad,16);pc=int(pc,16)
 if op=='E':writes[pc]+=1;continue
 if op in 'WR':regs[op,ad,pc]+=1
 if ad in [0xc034,0xe19e00,0xe19e01,0xc032] and op!='R':
  ev[ad].append((t,v,b,int(y,16)))
  if ad==0xc034:yidx[int(y,16)][((t-b)//L,((t-b)//T)%65,v&15)]+=1
print('irq',irqs,'edge writers',[(hex(pc),n) for pc,n in writes.most_common(10)],'registers',[(o,hex(a),hex(p),n) for (o,a,p),n in regs.most_common(22)])
D=ev[0xc034];print('C034',len(D),'idx range',min(yidx),max(yidx))
for y in range(17):print(y,yidx[y].most_common(5))
print('intervals',Counter((k[0]-j[0])/T for j,k in zip(D,D[1:])).most_common(10))
ts={a:np.array([e[0] for e in E]) for a,E in ev.items()};vs={a:np.array([e[1] for e in E]) for a,E in ev.items()}
def at(a,t):return vs[a][np.searchsorted(ts[a],t,side="right")-1]
def pal(t):return at(0xe19e00,t)+256*(at(0xe19e01,t)&15)
def bor(t):return at(0xc034,t)&15
tt=ts[0xc034][:-1][np.diff(ts[0xc034])==58*T]
print('pairs',len(tt),np.sum(pal(tt+11*T)==np.array(lut)[bor(tt+58*T)]))
frames=sorted(set(e[2] for e in D))[2:-1]; nf=len(frames)
idx={v:i for i,v in enumerate(frames)}
sc=np.full((nf,200),-1); px=np.zeros((nf,200,2),int); bg=sc.copy(); edges=np.zeros_like(px)
for r in csv.DictReader(open('run/palette_snapshots.csv')):
 k=int(r['render_vbl']);l=int(r['line'])
 if k not in idx:continue
 i=idx[k];sc[i,l]=int(r['scb'],16)
 colors=np.frombuffer(bytes.fromhex(r['palette_bytes']),dtype='<u2') & 4095
 bg[i,l]=colors[0]
 px[i,l]=[int(r['left0'],16)>>4,int(r['right0'],16)&15]
 edges[i,l]=colors[px[i,l]]
print('frames',nf,'missing',np.sum(sc<0))
t=np.array(frames)[:,None]+np.arange(200)[None,:]*L
def samples(h):return bor(t+np.rint(h*T).astype('int64'))
def hexcounts(x):return ' '.join(f'{k:03x}({n})' for k,n in Counter(x).most_common(4))
print('scb groups',[(i,int(sc[0,i])) for i in range(200) if i==0 or sc[0,i]!=sc[0,i-1]])
print('l scb palette-at-start left-stored right-stored h23 h51 h66')
for l in range(177,200):
 print(l,hexcounts(sc[:,l]),hexcounts(pal(t[:,l]+T//2) if sc[0,l]==0 else bg[:,l]),*(hexcounts(edges[:,l,k]) for k in (0,1)),*(hexcounts(np.array(lut)[bor(t[:,l]+h*T)]) for h in (23,51,66)))
np.savez('data',t=t,sc=sc,px=px,bg=bg,edges=edges,tb=ts[0xc034],vb=vs[0xc034],tl=ts[0xe19e00],vl=vs[0xe19e00],th=ts[0xe19e01],vh=vs[0xe19e01],lut=lut)
