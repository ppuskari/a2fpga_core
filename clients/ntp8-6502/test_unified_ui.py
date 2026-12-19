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
        for _ in range(300000):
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

if __name__=='__main__':
    folder=Path(sys.argv[1])
    for name in ('NTPDIAG.SYSTEM','A2NTP.BIN'):
        print(name)
        verify((folder/name).read_bytes(),labels(folder/(name.split('.')[0]+'.lbl')))
