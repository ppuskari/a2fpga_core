import numpy as np,json
import argparse
from pathlib import Path
p=argparse.ArgumentParser()
p.add_argument('fixtures',type=Path)
p.add_argument('--model',choices=['effective','nominal'],default='effective')
args=p.parse_args()
frames=json.load(args.fixtures.open())
# rows viewport 0..239 correspond native -20..219
rows=np.arange(-20,220)
xs=np.arange(720)
areas=[('top',lambda r,x:r<0),('bottom',lambda r,x:r>=200),('left',lambda r,x:(r>=0)&(r<200)&(x<40)),('right',lambda r,x:(r>=0)&(r<200)&(x>=680))]
rr,xx=np.broadcast_arrays(rows[:,None],xs[None,:])
mask=[f(rr,xx) for _,f in areas]
scan=np.where(xx>=680,rr+1,rr)
h=np.where(xx<40,21+xx//10,np.where(xx<680,25+(xx-40)//16,(xx-680)//10))
delta=np.where(xx>=680,2,1)
times=np.rint((scan*65+h+(delta if args.model=="effective" else 0))*3432/65).astype(int)
evs=[(np.array([e[0] for e in f]),np.array([e[1] for e in f])) for f in frames]
refs=[c[np.maximum(0,np.searchsorted(t,times,side='right')-1)] for t,c in evs]
# predicted sample times last logic edge of each position bin
def offsets(border_rate=10,main_rate=16):
 x=np.arange(680)
 # tick j=1 is first capture at F; bin positions before increment
 a=np.where(x<40, np.ceil((x+1)*53/border_rate),np.ceil(40*53/border_rate)+np.ceil((x-40+1)*53/main_rate))
 return a.astype(int)
def fit_left(f,br=10):
 ts=rr[:,:680]*3432+f+offsets(br)[None,:]
 result=np.zeros(3,dtype=int)
 for (t,c),ref in zip(evs,refs):
  idx=np.maximum(0,np.searchsorted(t,ts,side='right')-1)
  wrong=c[idx]!=ref[:,:680]
  result+= [np.count_nonzero(wrong & mask[0][:,:680]),np.count_nonzero(wrong & mask[1][:,:680]),np.count_nonzero(wrong & mask[2][:,:680])]
 return result
def fit_right(o,br):
 x=np.arange(40)
 ts=(rows[:,None]+1)*3432+o+np.ceil((x+1)*53/br).astype(int)[None,:]
 result=np.zeros(3,dtype=int)
 for (t,c),ref in zip(evs,refs):
  idx=np.maximum(0,np.searchsorted(t,ts,side='right')-1)
  wrong=c[idx]!=ref[:,680:]
  result += [np.count_nonzero(wrong & mask[0][:,680:]),np.count_nonzero(wrong & mask[1][:,680:]),np.count_nonzero(wrong & mask[3][:,680:])]
 return result

for br in (8,9,10,11,12,14,16):
    left=[(int(v.sum()),f,v.tolist()) for f in range(1040,1281,2) for v in [fit_left(f,br)]]
    right=[(int(v.sum()),o,v.tolist()) for o in range(-150,151,2) for v in [fit_right(o,br)]]
    print("rate",br,"left",sorted(left)[:2],"right",sorted(right)[:2])
