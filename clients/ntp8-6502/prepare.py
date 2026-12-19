#!/usr/bin/env python3
"""Generate or validate the restricted NTP v0 fixture and NMOS 6502 table."""
import argparse
from pathlib import Path
import math

PERIOD = [1712,1616,1524,1440,1356,1280,1208,1140,1076,1016,960,906,
          856,808,762,720,678,640,604,570,538,508,480,453,
          428,404,381,360,339,320,302,285,269,254,240,226,
          214,202,190,180,170,160,151,143,135,127,120,113,
          107,101,95,90,85,80,75,71,67,63,60,56,
          53,50,47,45,42,40,37,35,33,31,30,28]
def fixture():
    p=bytearray(1024)
    def cell(row,track,n=0,i=0,e=0,x=0):
        off=(row*4+track)*4
        p[off:off+4]=bytes((n,i,e,x))
    for k,n in enumerate((25,29,32,37)):
        cell(2+k*4,k,n,1)
        cell(5+k*4,k,0,0,12,0)
    cell(18,0,0,0,15,0)
    wave=bytes(round(128+110*math.sin(j*8*2*math.pi/256)) for j in range(256))
    return b'nfc!'+bytes([0,4,1,1,1,1,0,0,1,5,0,1,48,0,1,0,0])+p+wave
def validate(b):
    if len(b)!=1301 or b[:9]!=b'nfc!\0\4\1\1\1':
        raise ValueError("need v0, four tracks, one instrument, one pattern/order")
    if any(c>1 for c in b[9:13]) or b[13:16]!=bytes((5,0,1)) or b[16]>64 or b[17:21]!=bytes((0,1,0,0)):
        raise ValueError("need stereo routes, 256-byte ideal untuned loop at page 1, order 0")
    if not all(b[1045:]):
        raise ValueError("loop must contain no zero terminators")
    for i in range(21,1045,4):
        n,ins,e,x=b[i:i+4]
        if n>72 or ins>1 or not ((e==0 and x==0) or e==12 or (e==15 and x<32)):
            raise ValueError("unsupported note, instrument or effect")
def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("out",type=Path)
    p.add_argument("--song",type=Path)
    a=p.parse_args()
    b=a.song.read_bytes() if a.song else fixture()
    validate(b)
    a.out.mkdir(parents=True,exist_ok=True)
    (a.out/"song.ntp").write_bytes(b)
    import re
    h=(Path(__file__).resolve().parent/"ntp_periods.h").read_text()
    rows=[list(map(int,re.findall(r"\d+",x))) for x in re.findall(r"\{([^{}]+)\}",h)]
    assert len(rows)==16 and all(len(r)==72 for r in rows) and rows[0]==PERIOD
    def table(name,values):
        return name+":\n"+''.join("    .byte "+",".join(str(x&255) for x in values[i:i+24])+"\n" for i in range(0,len(values),24))
    out=table("base_lo",PERIOD)+table("base_hi",[x>>8 for x in PERIOD])
    for i,row in enumerate(rows):
        d=[a-b for a,b in zip(row,PERIOD)]
        assert all(-128<=x<128 for x in d)
        out+=table("tune_"+str(i),d)
    out+="tune_ptr_lo: .byte "+",".join("<tune_"+str(i) for i in range(16))+"\n"
    out+="tune_ptr_hi: .byte "+",".join(">tune_"+str(i) for i in range(16))+"\n"
    f=[0 if p<27 else (113500627+(1645*p)//2)//(1645*p) for p in range(1815)]
    assert all(x<256 for x in f[512:])
    out+=".align 256\n"+table("period_freq_lo",f)
    out+="A6_PADDING_CODE\n"
    out+=".align 256\n"+table("period_freq_hi",[v>>8 for v in f[:512]])
    q=[0,3212,6393,9512,12540,15447,18205,20788,23170,25330,27246,28899,30274,31357,32138,32610,32768]
    m=[(q[min(j,32-j)]*d+16384)//32768 for d in range(16) for j in range(32)]
    out+=table("mod_lut0",m[:256])+table("mod_lut1",m[256:])
    t=[(2557500+b*(2 if b<40 else 1)//2)//(b*(2 if b<40 else 1))-2 for b in range(32,256)]
    assert all(0<=v<=65535 for v in t)
    out+=table("tempo_lo",t)+table("tempo_hi",[v>>8 for v in t])
    (a.out/"frequency.inc").write_text(out)
if __name__=="__main__":
    main()
