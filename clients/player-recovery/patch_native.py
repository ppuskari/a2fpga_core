#!/usr/bin/env python3
"""A7R4-KEYS candidate: hash-pinned native display shims on the exact Universal V1.
The original source for the launcher/NTP/overlay is not available in git.
Audited display and NTP jukebox failure edits; R5 rollback unchanged.
MOD overlay and older R5 rollback are preserved. No blanket binary search.
"""
import json, subprocess, sys, tempfile
from pathlib import Path
from package import root,extract,sha,add,u16,p16,B,N
from merge_universal import read_small
from py65.devices.mpu6502 import MPU
from picker_arrows import patch_ntp_arrows, patch_mod_arrows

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
    if name in ("NTPDIAG.SYSTEM","A2NTP.BIN"):
        # Same native_out register preservation, smaller NTP entry sequence:
        # STA does not affect flags; capture A before TXA/TYA instead of
        # reading the saved A back off the stack. Frees four bytes for R4.
        before="    php\n    pha\n    txa\n    pha\n    tya\n    pha\n    tsx\n    lda $0103,x\n    sta nt_char"
        after="    php\n    sta nt_char\n    pha\n    txa\n    pha\n    tya\n    pha"
        assert src.count(before)==1
        src=src.replace(before,after)
        restart,stop=(0x2180,0x299b) if name=="NTPDIAG.SYSTEM" else (0x20ee,0x2909)
        src+=f"NTP_RESTART = ${restart:04x}\nNTP_STOP_TO_PICKER = ${stop:04x}\n"
        # The compact N handler lives in the unused tail of the original
        # failed-song message, leaving the NTP header boundary unchanged.
        pause=(HERE/"ntp_juke_pause.inc").read_text()
        before="@key:\n    jsr $4901"
        assert pause.count(before)==1
        pause=pause.replace(before,"ntp_pause_key:\n    jsr $4901")
        before="    cmp #$1b\n    bne @key\n    jmp NTP_STOP_TO_PICKER"
        after="    cmp #$1b\n    beq @exit\n    jmp $6608\n@exit:\n    jmp NTP_STOP_TO_PICKER"
        assert pause.count(before)==1
        src+=pause.replace(before,after)
        names.extend(("ntp_juke_pause","ntp_pause_key","ntp_start_result","ntp_cache_retry"))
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
def patch_ntp_pause(name,new,labels):
    site={"NTPDIAG.SYSTEM":0x29aa,"A2NTP.BIN":0x2918}[name]-0x2000
    assert new[site:site+10]==bytes.fromhex("a9f0a265202a654c1a6b")
    # The original retry ceilings are five restages and five copy retries.
    for address,counter in ((0x5466,0x95),(0x6025,0x96)):
        off=address-0x2000
        assert new[off:off+5]==bytes([0xad,counter,0x65,0xc9,5])
    old=b"SKIP FAILED SONG. CHECK FTP GUARD.\r\0"
    msg=b"ENTER RETRY N NEXT ESC\r\0"
    off=0x65f0-0x2000
    assert new[off:off+len(old)]==old and len(msg)==24
    assert new[0x6b1a-0x2000:0x6b2f-0x2000]==bytes.fromhex("ad8e65f00dee8965ad8965c90c900320e06a4c0d68")
    key=labels["ntp_pause_key"]
    # AND #$DF / CMP #'N' / BNE loopjump / JMP existing juke advance /
    # JMP original pause key reader. No automatic skip on repeated errors.
    next_code=bytes([0x29,0xdf,0xc9,0x4e,0xd0,0x03,0x4c,0x1a,0x6b,0x4c,key&255,key>>8])
    assert len(msg)+len(next_code)==len(old) and 0x65f0+len(msg)==0x6608
    new[off:off+len(old)]=msg+next_code
    addr=labels["ntp_juke_pause"]
    new[site:site+7]=bytes([0xa9,0xf0,0xa2,0x65,0x4c,addr&255,addr>>8])
    off=0x5fce-0x2000
    assert new[off:off+4]==bytes.fromhex("c900d008")
    addr=labels["ntp_start_result"]
    new[off:off+4]=bytes([0x4c,addr&255,addr>>8,0xea])
    # Both initial and subsequent demand pattern lookups get bounded retries.
    sites=(0x246e,0x27dc) if name=="NTPDIAG.SYSTEM" else (0x23dc,0x274a)
    for site in sites:
        off=site-0x2000
        assert new[off:off+5]==bytes.fromhex("20584f9003")
        p16(new,off+1,labels["ntp_cache_retry"])
    # A failed speculative 128-byte prefetch must never publish a cache tag
    # or latch a fatal playback fault. Invalidate the pending prefetch instead.
    # The original code increments $596d and publishes the tag only on success.
    off=0x58a4-0x2000
    assert new[off-5:off+5]==bytes.fromhex("20c6589005a9018d2164")
    assert new[0x5877-0x2000:0x5880-0x2000]==bytes.fromhex("8e6c59a9ff9d7c59a9")
    new[off:off+5]=bytes.fromhex("a9ff8d6b59")
def test_ntp_pause(name,new):
    site={"NTPDIAG.SYSTEM":0x29aa,"A2NTP.BIN":0x2918}[name]
    restart,stop=(0x2180,0x299b) if name=="NTPDIAG.SYSTEM" else (0x20ee,0x2909)
    assert new[restart-0x2000:restart-0x2000+8]==bytes.fromhex("a9008d95658d9665")
    assert new[stop-0x2000:stop-0x2000+5]==bytes.fromhex("a9008d8e65")
    for success,keys in ((False,[0x0d]),(False,[0x1b]),(False,[0x41,0x0d]),(False,[0x4e]),(False,[0x6e]),(True,[])):
        mem=[0]*65536
        mem[0x2000:0x2000+len(new)]=new
        mem[0x658e]=1;mem[0x6589]=4;mem[0x6592]=int(success)
        m=MPU(memory=mem);m.pc=site-10;m.sp=0xff
        printed=[];key_iter=iter(keys)
        for _ in range(100):
            if m.pc in (0x680d,restart):break
            if m.pc==0x652a:
                printed.append(m.a+256*m.x)
                m.pc=(m.stPopWord()+1)&0xffff
            elif m.pc==0x4901:
                m.a=next(key_iter);m.pc=(m.stPopWord()+1)&0xffff
            else:m.step()
        else:raise AssertionError("NTP recovery never returned")
        if success:
            assert m.pc==0x680d and mem[0x658e]==1 and mem[0x6589]==5 and not printed
        elif keys[-1] in (0x4e,0x6e):
            assert m.pc==0x680d and mem[0x658e]==1 and mem[0x6589]==5
            assert printed==[0x65f0]
        elif keys[-1]==0x0d:
            assert m.pc==restart and mem[0x658e]==1 and mem[0x6589]==4
            assert printed==[0x65f0]
        else:
            assert m.pc==0x680d and mem[0x658e]==0 and mem[0x6589]==4
        assert m.sp==0xff
    print("PASS NTP paused retry retains jukebox; N advances; escape exits; success advances",name)
    for result,attempt,expected in ((0xf0,0,1),(0xf0,4,1),(0xf0,5,0),(0xf1,0,0),(0,0,0)):
        mem=[0]*65536;mem[0x2000:0x2000+len(new)]=new
        mem[0x6595]=attempt
        m=MPU(memory=mem);m.pc=0x5fce;m.sp=0xff;m.a=result;m.stPushWord(0x1ffe)
        for _ in range(50):
            if m.pc in (0x1fff,0x5fd2):break
            m.step()
        else:raise AssertionError("NTP start result failed to return")
        assert mem[0x6594]==expected
        assert m.pc==(0x5fd2 if result==0 else 0x1fff)
        if result:assert m.p&1 and m.sp==0xff
    print("PASS NTP busy respects same-song retry ceiling",name)
def test_runtime_cache(name,new):
    sites=(0x246e,0x27dc) if name=="NTPDIAG.SYSTEM" else (0x23dc,0x274a)
    for site in sites:
        for fail in (0,1,5,6):
            mem=[0]*65536;mem[0x2000:0x2000+len(new)]=new
            m=MPU(memory=mem);m.pc=site;m.sp=0xff
            attempts=0
            for _ in range(200):
                if m.pc==site+3:break
                if m.pc==0x4f58:
                    attempts+=1
                    m.p=(m.p|1) if attempts<=fail else (m.p&0xfe)
                    m.pc=(m.stPopWord()+1)&0xffff
                else:m.step()
            else:raise AssertionError("demand cache retry never returned")
            assert attempts==min(fail+1,6) and bool(m.p&1)==(fail==6)
            assert m.sp==0xff
    # Test the actual prefetch caller and its register save/restore and error exit.
    for failed,prior_fault in ((False,False),(True,False),(True,True)):
        mem=[0]*65536;mem[0x2000:0x2000+len(new)]=new
        mem[0x596b]=0x42;mem[0x6421]=int(prior_fault)
        m=MPU(memory=mem);m.pc=0x588b;m.sp=0xff;m.x=0x33;m.y=0x44
        m.stPushWord(0x1ffe)
        for _ in range(100):
            if m.pc==0x1fff:break
            if m.pc==0x58c6:
                m.p=(m.p|1) if failed else (m.p&0xfe)
                m.pc=(m.stPopWord()+1)&0xffff
            else:m.step()
        else:raise AssertionError("prefetch caller failed to return")
        assert mem[0x596b]==(0xff if failed else 0x42)
        assert mem[0x6421]==int(prior_fault) and bool(m.p&1)==prior_fault
        assert (m.x,m.y,m.sp)==(0x33,0x44,0xff)
    print("PASS NTP demand retries and nonfatal prefetch miss",name)
def patch_ntp_play_ui(name,new,labels,tmp):
    # Exact assembly input and both sites are pinned by the original SHA.
    # Reuse ONLY the old playback message storage: new title, then a short
    # ca65 routine. No extension into $6e00 (NTP header) or playback tables.
    play_site,play_text=(0x2476,0x2daa) if name=="NTPDIAG.SYSTEM" else (0x23e4,0x2d0b)
    old=b"PLAYING. ESC/S STOP, N NEXT (JUKE).\r\0"
    title=b"NOW PLAYING 0CH\r\0"
    start=play_text+len(title)
    off=play_text-0x2000
    assert new[off:off+len(old)]==old
    assert new[0x6714-0x2000:0x671f-0x2000]==b"\rLOADING /\0"
    # Header byte +5 is explicitly validated as 4 or 8 by the native parser.
    assert new[0x4a15-0x2000:0x4a23-0x2000]==bytes.fromhex("ad056ec904f007c908f0034c1a4b")
    assert new[play_site-0x2000:play_site-0x2000+7]==bytes([0xa9,play_text&255,0xa2,play_text>>8,0x20,0x2a,0x65])
    # Verified common NTP routines: $652a prints ASCIIZ A/X; $6bea
    # emits the length-prefixed selected path at $4fcf and a newline.
    assert new[0x652a-0x2000:0x6535-0x2000]==bytes.fromhex("8d33658e3465a200bdffff")
    assert new[0x6bea-0x2000:0x6bf5-0x2000]==bytes.fromhex("a9008d9165ae9165eccf4f")
    src=tmp/"play-ui.s"; obj=tmp/"play-ui.o"; out=tmp/"play-ui.bin"; cfg=tmp/"play-ui.cfg"
    src.write_text(f""".setcpu "6502"
.segment "CODE"
    jsr ${labels["native_out"]:04x}
    lda $6e05
    ora #$30
    sta ${play_text+12:04x}
    lda #${play_text&255:02x}
    jsr $652a
    jmp $6bea
""")
    cfg.write_text(f"MEMORY {{ RAM: start=${start:04X}, size=${len(old)-len(title):04X}, file=%O; }}\nSEGMENTS {{ CODE: load=RAM, type=ro; }}\n")
    subprocess.run(["ca65",str(src),"-o",str(obj)],check=True)
    subprocess.run(["ld65","-C",str(cfg),str(obj),"-o",str(out)],check=True)
    code=out.read_bytes()
    assert len(title)+len(code)<=len(old)
    new[off:off+len(old)]=(title+code).ljust(len(old),b"\0")
    # Start each stage/re-stage with a clean, bounded screen; after a
    # successful load replace it with the stable title + actual song path.
    # Existing keyboard handlers, timing and path buffer are unchanged.
    new[0x6714-0x2000]=0x0c
    off=play_site-0x2000
    new[off:off+7]=bytes([0xa2,play_text>>8,0xa9,0x8c,0x20,start&255,start>>8])
    return play_site

def test_ntp_play_ui(name,new,site):
    for native in (False,True):
        for channels in (4,8):
            mem=[0]*65536
            mem[0x2000:0x2000+len(new)]=new
            mem[0xbf98]=0x80 if native else 0
            mem[0x6e05]=channels
            song=b"Music/NTPMUSIC/1993.ntp"
            mem[0x4fcf]=len(song)
            mem[0x4fd0:0x4fd0+len(song)]=song
            m=MPU(memory=mem);m.pc=site;m.sp=0xff
            printed=[]
            for _ in range(20000):
                if m.pc==site+7:break
                if m.pc==0xfded:
                    printed.append(m.a&127)
                    # Real firmware can change index registers.
                    m.x=0x55;m.y=0xaa
                    m.pc=(m.stPopWord()+1)&0xffff
                else:m.step()
            else:raise AssertionError("NTP play UI failed to return")
            assert m.sp==0xff and printed[0]==12
            plain=bytes(x for x in printed if 32<=x<127)
            assert plain==f"NOW PLAYING {channels}CH".encode()+song,plain
            assert bytes(mem[0x4fd0:0x4fd0+len(song)])==song
    print("PASS NTP fixed Now Playing title and actual 4/8 channels",name)

def test_ntp_large_catalog(name,new):
    # Execute the ORIGINAL 16-bit 12-entry page advance and seek argument
    # generation, including index carry through 255, for a 500-entry folder.
    mem=[0]*65536;mem[0x2000:0x2000+len(new)]=new
    m=MPU(memory=mem)
    def call(pc,until=0x1fff):
        m.pc=pc;m.sp=0xff;m.stPushWord(0x1ffe)
        for _ in range(100):
            if m.pc==until:return
            m.step()
        raise AssertionError("NTP page helper did not return")
    for page in range(1,42):
        call(0x6ae0)
        assert mem[0x6587]+256*mem[0x6588]==page*12
    assert mem[0x6587]+256*mem[0x6588]==492
    # The original seek sends the two low/high bytes to the mailbox.
    mem[0xc0b3]=2
    m.pc=0x67e0;m.sp=0xff;m.stPushWord(0x1ffe)
    commands=[];args=[]
    for _ in range(100):
        if m.pc==0x1fff:break
        if m.pc==0x6136:
            commands.append(m.a);m.a=0;m.p&=0xfe
            m.pc=(m.stPopWord()+1)&0xffff
        else:
            if m.pc in (0x67f5,0x6802):args.append(m.a)
            m.step()
    else:raise AssertionError("NTP seek helper did not return")
    assert commands==[0x21,0x2b] and args==[0xec,1]
    # Back one page crosses the same 16-bit boundary in reverse.
    for page in range(40,0,-1):
        call(0x6aae,0x680d)
        assert mem[0x6587]+256*mem[0x6588]==page*12
    print("PASS NTP original 16-bit paging to entry 492 and back",name)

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
    if name in ("NTPDIAG.SYSTEM","A2NTP.BIN"):
        patch_ntp_pause(name,new,labels)
        patch_ntp_arrows(name,new)
        play_site=patch_ntp_play_ui(name,new,labels,tmp)
    new+=data
    if name in ("NTPDIAG.SYSTEM","A2NTP.BIN"):
        test_ntp_pause(name,new)
        test_runtime_cache(name,new)
        test_ntp_play_ui(name,new,play_site)
        test_ntp_large_catalog(name,new)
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
    with tempfile.TemporaryDirectory(prefix="a7r4-") as td:
        for name in MANIFEST:
            replace_sapling(img,name,patch(name,extract(original,before[name]),Path(td)))
    replace_sapling(img,"A2MOD.BIN",patch_mod_arrows("A2MOD.BIN",extract(original,before["A2MOD.BIN"])))
    r5img=r5.read_bytes();_,_,entries,_,_=root(r5img)
    ntp=extract(r5img,entries["NTPDIAG.SYSTEM"]);mod=m8.read_bytes()
    assert sha(ntp)==R5_HASH and sha(mod)==MOD_HASH
    add(img,"NTPR5.SYSTEM",ntp);add(img,"A2MOD.SYSTEM",patch_mod_arrows("A2MOD.SYSTEM",mod));add(img,"A2RADIO.SYSTEM",radio.read_bytes())
    _,_,after,_,_=root(img)
    assert img[:1024]==original[:1024]
    for name,p in before.items():
        assert p==after[name]
        if name not in MANIFEST and name!="A2MOD.BIN":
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
