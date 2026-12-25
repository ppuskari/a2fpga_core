"""Read only rendered pixels, independent of the event-time model."""
import numpy as np
from pathlib import Path
from collections import Counter
rows={r:Counter() for r in range(179,196)}
for p in sorted(Path('run').glob('screen-*.ppm')):
    with p.open('rb') as f:
        assert f.readline().strip()==b'P6'
        w,h=map(int,f.readline().split())
        assert w==704 and f.readline().strip()==b'255'
        im=np.frombuffer(f.read(),dtype=np.uint8).reshape(h,w,3)
    for r,d in rows.items():
        y=32+r*2
        rgb=im[y,[16,32,671,688]]>>4
        d.update([tuple('%x%x%x'%tuple(c) for c in rgb)])
print('GSplus actual PPM samples x=16 32 671 688. Counts include repeated images.')
for r,d in rows.items():print(r,*[f"{' '.join(x)} ({n})" for x,n in d.most_common()])
