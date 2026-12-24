#!/usr/bin/env python3
"""Score all captured perimeter pixels, including top/bottom, and check doubled lines.

Run after replay of six trace fixtures. Reference timing is idealized, 3432 logic
ticks/65 slow cycles, not a measured VGC hardware phase. The effective model
also covers the GSplus renderer's integer rounding and differing right wrap.
"""
import bisect, collections, csv, pathlib
totals=collections.Counter()
for kind in ('base','final'):
    for i in range(6):
        events=[tuple(map(int,l.split())) for l in open(f'stim{i}.txt')]
        ticks,colors=zip(*events)
        with open(f'all{kind}{i}.csv') as f:
            for r in csv.reader(f):
                if r[0]=='count':
                    assert int(r[1])<=256
                    totals[kind,'event_total']+=int(r[1])
                    continue
                if r[0]=='duplicates':
                    totals[kind,'doubled_pixels']+=int(r[1])
                    totals[kind,'doubled_mismatches']+=int(r[2])
                    continue
                row,x,actual=map(int,r)
                if row>=2**31: row-=2**32  # SV unsigned y/2-20 wraps for top margin
                area='top_entire' if row<0 else ('bottom_entire' if row>=200 else ('left' if x<40 else 'right'))
                if x<40: scan=row; h=21+x//10; delta=1
                elif x<680: scan=row; h=25+(x-40)//16; delta=1
                else: scan=row+1; h=(x-680)//10; delta=2
                for model in ('nominal','effective'):
                    sample=round((scan*65+h+(delta if model=='effective' else 0))*3432/65)
                    index=bisect.bisect_right(ticks,sample)-1
                    expected=colors[index] if index>=0 else 0
                    totals[kind,model,area,'pixels']+=1
                    totals[kind,model,area,'wrong']+=actual!=expected
for kind in ('base','final'):
    print(kind,'count',totals[kind,'event_total'],'copies',totals[kind,'doubled_pixels'],'copy mismatches',totals[kind,'doubled_mismatches'])
    for model in ('nominal','effective'):
        for area in ('top_entire','bottom_entire','left','right'):
            print(model,area,totals[kind,model,area,'wrong'],totals[kind,model,area,'pixels'])
