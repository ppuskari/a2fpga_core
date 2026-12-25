import numpy as np, json
from pathlib import Path
globals().update(np.load("data.npz"))
out=[]
for k in (3,14,29,44,500,944):
    origin=t[k,0]
    ev=[]
    for code,ts,vs in ((52,tb,vb),(60,tl,vl),(61,th,vh)):
        i,j=np.searchsorted(ts,origin+np.array([-20,220])*65*65536)
        ev.append([-68640,code,int(vs[i-1])])
        ev.extend([round((int(x)-int(origin))*52.8/65536),code,int(v)] for x,v in zip(ts[i:j],vs[i:j]))
    out.append([sorted(ev),sc[k].tolist()])
Path("cyclo.json").write_text(json.dumps(out,separators=(',',':')))
