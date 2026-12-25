"""Trace-level burst classifier. All times in native cycles. No PC or Y input."""
import numpy as np
import json
from collections import Counter

class Detector:
    def __init__(self, lut):
        self.lut=lut
        self.ack=None
        self.reset()
    def reset(self):
        self.prev=None
        self.low=self.word=None
        self.period=None
        self.good=0
    def event(self,cycle,address,data):
        if address==0xc032 and not data&32:
            self.reset()
            self.ack=cycle
        elif address==0xc034:
            if self.prev is None:
                if self.ack is None or abs(cycle-self.ack-46)>2:
                    return
                self.ack=None
            else:
                delta=cycle-self.prev
                if (not 55<=delta<=62 or
                    (self.period is not None and abs(delta-self.period)>1) or
                    self.word!=self.lut[data&15]):
                    self.reset()
                    return
                self.period=delta
                self.good+=1
            self.prev=cycle
            self.low=self.word=None
            return self.good
        elif self.prev is not None:
            d=cycle-self.prev
            if address==0xe19e00 and abs(d-7)<=1:
                self.low=data
            if address==0xe19e01 and abs(d-11)<=1 and self.low is not None:
                self.word=self.low+256*(data&15)
        return None

def measure(stream):
    d=Detector(lut)
    accepted=Counter()
    for cycle,a,v in stream:
        result=d.event(cycle,a,v)
        if result is not None:accepted[result]+=1
    return [accepted[x] for x in (0,3,132)]

def load():
    for line in open('run/raster.csv'):
        if ',W,00c03' in line or ',P,e19e0' in line:
            t,_,_,addr,val,*_=line.split(',')
            yield int(t)/65536,int(addr,16),int(val,16)
lut=np.load('data.npz')['lut']
stream=list(load())
print('counts at first write, third verified pair and slot 132')
print('Cyclo',measure(stream))
assert measure(stream)==[1122,1122,1121]
assert measure(e for e in stream if e[1]!=0xe19e01)[1:]==[0,0]
assert measure(e for e in stream if e[1]!=0xc032)==[0,0,0]
print('missing high byte or ACK rejected')
for k,frame in enumerate(json.load(open('fta.json'))):
    border=[(t/52.8,0xc034,v) for t,a,v in frame if a==52]
    # Give the control a perfect artificial ACK and matching palette per pair.
    # Cadence alone must still reject it.
    fake=[(border[0][0]-46,0xc032,0)]
    for (t,a,v),(_,_,n) in zip(border,border[1:]):
        fake.extend([(t,a,v),(t+7,0xe19e00,lut[n&15]&255),(t+11,0xe19e01,lut[n&15]>>8)])
    fake.append(border[-1])
    assert measure(fake)==[1,0,0]
    print('FTA',k,'rejected',len(border),'border writes')
