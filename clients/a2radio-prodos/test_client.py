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
    def __init__(self, keys, slot):
        self.base=0xc080+16*slot
        self.armed=False
        self.ram=bytearray(65536)
        self.ram[0xbf98]=0x80
        self.keys=deque(keys.encode("ascii"))
        self.seq=0;self.rc=0;self.inp=bytearray();self.reply=deque()
        self.commands=[];self.requests=[];self.selected=1;self.active=0
        self.favorites=[];self.history=[];self.pending=None;self.busy=0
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
                if op==0x24:self.pending=struct.pack("!BBBBHH32s",1,1,31,3,48722,48723,b"GATEWAY".ljust(32))
                elif op in (0x25,0x26,0x27):
                    all_ids={0x25:list(range(1,5)),0x26:self.favorites,0x27:self.history}[op]
                    off=int.from_bytes(p[:2],"big");ids=all_ids[off:off+3]
                    self.pending=struct.pack("!HHB",off,len(all_ids),len(ids))+b"".join(
                        struct.pack("!IH40s20s",i,128,f"STATION {i}".encode().ljust(40),b"JAZZ".ljust(20)) for i in ids)
                elif op==0x22:self.selected=int.from_bytes(p,"big");self.pending=p
                elif op==0x23:self.pending=struct.pack("!II",self.selected,self.active)
                elif op==0x28:
                    sid,enabled=struct.unpack("!IB",p)
                    if enabled and sid not in self.favorites:self.favorites.append(sid)
                    if not enabled and sid in self.favorites:self.favorites.remove(sid)
                    self.pending=p
                else:raise AssertionError(op)
            elif v==0x52:
                if self.busy:self.busy-=1;self.rc=0xf0
                else:self.reply=deque(bytes([len(self.pending)])+self.pending)
            elif v==0x53:
                self.active=self.selected
                self.history=[self.selected]+[i for i in self.history if i!=self.selected]
            elif v==0x54:self.active=0
            else:raise AssertionError(v)
            return
        self.ram[a]=v
def run(binary,slot):
    mem=Memory(str(slot)+"G1IFKSJAZZ\rCA1VD1VHQ",slot)
    mem.ram[0x2000:0x2000+len(binary)]=binary
    m=MPU(memory=mem,pc=0x2000);screen=[]
    for _ in range(1000000):
        if m.pc==0xbf00:break
        if m.pc in (0xfded,0xc300):
            if m.pc==0xfded:screen.append(chr(m.a&127))
            m.pc=(m.stPopWord()+1)&65535
        else:m.step()
    else:raise AssertionError("application never quit")
    assert not mem.keys,mem.keys
    assert ARM in mem.commands and CAPS not in mem.commands,mem.commands
    assert (0x22,b"\0\0\0\4") in mem.requests,mem.requests
    assert (0x25,b"\0\0JAZZ") in mem.requests,mem.requests
    assert 0x53 in mem.commands and 0x54 in mem.commands
    assert (0x28,b"\0\0\0\1\1") in mem.requests
    assert (0x28,b"\0\0\0\1\0") in mem.requests
    assert (0x26,b"\0\0") in mem.requests and (0x27,b"\0\0") in mem.requests
    assert mem.favorites==[] and mem.history==[4]
    s="".join(screen)
    assert "STATION 4" in s and "SELECTED ID: 00000004 ACTIVE ID: 00000004" in s,s
    print("PASS NMOS 6502 mailbox: discovery, page navigation, selection, status, search, favorites, history, busy polling, stop, quit")
if __name__=="__main__":
    binary=Path(sys.argv[1]).read_bytes()
    for slot in (2,3):run(binary,slot)
