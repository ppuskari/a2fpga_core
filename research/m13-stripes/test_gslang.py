"""Read GSLANG.SYSTEM back from a test disk and run it under py65."""
import sys
from pathlib import Path
from py65.devices.mpu6502 import MPU


def extract(disk):
    block = 2
    while block:
        directory = disk[512*block:512*(block+1)]
        for i in range(13):
            item = directory[4+i*39:43+i*39]
            if item[1:1+(item[0]&15)] == b'GSLANG.SYSTEM':
                assert item[0]>>4 == 2 and item[16] == 255
                index = 512*int.from_bytes(item[17:19], 'little')
                length = int.from_bytes(item[21:24], 'little')
                result = bytearray()
                for n in range((length+511)//512):
                    b = disk[index+n]+256*disk[index+n+256]
                    result.extend(disk[b*512:(b+1)*512])
                return result[:length]
        block = int.from_bytes(directory[2:4], 'little')
    raise ValueError('test file missing')


class Memory(list):
    def __init__(self):
        super().__init__([0]*65536)
        self.aux = [0]*2048
        self.page = 0
        self[0xfe1f:0xfe21] = [0x18,0x60]  # CLC, RTS
        self[0xc02b] = 0xd8
        self[0xc01f] = 128

    def __getitem__(self, addr):
        if addr == 0xc010:
            list.__setitem__(self,0xc000,self[0xc000] & 127)
        if addr in (0xc054,0xc055):
            self.page = addr&1
        return super().__getitem__(addr)

    def __setitem__(self, addr, value):
        if isinstance(addr,int):
            if 1024 <= addr < 2048 and self.page:
                self.aux[addr] = value
                return
            if addr in (0xc000,0xc001,0xc00c,0xc00d,0xc00e,0xc00f):
                status = {0xc000:0xc018,0xc00c:0xc01f,0xc00e:0xc01e}[addr&~1]
                super().__setitem__(status,128*(addr&1))
                return
        super().__setitem__(addr,value)


if __name__ == '__main__':
    binary = extract(Path(sys.argv[1]).read_bytes())
    m = Memory()
    m[0x2000:0x2000+len(binary)] = binary
    cpu = MPU(memory=m,pc=0x2000)

    def press(key=None):
        if key:
            list.__setitem__(m,0xc000,ord(key)+128)
        for _ in range(20000):
            if cpu.pc == 0xbf00:
                return
            if m[cpu.pc:cpu.pc+3] == [0xad,0,0xc0] and m[0xc000]<128:
                return
            cpu.step()
        raise RuntimeError(hex(cpu.pc))

    press()
    assert m[0xc02b]==0x18 and m[0xc01f]==0 and m[0xc01e]==128
    for bank in (m,m.aux):
        assert bank[0x42c:0x44c] == list(range(64,96))
        assert bank[0x52c:0x54c] == [71]*32
        assert bank[0x60e:0x61a] == [128+x for x in b'#@[\\]^`{|}~G']
    for n in range(8):
        press(str(n))
        assert m[0xc02b] == n*32+0x18
        press(' ')
        assert m[0xc02b] == n*32+0x10
    press('w')
    assert m[0xc01f]==128
    press('M')
    assert m[0xc01e]==0
    m[0xc022], m[0xc034] = 0xb5, 3
    press('R')
    def sample(counter):
        m[0xc02e] = counter
        cpu.step()
        press()
        return m[0xc022], m[0xc034]

    assert sample(0x80) == (0xb1,1)
    assert sample(0x81) == (0xb1,1)
    press('i')
    assert sample(0x81) == (0xb7,7)
    press('K')
    assert sample(0x81) == (0xb1,1)
    press('B')
    assert sample(0x84) == (0xb5,2)
    assert sample(0x88) == (0xb5,0)
    press(chr(27))
    assert (m[0xc022],m[0xc034]) == (0xb5,3)
    press(chr(27))
    assert cpu.pc==0xbf00 and m[0xc02b]==0xd8 and m[0xc018]==0
    print('PASS ProDOS readback, two text pages, eight banks, bit 3, width, ALTCHAR, ruler step, border-only and exit')
