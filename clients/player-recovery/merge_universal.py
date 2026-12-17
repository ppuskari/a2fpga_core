#!/usr/bin/env python3
"""Merge standalone recovery clients into the uploaded Universal 8 MiB PO.

Never replace existing Universal executables or overlays; install alternate
standalone names if a same-name file is different. The R5 NTPDIAG is separately
available for display/SDRAM A/B tests.
"""
from pathlib import Path
import sys
from package import root, extract, add, sha, u16

R5_HASH="0819c148e601fa2bec092e216682240a90e4d3af4f928fbad3aec35917311895"
MOD_HASH="57b7ebe01e0c76814b4ab37e84ba840556bfcf46a736be6523cb6d1287a35470"
RADIO_HASH="799c1fc379a228b0b213d20957a7814128150fa5d4d1c684ba6138f6ff2591b3"
def read_small(img,p):
    # Support sparse seedling/sapling files without inventing nonzero bytes.
    n=int.from_bytes(img[p+21:p+24],"little")
    key=u16(img,p+17); st=img[p]>>4
    if st==1:
        assert n<=512
        if not key: return bytes(n)
        assert 2<=key<16384
        return bytes(img[key*512:key*512+n])
    assert st==2 and n<=131072
    if not key: return bytes(n)
    assert 2<=key<16384
    data=[]
    for i in range((n+511)//512):
        ptr=img[key*512+i]+256*img[key*512+256+i]
        assert ptr==0 or 2<=ptr<16384
        data.append(bytes(512) if not ptr else bytes(img[ptr*512:(ptr+1)*512]))
    return b"".join(data)[:n]
def install(img, preferred, alternate, data):
    _,_,entries,_,_=root(img)
    for name in (preferred,alternate):
        if name in entries:
            p=entries[name]
            if img[p+16]==0xff and img[p]>>4 in (1,2) and read_small(img,p)==data:
                print("Already present",name,len(data),sha(data))
                return name
            continue
        add(img,name,data)
        return name
    raise ValueError("Both requested and alternate names conflict: "+preferred)
def main():
    universal,r5,mod,radio,out=map(Path,sys.argv[1:])
    assert universal.resolve()!=out.resolve()
    original=universal.read_bytes()
    img=bytearray(original)
    _,_,before,_,_=root(original)
    assert "PRODOS" in before and original[before["PRODOS"]+16]==0xff
    assert "A2MEDIA.SYSTEM" in before and original[before["A2MEDIA.SYSTEM"]+16]==0xff
    print("Universal input",len(original),sha(original))
    assert len(original)==8388608
    for n,p in before.items():
        if n in ("A2NTP.BIN","A2MOD.BIN","A2RADIO.BIN"):
            assert original[p+16]==0x06
    r5img=r5.read_bytes()
    _,_,r5entries,_,_=root(r5img)
    ntp=extract(r5img,r5entries["NTPDIAG.SYSTEM"])
    moddata=mod.read_bytes()
    radiodata=radio.read_bytes()
    assert sha(ntp)==R5_HASH
    assert sha(moddata)==MOD_HASH
    assert sha(radiodata)==RADIO_HASH
    install(img,"A2MOD.SYSTEM","MODM8.SYSTEM",moddata)
    install(img,"A2RADIO.SYSTEM","RADIOA7.SYSTEM",radiodata)
    if "NTPDIAG.SYSTEM" not in before:
        install(img,"NTPDIAG.SYSTEM","NTPR5.SYSTEM",ntp)
    install(img,"NTPR5.SYSTEM","NTPR5ALT.SYSTEM",ntp)
    _,_,after,_,_=root(img)
    # ProDOS directory records and all boot blocks remain exact.
    assert img[:1024]==original[:1024]
    for n,p in before.items():
        assert after[n]==p and img[p:p+39]==original[p:p+39]
        if original[p]>>4 in (1,2):
            assert read_small(img,p)==read_small(original,p)
    print("Final root catalog:")
    for n,p in after.items():
        sz=int.from_bytes(img[p+21:p+24],"little")
        print(f"{n:15} type={img[p+16]:02X} aux={u16(img,p+31):04X} length={sz}")
        if img[p]>>4 in (1,2) and img[p+16] in (0x06,0xff):
            print("  SHA256",sha(read_small(img,p)))
    assert len(img)==8388608
    out.write_bytes(img)
    print("PASS",out.name,len(img),sha(img))
if __name__=="__main__": main()
