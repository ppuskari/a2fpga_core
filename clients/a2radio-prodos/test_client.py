"""Exercise assembled A2RADIO on a simulated NMOS CPU and mailbox."""
from collections import deque
from pathlib import Path
import struct
import re
import sys
from py65.devices.mpu6502 import MPU
HEADER=Path(__file__).resolve().parents[2] / 'boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/media_mailbox.h'
ABI={name:int(value,16) for name,value in re.findall(r'^#define\s+(MEDIA_CMD_\w+)\s+0x([0-9a-fA-F]+)u',HEADER.read_text(),re.M)}
CAPS=ABI['MEDIA_CMD_M2_CAPS']
ARM=ABI['MEDIA_CMD_M2_ARM']
assert CAPS==0x20 and ARM==0x21
class Memory:
    def __init__(self, keys, slot, files):
        self.base=0xc080+16*slot
        self.files=files;self.opened=None
        self.armed=False
        self.ram=bytearray(65536)
        self.ram[0xbf98]=0x80
        self.keys=deque(keys.encode("ascii"))
        self.seq=0;self.rc=0;self.inp=bytearray();self.reply=deque()
        self.commands=[];self.requests=[];self.selected=1;self.active=0
        self.pending=None;self.busy=0;self.live_queries=set()
    def __getitem__(self,a):
        if a==0xc000:return self.keys[0]|128 if self.keys else 0
        if a==0xc010:
            if self.keys:self.keys.popleft()
            return 0
        if self.base<=a<=self.base+15:
            n=a-self.base
            if n==3:return 3|(128 if self.reply else 0)
            if n==5:return self.reply.popleft() if self.reply else 0
            if n in (10,11):return self.seq
            if n==12:return self.rc
            return {0:77,1:66,2:1,15:165}.get(n,0)
        return self.ram[a]
    def __setitem__(self,a,v):
        if a==self.base+5:
            if self.armed:self.inp.append(v)
            return
        if a==self.base+4:
            self.seq=(self.seq+1)&255;self.rc=0;self.commands.append(v)
            if v==0x50:self.rc=0x5b
            elif v==CAPS:self.rc=2
            elif v==ARM:self.inp.clear();self.reply.clear();self.armed=True
            elif v==0x51:
                if not self.armed or not self.inp:self.rc=0xe4;return
                self.armed=False
                op=self.inp[0];p=bytes(self.inp[1:]);self.requests.append((op,p));self.busy=2
                if op==0x24:self.pending=struct.pack("!BBBBHH32s",1,1,167,3,48722,48723,b"GATEWAY".ljust(32))
                elif op in (0x25,0x2b):
                    if op==0x25:
                        off=int.from_bytes(p[:2],"big");all_ids=list(range(1,14));ids=all_ids[off:off+3];total=len(all_ids)
                        if p[2:]==b"@N:":
                            self.pending=struct.pack("!HHB",0,1,1)+struct.pack("!IH40s20s",self.active,0,b"NEW ORDER - BLUE MONDAY".ljust(40),b"".ljust(20));return
                        if p[2:].startswith((b"@B:",b"@I:")) and p[2:] not in self.live_queries:
                            self.live_queries.add(p[2:]);self.pending=struct.pack("!HHB",off,65535,0);return
                    else:
                        off=0;ids=list(struct.unpack("!"+"I"*(len(p)//4),p));total=len(ids)
                    self.pending=struct.pack("!HHB",off,total,len(ids))+b"".join(
                        struct.pack("!IH40s20s",i,128,f"STATION {i}".encode().ljust(40),b"JAZZ".ljust(20)) for i in ids)
                elif op==0x22:self.selected=int.from_bytes(p,"big");self.pending=p
                elif op==0x23:self.pending=struct.pack("!II",self.selected,self.active)
                else:raise AssertionError(op)
            elif v==0x52:
                if self.busy:self.busy-=1;self.rc=0xf0
                else:self.reply=deque(bytes([len(self.pending)])+self.pending)
            elif v==0x53:
                self.active=self.selected
                pass
            elif v==0x54:self.active=0
            else:raise AssertionError(v)
            return
        self.ram[a]=v
    def mli(self,m):
        ret=m.stPopWord()
        op=self.ram[ret+1]
        pb=int.from_bytes(self.ram[ret+2:ret+4],"little")
        m.pc=(ret+4)&65535
        if op==0x65:return False
        def word(p):return int.from_bytes(self.ram[p:p+2],"little")
        def result(rc):
            m.a=rc;m.p=(m.p|1) if rc else (m.p&~1)
        if op in (0xc0,0xc8):
            p=word(pb+1);name=bytes(self.ram[p+1:p+1+self.ram[p]]).decode()
            assert name=="A2RADIO.PREF"
            if op==0xc0:
                if name in self.files:result(0x47)
                else:self.files[name]=b"";result(0)
            elif name not in self.files:result(0x46)
            else:
                assert word(pb+3)%256==0
                self.opened=name;self.ram[pb+5]=1;result(0)
        elif op in (0xca,0xcb):
            assert self.opened and self.ram[pb+1]==1
            dest,n=word(pb+2),word(pb+4)
            if op==0xca:
                data=self.files[self.opened][:n];self.ram[dest:dest+len(data)]=data
                self.ram[pb+6:pb+8]=len(data).to_bytes(2,"little")
                result(0 if len(data)==n else 0x4c)
            else:
                self.files[self.opened]=bytes(self.ram[dest:dest+n])
                self.ram[pb+6:pb+8]=n.to_bytes(2,"little");result(0)
        elif op==0xcc:self.opened=None;result(0)
        else:raise AssertionError(hex(op))
        return True
def run(binary,slot,keys,files):
    mem=Memory(str(slot)+keys,slot,files)
    mem.ram[0x2000:0x2000+len(binary)]=binary
    m=MPU(memory=mem,pc=0x2000);screen=[]
    for _ in range(2000000):
        if m.pc==0xbf00:
            if not mem.mli(m):break
        elif m.pc in (0xfded,0xc300):
            if m.pc==0xfded:screen.append(chr(m.a&127))
            m.pc=(m.stPopWord()+1)&65535
        else:m.step()
    else:raise AssertionError("application never quit")
    assert not mem.keys,mem.keys
    assert ARM in mem.commands and CAPS not in mem.commands,mem.commands
    assert all(op not in (0x26,0x27,0x28) for op,_ in mem.requests)
    return mem,"".join(screen)
if __name__=="__main__":
    binary=Path(sys.argv[1]).read_bytes()
    for slot in (2,3):
        files={}
        mem,s=run(binary,slot,"G1IFKSJAZZ\rCA1VA1HQ",files)
        assert (0x22,b"\0\0\0\x0a") in mem.requests,mem.requests
        assert (0x25,b"\0\0JAZZ") in mem.requests
        assert 0x53 in mem.commands and 0x54 in mem.commands
        assert "STATION 10" in s and "SELECTED ID: 0000000A ACTIVE ID: 0000000A" in s,s
        assert "NEW ORDER - BLUE MONDAY" in s
        assert (0x25,b"\0\x03") in mem.requests and (0x25,b"\0\x06") in mem.requests and (0x25,b"\0\x09") in mem.requests
        data=files["A2RADIO.PREF"]
        assert len(data)==134 and data[:4]==b"AR3\1" and data[36:38]==b"\1\1",data
        assert data[38:42]==b"\0\0\0\1" and data[86:90]==b"\0\0\0\x0a",data
        mem,s=run(binary,slot,"VD1VHQ",files)
        assert (0x2b,b"\0\0\0\1") in mem.requests and (0x2b,b"\0\0\0\x0a") in mem.requests
        assert files["A2RADIO.PREF"][36:38]==b"\0\1"
        mem,s=run(binary,slot,"BUESJAZZ\rU1CQ",{})
        assert (0x25,b"\0\0@B:") in mem.requests
        assert (0x25,b"\0\0@I:") in mem.requests
        assert (0x25,b"\0\0@I:JAZZ") in mem.requests
        assert "LIVE DIRECTORY FETCHING" in s and "STATION 1" in s
        assert (0x22,b"\0\0\0\1") in mem.requests
        mem,s=run(binary,slot,"9G4F9Q",{})
        assert (0x22,b"\0\0\0\x09") in mem.requests and (0x22,b"\0\0\0\x0d") in mem.requests
        print(f"PASS NMOS slot {slot}: nine visible entries, page boundary selections, title; real ARM, busy polls, local ProDOS profile creation/read/write/reload, stateless lookup, play and stop")
