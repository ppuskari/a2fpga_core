#!/usr/bin/env python3
"""A7R2 candidate: hash-pinned native display shims on the exact Universal V1.
The original source for the launcher/NTP/overlay is not available in git.
Only audited 6502 COUT/PRBYTE operands and the radio browse entry are changed.
MOD overlay and older R5 rollback are preserved. No blanket binary search.
"""
import json, subprocess, sys, tempfile
from pathlib import Path
from package import root,extract,sha,add,u16,p16,B,N
from merge_universal import read_small
from py65.devices.mpu6502 import MPU

HERE=Path(__file__).resolve().parent
MANIFEST=json.loads((HERE/"native_patch_manifest.json").read_text())
MOD_HASH="57b7ebe01e0c76814b4ab37e84ba840556bfcf46a736be6523cb6d1287a35470"
R5_HASH="0819c148e601fa2bec092e216682240a90e4d3af4f928fbad3aec35917311895"
def assemble(name, spec, directory):
    origin=spec["origin"]; limit=spec["limit"]
    launcher=name=="A2MEDIA.SYSTEM"
    overlay=name=="A2RADIO.BIN"
    src=(HERE/("launcher_text.inc" if launcher else "native_text.inc")).read_text()
    names=["native_out"] if launcher else ["native_out","native_hex"]
    if overlay:
        src+=(HERE/"radio_browse.inc").read_text(); names.append("radio_browse")
    tmp=directory/"shim.s"; obj=directory/"shim.o"; out=directory/"shim.bin"
    cfg=directory/"shim.cfg"; labels=directory/"shim.lbl"
    tmp.write_text('.setcpu "6502"\n.segment "CODE"\n.export '+','.join(names)+'\n'+src)
    cfg.write_text(f'MEMORY {{ RAM: start=${origin:04X}, size=${limit-origin:04X}, file=%O; }}\nSEGMENTS {{ CODE: load=RAM, type=ro; }}\n')
    subprocess.run(["ca65",str(tmp),"-o",str(obj)],check=True)
    subprocess.run(["ld65","-C",str(cfg),str(obj),"-o",str(out),"-Ln",str(labels)],check=True)
    syms={line.split()[2].lstrip('.'):int(line.split()[1],16) for line in labels.read_text().splitlines() if line.startswith("al ")}
    data=out.read_bytes()
    assert syms["native_out"]==origin and origin+len(data)<=limit
    return data,syms
def test_shim(data,syms,origin,launcher):
    mem=[0]*65536;mem[origin:origin+len(data)]=data;mem[0xbf98]=0x80
    screen=[[" "]*80 for _ in range(24)]; row=col=scrolls=0
    def emit(a):
        nonlocal row,col,scrolls,screen
        a&=127
        if a==12:
            screen=[[" "]*80 for _ in range(24)];row=col=0
        elif a==25:row=col=0
        elif a==10:
            row+=1
            if row==24:scrolls+=1;row=23
        elif a==13:
            row+=1;col=0
            if row==24:scrolls+=1;row=23
        elif a==8:col=max(0,col-1)
        elif a>=32:
            screen[row][col]=chr(a);col+=1
            if col==80:
                col=0;row+=1
                if row==24:scrolls+=1;row=23
    m=MPU(memory=mem)
    def call(addr,a):
        m.pc=addr;m.sp=0xff;m.a=a;m.x=0x27;m.y=0x36
        m.stPushWord(0x1ffe)
        for i in range(100000):
            if m.pc==0x1fff:
                if not launcher:assert (m.a,m.x,m.y)==(a,0x27,0x36)
                return
            if m.pc==0xfded:
                emit(m.a)
                # simulate firmware clobbering index registers
                m.x=0x55;m.y=0xaa
                m.pc=(m.stPopWord()+1)&0xffff
            else:m.step()
        raise AssertionError("display shim failed to return")
    out=syms["native_out"];call(out,0x8c)
    for i in range(10):
        for c in f"{i} TITLE":call(out,ord(c)|128)
        call(out,0x8d)
    assert ["".join(r[:7]) for r in screen[:10]]==[f"{i} TITLE" for i in range(10)]
    for i in range(20):call(out,0x8d)
    assert scrolls==0
    if not launcher:
        call(out,0x8c)
        for _ in range(79):call(out,0xc1)
        call(out,0xc2)
        assert screen[0][:79]==["A"]*79 and screen[1][0]=="B" and scrolls==0
        call(out,0x8c);call(syms["native_hex"],0xab)
        assert "".join(screen[0][:2])=="AB"
    mem[0xbf98]=0
    call(out,0xcf)
    print("PASS native cursor/line/page and Videx passthrough",hex(origin))
def patch(name,old,tmp):
    spec=MANIFEST[name]
    assert sha(old)==spec["sha"],name+" unexpected input"
    base=spec["origin"]
    assert (0x800+len(old)-0x64 if name=="A2MEDIA.SYSTEM" else 0x2000+len(old))==base
    data,labels=assemble(name,spec,tmp)
    test_shim(data,labels,base,name=="A2MEDIA.SYSTEM")
    new=bytearray(old)
    for off,which in spec["changes"]:
        if which=="browse":
            assert new[off:off+3]==bytes.fromhex("ad3f2d")
            new[off:off+3]=bytes([0x4c,labels["radio_browse"]&255,labels["radio_browse"]>>8])
        else:
            target=0xfded if which=="out" else 0xfdda
            assert new[off] in (0x20,0x4c) and u16(new,off+1)==target
            addr=labels["native_out" if which=="out" else "native_hex"]
            p16(new,off+1,addr)
    new+=data
    print("PATCH",name,len(old),"->",len(new),"sha256",sha(new))
    return bytes(new)
def replace_sapling(img,name,data):
    _,bitmap,ents,_,dirs=root(img)
    p=ents[name];assert img[p]>>4==2 and len(data)>512
    old=extract(img,p); assert len(data)>=len(old)
    key=u16(img,p+17); ix=key*B
    oldn=(len(old)+B-1)//B; newn=(len(data)+B-1)//B
    assert newn<=256 and u16(img,p+19)==oldn+1
    ptr=[img[ix+i]+256*img[ix+256+i] for i in range(oldn)]
    assert len(set(ptr))==oldn and all(2<=b<N and b not in dirs and not (img[bitmap+b//8]&(0x80>>(b%8))) for b in ptr)
    for b in range(3,N):
        if len(ptr)==newn:break
        if img[bitmap+b//8]&(0x80>>(b%8)):
            assert b not in dirs and not bitmap//B<=b<bitmap//B+4
            img[bitmap+b//8]&=~(0x80>>(b%8))
            i=len(ptr);ptr.append(b);img[ix+i]=b&255;img[ix+256+i]=b>>8
    assert len(ptr)==newn
    for i,b in enumerate(ptr):img[b*B:(b+1)*B]=data[i*B:(i+1)*B].ljust(B,b"\0")
    p16(img,p+19,newn+1);img[p+21:p+24]=len(data).to_bytes(3,"little")
    assert extract(img,p)==data
def main():
    uni,r5,m8,radio,out=map(Path,sys.argv[1:])
    assert out.resolve()!=uni.resolve()
    original=uni.read_bytes()
    assert sha(original)=="db8516b00ae9aa64ad2fb4e3ba03cd64e47a3f4d3c960314c6f9f6590faaeed9"
    img=bytearray(original);_,_,before,_,_=root(img)
    with tempfile.TemporaryDirectory(prefix="a7r2-") as td:
        for name in MANIFEST:
            replace_sapling(img,name,patch(name,extract(original,before[name]),Path(td)))
    r5img=r5.read_bytes();_,_,entries,_,_=root(r5img)
    ntp=extract(r5img,entries["NTPDIAG.SYSTEM"]);mod=m8.read_bytes()
    assert sha(ntp)==R5_HASH and sha(mod)==MOD_HASH
    add(img,"NTPR5.SYSTEM",ntp);add(img,"A2MOD.SYSTEM",mod);add(img,"A2RADIO.SYSTEM",radio.read_bytes())
    _,_,after,_,_=root(img)
    assert img[:1024]==original[:1024]
    for name,p in before.items():
        assert p==after[name]
        if name not in MANIFEST:
            assert img[p:p+39]==original[p:p+39]
            if original[p]>>4 in (1,2) and original[p+16] in (6,255):
                assert read_small(img,p)==read_small(original,p)
        else:
            assert img[p:p+19]==original[p:p+19] and img[p+24:p+39]==original[p+24:p+39]
    assert len(img)==8388608
    out.write_bytes(img)
    for name,p in after.items():
        print(f"{name:15} type={img[p+16]:02X} aux={u16(img,p+31):04X} length={int.from_bytes(img[p+21:p+24],'little')}")
    print("PASS",out.name,len(img),sha(img))
if __name__=="__main__":main()
