#!/usr/bin/env python3
"""Add A2RADIO.SYSTEM to the pinned 8 MiB Beta1 image, leaving input untouched."""
import hashlib, sys
from pathlib import Path
BASE_SHA="4b9b37be4357f1f3588c44709176d00deca359e490ff3d243124224eb0a26bae"
def sha(b): return hashlib.sha256(b).hexdigest()
def insert(base, executable):
    assert len(base)==8388608 and sha(base)==BASE_SHA, "unexpected base image"
    assert 0<len(executable)<=32768, "SYS length"
    img=bytearray(base)
    def get16(p):return int.from_bytes(img[p:p+2],"little")
    def put16(p,v):img[p:p+2]=v.to_bytes(2,"little")
    hdr=2*512
    assert img[hdr+0x23]==39 and img[hdr+0x24]==13 and get16(hdr+0x29)==16384
    bitmap=get16(hdr+0x27)*512
    free_entry=None;ntp=None;seen=set();block=2;prev=0
    while block:
        assert 0<block<16384 and block not in seen and get16(block*512)==prev
        seen.add(block)
        for j in range(13):
            if block==2 and j==0:continue
            p=block*512+4+j*39
            kind=img[p]>>4
            if not kind:
                if free_entry is None:free_entry=p
                continue
            name=bytes(img[p+1:p+1+(img[p]&15)])
            assert name!=b"A2RADIO.SYSTEM"
            if name==b"NTPDIAG.SYSTEM":ntp=p
        prev=block;block=get16(block*512+2)
    assert free_entry is not None and ntp is not None and img[ntp+16]==255
    blocks=(len(executable)+511)//512
    need=blocks+(blocks>1)
    alloc=[]
    for b in range(3,16384):
        if img[bitmap+b//8] & (0x80>>(b%8)):
            assert b not in seen
            alloc.append(b)
            if len(alloc)==need:break
    assert len(alloc)==need
    for b in alloc:img[bitmap+b//8]&=~(0x80>>(b%8))
    key=alloc[0];data=alloc[1:] if blocks>1 else alloc
    if blocks>1:
        idx=bytearray(512)
        for i,b in enumerate(data):idx[i]=b&255;idx[256+i]=b>>8
        img[key*512:(key+1)*512]=idx
    for i,b in enumerate(data):
        img[b*512:(b+1)*512]=executable[i*512:(i+1)*512].ljust(512,b"\0")
    p=free_entry;name=b"A2RADIO.SYSTEM"
    img[p:p+39]=bytes(39)
    img[p]=(0x20 if blocks>1 else 0x10)|len(name)
    img[p+1:p+1+len(name)]=name;img[p+16]=0xff
    put16(p+17,key);put16(p+19,need)
    img[p+21:p+24]=len(executable).to_bytes(3,"little")
    img[p+30]=0xe3
    img[p+31:p+33]=img[ntp+31:ntp+33]
    put16(p+37,2);put16(hdr+0x25,get16(hdr+0x25)+1)
    actual=b"".join(img[b*512:(b+1)*512] for b in data)[:len(executable)]
    assert actual==executable
    allowed=set(alloc)|{p//512,2}|{(bitmap+b//8)//512 for b in alloc}
    assert all(i//512 in allowed for i,(a,b) in enumerate(zip(base,img)) if a!=b)
    # Confirm other directory bytes are unchanged apart from header count.
    for b in seen:
        for i in range(b*512,(b+1)*512):
            if i in (hdr+0x25,hdr+0x26) or p<=i<p+39:continue
            assert img[i]==base[i]
    return img
if __name__=="__main__":
    a,b,c=map(Path,sys.argv[1:])
    assert a.resolve()!=c.resolve()
    base=a.read_bytes();exe=b.read_bytes();out=insert(base,exe)
    c.write_bytes(out)
    print("A2RADIO.SYSTEM",len(exe),sha(exe))
    print(c,len(out),sha(out))
