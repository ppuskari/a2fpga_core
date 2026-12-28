"""Behavioral equivalence checks for R3. Not RTL simulation or hardware tests."""
from itertools import product
from random import Random
from pathlib import Path

# Prior 4 flags vs 2-bit saturating/reject FSM, all abstract transition
# sequences through length 7 (including independent foreground writes).
for n in range(8):
    for seq in product(range(4),repeat=n):
        one=many=bad_bg=bad_fg=False
        state=0
        for t in seq:
            if t==1:
                many |= one; one=True
            if t==2: bad_bg=True
            if t==3: bad_fg=True
            if t in (2,3): state=3
            elif t==1 and state<2: state+=1
            assert (many and not bad_bg and not bad_fg)==(state==2)
print('PASS R2/R3 classifier equivalence across all abstract transition traces through length 7')

# All 512 request masks, colliding requests included, multiple data vectors.
rng=Random(0xA2)
for mask in range(512):
    for _ in range(16):
        data=[rng.randrange(256) for _ in range(10)]
        old=next((data[i] for i in range(9) if (mask>>i)&1),data[9])
        groups=[next((data[i] for i in range(g*3,g*3+3) if (mask>>i)&1),data[g*3+2]) for g in range(3)]
        valid=[bool(mask&(7<<(3*g))) for g in range(3)]
        assert old==next((groups[g] for g in range(3) if valid[g]),data[9])
print('PASS 8192 grouped read priority/fallback vectors (one registered cycle earlier than old bridge sample)')

# DIP is sampled once before the address phase, constant until reset.
for gs,m2sel,m2b0 in product((0,1),repeat=3):
    assert (m2sel if gs else 0,m2b0 if gs else 0)==(gs&m2sel,gs&m2b0)
print('PASS all eight M2SEL/M2B0 stable-DIP qualification combinations')

# Preserve 80-column address wrap for every start address and row/column.
for start in range(2048):
    for row in range(24):
        addr=(start+row*80)&2047
        for col in range(80):
            assert addr==(start+row*80+col)&2047
            addr=(addr+1)&2047
print('PASS all 3,932,160 Videx character addresses and wrap')

# Shared wide writer inputs equivalent to prior selected writer in a stable
# frame. A mode transition at vsync assumes both outputs blank at that edge.
for mode,va,ga in product((0,1),repeat=3):
    for _ in range(8):
        videx=rng.randrange(1<<18); vgc=rng.randrange(1<<18)
        assert ((va,videx) if mode else (ga,vgc))==((va if mode else ga),(videx if mode else vgc))
print('PASS shared writer frame-stable pixel selection; transition edge requires RTL/hardware test')

# The effective ROM address, not raw byte, selects G. Only alternate $47
# should be affected; regular C7, inverse 07 and flashing 47 stay intact.
def effective(ch,alt,flash):
    return ((bool(ch&128) or (bool(ch&64) and flash and not alt))<<7) | ((bool(ch&64) and (alt or bool(ch&128)))<<6) | (ch&63)
for ch,alt,flash,gs,console in product(range(256),(0,1),(0,1),(0,1),(0,1)):
    change=(effective(ch,alt,flash)==0x47 and gs and not console)
    assert bool(change)==bool(ch==0x47 and alt and gs and not console)
assert [0x7f if row%2==0 else 0 for row in range(8)]==[0x7f,0]*4
print('PASS 4096 effective MouseText address combinations; $47 four-rule bitmap candidate only')
print('Behavioral models pass; no RTL simulation or physical validation implied.')
