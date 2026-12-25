import csv,collections,math,json,bisect
from pathlib import Path
from collections import Counter
T=65536
p=[int(x,16) for x in "000 d03 009 d2d 072 555 22f 6af 850 f60 aaa f98 1d0 ff0 4f9 fff".split()]
events=[];fs=[];snap={}
for r in csv.DictReader(open('run/raster.csv')):
 a=int(r['address'],16)
 if r['op']=='W' and a==0xc034 and r['pc']=='000a1e':
  v=int(r['vbl_tick'])
  if not fs or fs[-1]!=v:fs.append(v)
  k=52
 elif r['op']=='P' and a in (0xe19e00,0xe19e01):k=a-0xe19e00+60
 else:continue
 events.append((int(r['tick']),k,int(r['value'],16)))
for r in csv.DictReader(open('run/palette_snapshots.csv')):
 snap[int(r['render_vbl']),int(r['line'])]=int(r['scb'],16)
ts={a:[t for t,k,v in events if k==a] for a in (52,60,61)}
vs={a:[v for t,k,v in events if k==a] for a in ts}
def read(t,a):return vs[a][bisect.bisect_right(ts[a],t)-1]
def rgb(t):return read(t,60)+256*(read(t,61)&15)
def col(t):return read(t,52)&15
hits=Counter((rgb(t+11*T)==p[col(n)],(n-t)//T) for t,n in zip(ts[52],ts[52][1:]) if n-t==58*T)
print(hits)
rows=[(v,l) for v in fs[2:-1] for l in range(192) if snap.get((v,l))==0]
print(len(rows), sorted(set(l for _,l in rows)))
for delay in [6,20,40,60,100]:
 pairs=[(t,rgb(t+delay*T/52.8)) for v,l in rows for t in [v+l*65*T]]
 for name,subset in [('upper',[q for q,(v,l) in zip(pairs,rows) if l<100]),('lower',[q for q,(v,l) in zip(pairs,rows) if l>=100])]:
  scores=[(sum(p[col(t+(1195+math.ceil((x+1)*53/16)-1)*T/52.8)]!=c for t,c in subset),x) for x in [0,39,384,400,416,432,448,464,480,672]]
  print(delay,name,len(subset),scores)
out=[]
for i in (25,63,112,173,237,315):
 v=fs[i]; start=v-20*65*T
 e=[[-68640,k,read(start-1,k)] for k in ts]+[[round((t-v)*52.8/T),k,b] for t,k,b in events if start<=t<v+220*65*T]
 out.append([e,[snap.get((v,l),255) for l in range(200)]])
print('missing snapshot',[s.count(255) for e,s in out])
Path('test/cyclo.json').write_text(json.dumps(out,separators=(',',':')))
print('Frame and row sensitivity on palette-zero rows. Delta refers to the border source.')
for delta in (-1,0,1):
 for dr in (-1,0,1):
  c=Counter()
  for v,l in rows:
   t=v+l*65*T
   origin=t+(delta*262+dr)*65*T
   c['upper' if l<100 else 'lower']+=p[col(origin+2682*T/52.8)]!=rgb(t+6*T/52.8)
  print(delta,dr,c)
from collections import defaultdict,Counter
import json
f=defaultdict(list)
for line in open('xmas/raster.csv'):
 if ',W,' not in line:continue
 t,b,op,a,v,*_=line.split(',')
 if a.endswith(('c034','c029')):
  f[int(b)].append([round((int(t)-int(b))*52.8/65536),int(a[-2:],16),int(v,16)])
def key(ev):return tuple(t//3432 for t,a,v in ev if 160*3432<=t<186*3432 and a==52 and (v&15)==1)
print(len(f),Counter(map(key,f.values())).most_common(4))
good=[e for e in f.values() if len(key(e))==5 and e[-1][0]>220*3432]
print(len(good))
if good:
 frames=[good[i*(len(good)-1)//7] for i in range(8)]
 print([len(e) for e in frames])
 open('test/fta.json','w').write(json.dumps(frames,separators=(',',':')))
