#!/usr/bin/env python3
"""Preserve the pinned R5/A7R1 volume; add independent M8 MOD player."""
import hashlib
import sys
from pathlib import Path

B=512
N=16384
def sha(x): return hashlib.sha256(x).hexdigest()
def u16(x,p): return int.from_bytes(x[p:p+2],"little")
def p16(x,p,n): x[p:p+2]=n.to_bytes(2,"little")
def root(x):
    assert len(x)==N*B
    head=2*B+4
    assert x[head]>>4==15 and x[head+31]==39 and x[head+32]==13
    assert u16(x,head+37)==N
    bitmap=u16(x,head+35)*B
    assert 2*B<=bitmap<len(x)-2047
    ent={}; empty=[]; seen=set(); prev=0; b=2
    while b:
        assert 2<=b<N and b not in seen and u16(x,b*B)==prev
        seen.add(b)
        for i in range(1 if b==2 else 0,13):
            p=b*B+4+i*39
            if x[p]>>4:
                name=bytes(x[p+1:p+1+(x[p]&15)]).decode("ascii")
                assert name not in ent
                ent[name]=p
            else: empty.append(p)
        prev,b=b,u16(x,b*B+2)
    assert len(ent)==u16(x,head+33)
    return head,bitmap,ent,empty,seen
def extract(x,p):
    n=int.from_bytes(x[p+21:p+24],"little")
    key=u16(x,p+17); st=x[p]>>4
    assert 2<=key<N and st in (1,2)
    if st==1:
        assert n<=B and u16(x,p+19)==1
        return bytes(x[key*B:key*B+n])
    parts=[]
    for i in range((n+B-1)//B):
        ptr=x[key*B+i]+256*x[key*B+256+i]
        assert 2<=ptr<N
        parts.append(bytes(x[ptr*B:(ptr+1)*B]))
    assert u16(x,p+19)==len(parts)+1
    return b"".join(parts)[:n]
def add(x,name,app):
    assert 0<len(app)<=0x8000 and 0<len(name)<=15
    original=bytes(x)
    head,bitmap,ent,empty,dirs=root(x)
    if name in ent:
        raise ValueError("name already present: "+name)
    assert empty
    p=empty[0]
    blocks=(len(app)+B-1)//B
    need=blocks+(blocks>1)
    allocated=[]
    for b in range(3,N):
        if x[bitmap+b//8] & (0x80>>(b%8)):
            assert b not in dirs and not bitmap//B<=b<bitmap//B+4
            allocated.append(b)
            if len(allocated)==need: break
    assert len(allocated)==need
    for b in allocated: x[bitmap+b//8]&=~(0x80>>(b%8))
    key=allocated[0]
    data=allocated[1:] if blocks>1 else allocated
    if blocks>1:
        idx=bytearray(B)
        for i,b in enumerate(data):idx[i]=b&255;idx[256+i]=b>>8
        x[key*B:(key+1)*B]=idx
    for i,b in enumerate(data):x[b*B:(b+1)*B]=app[i*B:(i+1)*B].ljust(B,b"\0")
    n=name.encode("ascii")
    x[p:p+39]=bytes(39)
    x[p]=(0x20 if blocks>1 else 0x10)|len(n)
    x[p+1:p+1+len(n)]=n;x[p+16]=0xff
    p16(x,p+17,key);p16(x,p+19,need)
    x[p+21:p+24]=len(app).to_bytes(3,"little")
    x[p+30]=0xe3;p16(x,p+31,0x2000);p16(x,p+37,2)
    p16(x,head+33,len(ent)+1)
    _,_,check,_,_=root(x)
    assert extract(x,check[name])==app
    assert all(x[q:q+39]==original[q:q+39] for q in ent.values())
    allowed=set(allocated)|{p//B,2}|{(bitmap+b//8)//B for b in allocated}
    assert all(i//B in allowed for i,(a,c) in enumerate(zip(original,x)) if a!=c)
    for b in dirs:
        for i in range(b*B,(b+1)*B):
            if i in (head+33,head+34) or p<=i<p+39:continue
            assert x[i]==original[i]
    print("Added",name,len(app),sha(app))
def main():
    src,mod,out=map(Path,sys.argv[1:])
    assert src.resolve()!=out.resolve()
    x=bytearray(src.read_bytes());app=mod.read_bytes()
    _,_,before,_,_=root(x)
    for name in ("PRODOS","NTPDIAG.SYSTEM","A2RADIO.SYSTEM"):
        assert name in before and x[before[name]+16]==0xff
    hashes={n:sha(extract(x,p)) for n,p in before.items() if x[p]>>4 in (1,2) and x[p+16]==0xff}
    if "A2MEDIA.SYSTEM" not in before:
        add(x,"A2MEDIA.SYSTEM",app)
    if "A2MOD.SYSTEM" not in before:
        add(x,"A2MOD.SYSTEM",app)
    else:
        assert extract(x,before["A2MOD.SYSTEM"])==app
    _,_,after,_,_=root(x)
    for name,h in hashes.items():assert sha(extract(x,after[name]))==h
    assert x[:2*B]==src.read_bytes()[:2*B]
    out.write_bytes(x)
    print("Final catalog:")
    for n,p in after.items():
        length=int.from_bytes(x[p+21:p+24],"little")
        print(f"{n:15} type={x[p+16]:02X} aux={u16(x,p+31):04X} length={length}")
        if x[p]>>4 in (1,2) and x[p+16]==0xff: print("  SHA256",sha(extract(x,p)))
    print(out.name,len(x),sha(x))
if __name__=="__main__":main()
