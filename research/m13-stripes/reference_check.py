"""Reference checks for M13 viewport mapping and the Stripes raster-counter sweep.
This is an independent behavioral model, not an HDL simulation.
"""
def row_map(row, legacy):
    start, end, top = (238,216,24) if legacy else (242,220,20)
    return (row-start if row>=start else row+top,
            row>=start or row<end,
            row!=start and (row>start or row<=end))

def counter_to_line(raw):
    assert 0x7d <= raw <= 0xff
    return (raw-0x80)*2 if raw >= 0x80 else raw*2+6

def sweep():
    # Table updates from the disassembled demo: four positions, each
    # increment/decrement by one counter unit (two native scanlines).
    t=[0x83,0x81,0x7f,0x7d]
    direction=0xff
    reverse=0
    rows=set()
    for _ in range(300):
        for x in reversed(range(4)):
            rows.add(counter_to_line(t[x]))
        if direction:
            for x in reversed(range(4)):
                t[x]=(t[x]+1)&255
                if not t[x]: t[x]=0x7d
                elif t[x]==0xee: direction=(direction+1)&255
        else:
            for x in reversed(range(4)):
                t[x]=(t[x]-1)&255
                if t[x]==0x7c: t[x]=0xff
                elif t[x]==0xfa: direction=(direction-1)&255
        if direction!=reverse:
            reverse=direction
    assert 0 in rows and 260 in rows
    assert any(192<=r<216 for r in rows)
    return rows

for legacy in (False,True):
    start,end,top=(238,216,24) if legacy else (242,220,20)
    left=[row_map(r,legacy)[0] for r in list(range(start,262))+list(range(end))]
    right=[row_map(r,legacy)[0]-1 for r in list(range(start+1,262))+list(range(end+1))]
    assert left==list(range(240)),left
    assert right==list(range(240)),right
    assert row_map(0,legacy)[0]==top
    assert row_map(end,legacy)[0]==240
    print(f"{'TEXT' if legacy else 'SHR'}: left/active and previous-line right cover all 240 viewport rows in order; line 0 -> row {top}")

# C022 low nibble is background, high nibble foreground.
old=0xf0
for border in (1,15,2,0):
    down=(old&0xf0)|border
    assert down>>4==15 and down&15==border
for fg in (1,15,2,15):
    up=(old&0x0f)|(fg<<4)
    assert up&15==0 and up>>4==fg
print('Palette: background and foreground writes preserve the opposite nibble')
rows=sweep()
print(f'Demo sweep: {len(rows)} unique even raster lines; top 0, bottom 260, bottom-visible region included')
print('PASS: reference model only; not a compiled RTL simulation')
