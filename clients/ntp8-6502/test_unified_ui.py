#!/usr/bin/env python3
"""Run the linked NMOS code, including the real COUT shim, on modeled 80-col firmware."""
from pathlib import Path
import sys
from py65.devices.mpu6502 import MPU

def labels(file):
    return {parts[2].lstrip('.'):int(parts[1],16)
            for line in file.read_text().splitlines()
            if (parts:=line.split()) and parts[0]=='al'}

class Machine:
    def __init__(self,binary,syms,native):
        self.syms=syms; self.mem=[0]*65536
        self.mem[0x2000:0x2000+len(binary)]=binary
        self.mem[0xbf98]=0x80 if native else 0
        self.cpu=MPU(memory=self.mem)
        self.screen=[[' ']*80 for _ in range(24)]
        self.row=self.col=self.scrolls=0
    def byte(self,name,value): self.mem[self.syms[name]]=value
    def pstr(self,name,s):
        a=self.syms[name]; data=s.encode('ascii')
        self.mem[a:a+len(data)+1]=bytes([len(data)])+data
    def emit(self,c):
        c&=0x7f
        if c==12:
            self.screen=[[' ']*80 for _ in range(24)]; self.row=self.col=0
        elif c==25:self.row=self.col=0
        elif c==10:self.row+=1
        elif c==13:self.row+=1;self.col=0
        elif c==8:self.col=max(0,self.col-1)
        elif c>=32:
            self.screen[self.row][self.col]=chr(c);self.col+=1
            if self.col==80:self.col=0;self.row+=1
        if self.row>=24:
            self.scrolls+=1;self.row=23
    def run(self,name,stop=None,hook=None):
        m=self.cpu;m.sp=0xff;m.pc=self.syms[name]
        m.stPushWord(0x1ffe)
        target=0x1fff if stop is None else self.syms[stop]
        for _ in range(3000000):
            if m.pc==target:return
            if m.pc==0xfded:
                self.emit(m.a)
                m.x=0x55;m.y=0xaa
                m.pc=(m.stPopWord()+1)&65535
            elif hook and hook(m):pass
            else:m.step()
        raise AssertionError(('routine did not return',name,hex(m.pc)))
    def line(self,i):return ''.join(self.screen[i]).rstrip()

def verify(binary,syms):
    for native in (True,False):
        m=Machine(binary,syms,native)
        m.pstr('browser_dir','MUSIC/NTPMUSIC/13')
        m.byte('browser_count',12);m.byte('browser_sel',11)
        for i in range(12):
            name=('LONG-'+str(i)+'-'+'X'*105) if i==2 else f'SONG{i:03}.NTP'
            addr=0x7000+i*128
            m.mem[addr:addr+len(name)+2]=bytes([int(i==0)])+name.encode()+b'\0'
        m.run('browser_draw','browser_keys')
        assert m.line(0)=='A2MEDIA UNIVERSAL / NTP'
        assert m.line(1)=='-'*76
        assert m.line(2)=='FOLDER: /MUSIC/NTPMUSIC/13'
        assert m.line(3)=='-'*76
        assert m.line(4)=='  SONG000.NTP/'
        assert m.line(15)=='> SONG011.NTP'
        assert m.line(16)=='-'*76
        assert m.scrolls==0
        m.byte('browser_count',2);m.byte('browser_sel',1)
        m.run('browser_draw','browser_keys')
        assert m.line(5)=='> SONG001.NTP' and not m.line(6)
        assert m.line(16)=='-'*76 and m.scrolls==0
        m.byte('browser_count',0)
        m.run('browser_draw','browser_keys')
        assert '(EMPTY)' in m.line(4) and m.line(16)=='-'*76 and m.scrolls==0
        for tracks,path in ((4,'MUSIC/NTPMUSIC/13/SONG000.NTP'),(8,'X'*64)):
            m.pstr('path',path); m.mem[0x6e05]=tracks
            m.byte('browser_juke',1)
            m.run('ui_play')
            assert m.line(0)=='A2MEDIA UNIVERSAL / NTP'
            assert m.line(2)==f'NOW PLAYING: {tracks}CH'
            assert m.line(3)=='/'+path and m.line(4)=='-'*76
            assert 'N NEXT' in m.line(5)
            assert 'JUKE' in m.line(6)
            assert m.scrolls==0
        print('PASS 80-col', 'native' if native else 'Videx', '12/2/0 entries, long names, two song transitions, 4/8 channels')
    for fails in (0,1,5,6):
        m=Machine(binary,syms,True);n=0
        def retry(cpu):
            nonlocal n
            if cpu.pc!=syms['select_pattern']:return False
            n+=1;cpu.p=(cpu.p|1) if n<=fails else (cpu.p&0xfe)
            cpu.pc=(cpu.stPopWord()+1)&65535;return True
        m.run('select_pattern_retry',hook=retry)
        assert n==min(fails+1,6) and bool(m.cpu.p&1)==(fails==6)
    print('PASS six-attempt demand retry ceiling')
    for fail,prior in ((False,False),(True,False),(True,True)):
        m=Machine(binary,syms,True);m.byte('pf_target',42);m.byte('stream_fault',int(prior))
        def slice_(cpu):
            if cpu.pc!=syms['pf_slice']:return False
            cpu.p=(cpu.p|1) if fail else (cpu.p&0xfe)
            cpu.pc=(cpu.stPopWord()+1)&65535;return True
        m.run('pf_idle',hook=slice_)
        assert m.mem[syms['pf_target']]==(255 if fail else 42)
        assert m.mem[syms['stream_fault']]==prior and bool(m.cpu.p&1)==prior
    print('PASS speculative failures do not terminate playback')
    # Exercise the actual keyboard code, then the post-cleanup dispatch.
    # No second key is available to mask an accidental trip into pause_key.
    def player(juke=1,sel=3):
        m=Machine(binary,syms,True)
        m.byte('browser_juke',juke)
        m.byte('browser_sel',sel)
        return m
    def read(m,name):return m.mem[syms[name]]
    for juke in (1,2):
        for keycode in (0xce,0xee):
            m=player(juke)
            m.mem[0xc000]=keycode
            m.run('wait_one_tick')
            assert m.cpu.p&1 and read(m,'play_finished')==1
            assert read(m,'song_cancelled')==0
            m.mem[0xc000]=0 # Model keyboard strobe clearing the consumed key.
            m.run('no_copy_retry','browser_fetch')
            assert read(m,'browser_sel')==4 and read(m,'browser_juke')==juke
        m=player(juke,11)
        m.run('song_finished','stop')
        assert read(m,'play_finished')==1
        m.run('no_copy_retry','browser_fetch')
        assert read(m,'browser_sel')==0 and read(m,'browser_page')==12
        assert read(m,'browser_juke')==juke
    # S and ESC stop the jukebox and leave the selected track unchanged.
    for keycode in (0xd3,0xf3,0x9b):
        m=player()
        m.mem[0xc000]=keycode
        m.run('wait_one_tick')
        assert m.cpu.p&1 and read(m,'song_cancelled')==1
        m.mem[0xc000]=0
        m.run('no_copy_retry','browser_fetch')
        assert read(m,'browser_juke')==0 and read(m,'browser_sel')==3
    # A single-song finish and an unsafe cleanup must not advance.
    for juke,timeout in ((0,0),(1,1)):
        m=player(juke)
        m.byte('cleanup_timeout',timeout)
        m.byte('play_finished',1)
        m.run('no_copy_retry','browser_fetch')
        assert read(m,'browser_juke')==0 and read(m,'browser_sel')==3
    # Genuine errors still require explicit retry/skip/exit.
    for keycode,target,juke,sel in ((0x8d,'play_selected',1,3),
                                    (0xce,'browser_fetch',1,4),
                                    (0xee,'browser_fetch',1,4),
                                    (0x9b,'browser_fetch',0,3)):
        m=player()
        m.mem[0xc000]=keycode
        m.run('no_copy_retry',target)
        assert read(m,'browser_juke')==juke and read(m,'browser_sel')==sel
        assert 'JUKE PAUSED' in m.line(0)
    print('PASS NTP single-key next, natural finish/page transition, stop, cleanup failure, error retry/skip/exit')

# Derived from the supplied header metadata (not music, names, or samples).
# The tracks, instrument descriptors and pattern/order counts are real.
HEADER_CASES = [
    ("1_minute_dead_waltz", 4, 6, 15, "010000000001000002010003",
     "00fe16000000000200004000002d"),
    ("alf2", 4, 16, 25, "010000003082000001013284",
     "000a000000000002000000002f00000a000000000002000000003400000a00000000000200000000350009425d00923500b0260026000000000012000000000200003a00a02d004210000000000200004000c02d00ea020000000002000040002c12000a00000000000200000000360000562b0000000002000027000036008c1f000000000200003000802d08fc2c000000000200003100000000b22b000000000200002b00403608fc370000000002000040000000086a300000000002000040000000000a000000000002000000003700"),
    ("astro2", 4, 25, 36, "013a80003e82003c84015286",
     "09c236009625002c100040000000001009000000000200004000d024040002000000000200004000540900f4010000000002000040005609001604000000000200004000781b0062030000000002000040001c1209582e00260100322c0035000000024a1000c40f001c01004000602d03240100c40f001c01004000720900140f000000000200004000a024009410000000000200004000802d00ba11000000000200004000402d02e30000840000621b002b005f00036a1b00840000621b002b00002d09a22100f40000ae1f002b000000090a28009424007e00003b00000002f20000c000009219002b007100039a1900c000009219002b00202d09d41f00040100d01d002b000000084e1300000000020000400000000890100000000002000040000000082a04000000000200004000000008020e000000000200004000000008082d0000000002000030000000005406000000000200004000581b09a42d009a11000a1b004000000008901c000000000200003300000008348700000000020000400000000946650002000044640040000000002a0e000000000200004000b02408081e0000000002000020000000081e48000000000200004000000000060b000000000200004000c024005e08000000000200004000e024"),
    ("barblues", 4, 35, 36, "010080000002000003010084",
     "008c1f000000000200004000402d00662d000000000200002a000036003a06000000000200002900301b003406000000000200004000381b004e15000000000200002d00602d02260400e403000c05004000801b03140500e403000c05004000781b"),
    ("bass_ic_blues", 4, 22, 26, "010000000001002a82015884",
     "084083000000000200002d00000002a103007c03000e0b003d002c1203160b007c03000e0b003d007024003c08000000000200004000902400ae08000000000200004000a02400ac0c0000000002000040006024007816000000000200004000402d00c20e000000000200004000302400900b00000000020000150080240036290000000002000040000036"),
    ("bassic", 4, 22, 26, "010000000001002a82015884",
     "084083000000000200002d00000002a103007c03000e0b003d002c1203160b007c03000e0b003d007024003c08000000000200004000902400ae08000000000200004000a02400ac0c0000000002000040006024007816000000000200004000402d00c20e000000000200004000302400900b00000000020000150080240036290000000002000040000036"),
    ("dontsay", 4, 26, 26, "010000000001000082010084",
     "02710300e20200201e0026003c1203281e00e20200201e002600002d02900000580000f8110026001f0003001200580000f811002600802d005810000000000200004000a02d00f40f000000000200004000c02400dc12000000000200002c00602d003416000000000200004000402d00081a000000000200004000202d00cc0b000000000200004000e024022b0a000c0a00e20f003500f02403ea0f000c0a00e20f003500d024"),
    ("entertainer", 4, 19, 19, "010000000001000002010003",
     "00e040000000000200004000003f0074200000000002000040008036"),
    ("fairy", 4, 17, 23, "010000000001000002010003",
     "00d426000000000200004000003600e8090000000002000040003024"),
    ("ska-ville_u_k_", 4, 22, 29, "010080003682000004010005",
     "08d467000000000200004000000002c9260060260002350040004036030a35006026000235004000003600c61a000000000200004000c02d00fc1b000000000200004000802d00801b000000000200004000a02d00dc18000000000200004000e02d"),
    ("SKA", 4, 22, 29, "010080003682000004010005",
     "08d467000000000200004000000002c9260060260002350040004036030a35006026000235004000003600c61a000000000200004000c02d00fc1b000000000200004000802d00801b000000000200004000a02d00dc18000000000200004000e02d"),
    ("stahnd", 4, 6, 6, "010000000001000002010003",
     "040008000000000200004000281b00cc22000000000200001e00003600b004000000000200004000301b007219000000000200004000402d"),
    ("the_end", 4, 21, 6, "010000000001001c82010084",
     "001416000000000200003000002d09c68900ec8400da03004000000002170200f601002e00002400181203d40100f601002e000024001e09"),
]

def test_loader(binary,syms):
    def mk(version,ch,np,no,tracks,records,pattern=None):
        # Name fields and all pattern/sample payloads are synthetic.
        hdr=b'nfc!'+bytes((version,ch,len(records),np,no))
        if version==2:hdr+=b'\0'
        hdr+=tracks
        for r in records:
            hdr+=r
            if version==2:hdr+=b'\0'
        hdr+=bytes(no)
        p=bytearray(np*ch*256)
        if pattern is not None:p[0:4]=bytes(pattern)
        result=hdr+bytes(p)
        for r in records:
            length=int.from_bytes(r[1:(4 if version else 3)],'little')
            result+=bytes([128])*length
        return result
    def trial(data,expected,rule=None,meta=None,existing=None):
        m=existing or Machine(binary,syms,True)
        def get(name,n):return int.from_bytes(bytes(m.mem[syms[name]:syms[name]+n]),'little')
        def put(name,num,n):
            a=syms[name];m.mem[a:a+n]=num.to_bytes(n,'little')
        def hook(cpu):
            if cpu.pc==syms['direct_open']:
                put('eof_size',len(data),3)
            elif cpu.pc==syms['read_exact']:
                pos=get('file_pos',3);n=get('request',2);dest=get('read_addr',2)
                if pos+n>len(data):
                    cpu.p|=1
                    cpu.pc=(cpu.stPopWord()+1)&65535
                    return True
                m.mem[dest:dest+n]=data[pos:pos+n]
                put('file_pos',pos+n,3)
            elif cpu.pc not in (syms['direct_seek'],syms['phase_marker'],syms['validate_sample_stream']):
                return False
            cpu.p&=0xfe
            cpu.pc=(cpu.stPopWord()+1)&65535
            return True
        # Current FPGA exposes 8 descriptor capability and retarget support.
        m.byte('slot_offset',0x40)
        m.mem[0xc0c9]=0x84
        m.mem[0xc0cd]=0xd1
        m.run('reset_song')
        m.run('load_song',hook=hook)
        assert (not bool(m.cpu.p&1))==expected, (expected,get('fmt_rule',1),hex(m.cpu.pc))
        if rule is not None:assert get('fmt_rule',1)==rule,(rule,get('fmt_rule',1))
        if meta:
            pair,kinds=meta
            assert m.mem[syms['track_pair']:syms['track_pair']+len(pair)]==pair
            assert m.mem[syms['inst_kind']+1:syms['inst_kind']+1+len(kinds)]==kinds
        return m
    for name,ch,np,no,trackhex,recordhex in HEADER_CASES:
        tracks=bytes.fromhex(trackhex)
        blob=bytes.fromhex(recordhex)
        records=[blob[i:i+14] for i in range(0,len(blob),14)]
        pair=[int(bool(tracks[i*3+2]&128)) for i in range(ch)]
        kinds=[r[0] for r in records]
        # Use the last directly playable instrument so 34 is exercised in
        # Astro2. Use a paired track for a swap/stream instrument.
        i=next(i for i in range(len(records),0,-1) if kinds[i-1] not in (3,7))
        if kinds[i-1] in (1,2,6,8,9) and not pair[0]:
            pattern=None
        else:pattern=(25,i,0,0)
        data=mk(2,ch,np,no,tracks,records,pattern)
        trial(data,True,6,(pair,kinds))
        print('PASS reproduced NTP header',name,'instruments',len(records),'source maps',list(tracks[2::3]))
    # 8 channels + 34 records has the absolute maximum one-page header.
    r=bytes((8,10,0,0,0,0,0,2,0,0,64,0,0,0))
    r0=bytes((4,0,1,64,0,0,0))
    t8=bytes(n for i in range(8) for n in (i&1,0,128+2*i))
    t4=bytes(n for i in range(4) for n in (i&1,0,128+2*i))
    full=mk(2,8,9,255,t8,[r]*34,(25,34,0,0))
    used=trial(full,True,6,([1]*8,[8]*34))
    trial(mk(2,4,1,1,t4,[r]*35),False,1)
    # Invalid original maps must not be silently normalized.
    for bad in (bytes((0,0,128,1,0,1,0,0,4,1,0,6)),
                bytes((0,0,129,1,0,2,0,0,4,1,0,6)),
                bytes((0,0,32,1,0,2,0,0,4,1,0,6))):
        trial(mk(2,4,1,1,bad,[r0[:1]+bytes((0,1,0,0,0,0,0,0,64,0,0,0))]),False,2)
    # Confirm a small v0/v1 load after the 34-instrument load clears the new
    # stream length entries and preserves original format compatibility.
    trial(mk(0,4,1,1,bytes((1,0,0,1)),[r0],(25,1,0,0)),True,6,existing=used)
    assert used.mem[syms['stream_len_hi']+34]==0
    r1=bytes((4,0,1,0,0,0,0,0,0,0,64,0,0,0))
    trial(mk(1,4,1,1,bytes((1,0,0,0,0,0,1,0)),[r1],(25,1,0,0)),True,6)
    print('PASS max normalized header, 34-instrument playback references, v0/v1 and malformed mapping rejection')

if __name__=='__main__':
    folder=Path(sys.argv[1])
    for name in ('NTPDIAG.SYSTEM','A2NTP.BIN'):
        print(name)
        binary=(folder/name).read_bytes()
        syms=labels(folder/(name.split('.')[0]+'.lbl'))
        verify(binary,syms)
        test_loader(binary,syms)
