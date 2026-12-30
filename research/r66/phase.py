"""Long replay with independent publication, FIFO edge and burst clocks.
Only the selected near-crossing windows in rtl.py use cycle-level simulation.
"""
from collections import Counter
import csv
import sys
import numpy as np

LINE = 912 * 54_000_000 / 14_318_180
FRAME = 262 * LINE
OUT = 525 * 1716


def load(path):
    with open(path) as f:
        rows = list(csv.DictReader(f))
    n = int(rows[-1]['frame'])+1
    assert rows[0]['pc']=='2027'
    assert len(rows)%2
    transitions = []
    direction = np.zeros(n*262,dtype=np.int32)
    colors = np.zeros(n*262,dtype=np.uint8)
    has_event = np.zeros(n*262,dtype=bool)
    pc = None
    prev = 0xf0
    for a,b in zip(rows[1::2],rows[2::2]):
        assert a['pc']=='2052' and b['pc'] in ('2060','206d')
        assert (a['frame'],a['line'])==(b['frame'],b['line'])
        assert 132<(int(a['h'])+1)*53<1194 and 192<(int(b['h'])+1)*53<2100
        assert int(b['old'],16)==prev
        pos = int(a['frame'])*262+int(a['line'])
        assert not has_event[pos]
        has_event[pos] = True
        colors[pos] = c = int(a['new'],16)&15
        fg = b['pc']=='2060'
        prev = (c or 15)*16 if fg else 240+c
        assert prev==int(b['new'],16)
        direction[pos] = -1 if fg else 1
        if b['pc']!=pc:
            transitions.append(pos)
            pc=b['pc']
    # Count only complete reversals bounded by two starts of the same pass.
    cycles=(len(transitions)-2)//2
    print('Native frames',n,'paired writes',has_event.sum(),'complete round trips',cycles)
    print('Border writes per native frame',Counter(has_event.reshape(-1,262).sum(axis=1).tolist()))
    assert cycles>=100
    indices = np.maximum.accumulate(np.where(has_event,np.arange(n*262,dtype=np.int32),0))
    # History publication intervals are 238..261 of previous, 0..237 of current.
    events=direction[238:-24].reshape(-1,262)
    assert np.all((events!=0).sum(axis=1)>=2)
    bg = (events.min(axis=1)>=0)
    return colors[indices], direction[indices], bg


def run(path):
    colors, direction, bg = load(path)
    n = len(colors)//262
    print('Logic clocks per native and output frame',FRAME,OUT,
          'phase wrap every %.2f HDMI frames'%(FRAME/(FRAME-OUT)))
    # Test a spread of FIFO stalls and request spacings within line budget.
    # Integer timestamps retain same-cycle read-before-write semantics.
    for phase,stall,stride in [(0,0,10),(.25,23,15),(.5,71,19),(.875,127,22)]:
        counts=Counter()
        age=[]
        for lo in range(5,n-3,512):
            d=np.arange(lo,min(n-3,lo+512))[:,None]*OUT+round(phase*FRAME)
            row=np.arange(192)[None,:]
            # Snapshot in previous HDMI blank. First issue is after CY synchronization.
            start=d+1716*np.where(row==0,36,46+2*row)
            probe=start-116
            first=start+5
            last=first+139*stride
            # Most recent native hsync for this row at the probe.
            g=np.floor((probe-row*LINE)/FRAME).astype(np.int32)
            h=np.rint(g*FRAME+row*LINE).astype(np.int64)
            a=h+70+stall
            b=h+2302+stall
            # History lookup at x800, 2-cycle RAM update allowance. For a
            # probe just before next hsync, neither edge can yet be newer
            # unless the read straddles the next row start.
            snap=g-(b+2>=probe)
            la=np.where(first>a,g,snap)
            rb=np.where(last>b,g,snap)
            next_h=np.rint((g+1)*FRAME+row*LINE).astype(np.int64)
            la=np.where(first>next_h+70+stall,g+1,la)
            rb=np.where(last>next_h+2302+stall,g+1,rb)
            # Independent oracle, read-before-write on coincident issue.
            left_gen=np.floor((first-71-stall-row*LINE+0.5)/FRAME).astype(np.int32)
            right_gen=np.floor((last-2303-stall-row*LINE+0.5)/FRAME).astype(np.int32)
            left=colors[262*left_gen+row-1]
            right=colors[262*right_gen+row]
            assert np.array_equal(la,left_gen) and np.array_equal(rb,right_gen)
            # Last completed bank visible to the two-flop handshake at Y=480.
            bank=np.floor((d-45*1716-5-238*LINE)/FRAME).astype(np.int32)
            baseline=colors[bank*262+row-3*bg[bank-1]]
            # History closes at line 238 of generation g. The normal
            # framebuffer lead is one generation. Separate excess slip
            # from any fixed calibration error by comparing against g+1.
            nominal=bank+1
            skew_l=colors[nominal*262+row-1]!=left
            skew_r=colors[nominal*262+row]!=right
            counts['one_side']+=int(np.sum(np.any(skew_l,axis=1)^np.any(skew_r,axis=1)))
            counts['both']+=int(np.sum(np.any(skew_l,axis=1)&np.any(skew_r,axis=1)))
            age.extend(np.any(skew_l|skew_r,axis=1).tolist())
            counts['crossed']+=int(np.sum(left_gen!=right_gen))
            counts['near']+=int(np.sum((abs(a-first)<=4)|(abs(b-last)<=4)))
            counts['age_left']+=int(skew_l.sum())
            counts['age_right']+=int(skew_r.sum())
            counts['baseline_left']+=int((baseline!=left).sum())
            counts['baseline_right']+=int((baseline!=right).sum())
            for name,sign in (('up',-1),('down',1)):
                counts[name]+=int(np.sum((direction[262*left_gen+row]==sign)&(skew_l|skew_r)))
            for copy in (0,1):
                counts['copy'+str(copy)]+=int(left.size*2)
                counts['bad'+str(copy)]+=int(np.sum(colors[262*la+row-1]!=left)+np.sum(colors[262*rb+row]!=right))
        indices=np.flatnonzero(age)
        groups=np.split(indices,np.where(np.diff(indices)>50)[0]+1)
        print('phase',phase,'stall',stall,'burst interval',stride,dict(counts),
              'age windows',[(int(g[0])+5,int(g[-1])+5) for g in groups if g.size])
        assert counts['up'] and counts['down'] and counts['crossed'] and not counts['bad0'] and not counts['bad1']


if __name__=='__main__':
    run(sys.argv[1])
