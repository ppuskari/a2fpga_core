#!/usr/bin/env python3
import csv,collections,glob
tot=collections.Counter()
for name in ('base','trial'):
 for p in sorted(glob.glob(name+'[0-5].csv')):
  i=p[len(name)]; ref={(int(r['row']),int(r['x'])):(int(r['nominal']),int(r['effective'])) for r in csv.DictReader(open('ref'+i+'.csv'))}
  with open(p) as fh:
   header=next(fh).strip()
   if not header.startswith('count,'): raise ValueError(p)
   for row in csv.reader(fh):
    if len(row)!=3:continue
    r,x,c=map(int,row)
    if (r,x) not in ref:continue
    for j,model in enumerate(('nominal','effective')):
     # Only rows where at least one reference pixel or the observed pixel is not black.
     # This avoids hiding errors in the large unchanging black region.
     exp=ref[r,x][j]
     region='top' if r<60 else ('bottom' if r>=177 else 'middle')
     side='L' if x<40 else 'R'
     key=(name,model,region,side)
     tot[key,'all']+=1
     tot[key,'wrong']+=c!=exp
     tot[key,'nonblack']+=bool(c or exp)
 print(name)
 for model in ('nominal','effective'):
  for region in ('top','bottom','middle'):
   for side in ('L','R'):
    k=(name,model,region,side)
    n=tot[k,'nonblack'];w=tot[k,'wrong']; print(model,region,side,w,n,round(100*w/n,2) if n else 0)
