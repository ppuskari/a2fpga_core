"""Build a separate ProDOS test image. Requires ca65 and ld65 on PATH."""
import hashlib
from pathlib import Path
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
BASE = ROOT / 'deployment/A2MEDIA-UNIVERSAL-V1.po'
SHA = 'db8516b00ae9aa64ad2fb4e3ba03cd64e47a3f4d3c960314c6f9f6590faaeed9'


def image(exe):
    disk = bytearray(BASE.read_bytes())
    assert hashlib.sha256(disk).hexdigest() == SHA
    assert 512 < len(exe) <= 1024
    header = 2*512
    bitmap = int.from_bytes(disk[header+39:header+41], 'little') * 512
    # Last entry of directory block 3 is empty in this exact base.
    entry = 3*512+4+12*39
    assert disk[entry] == 0
    blocks = [b for b in range(10, 16384) if disk[bitmap+b//8] & (128 >> (b%8))][:3]
    for b in blocks:
        disk[bitmap+b//8] &= ~(128 >> (b%8))
        disk[b*512:b*512+512] = bytes(512)
    index = blocks[0]*512
    for i, block in enumerate(blocks[1:]):
        disk[index+i] = block & 255
        disk[index+256+i] = block >> 8
        disk[block*512:block*512+512] = exe[i*512:(i+1)*512].ljust(512,b'\0')
    record = bytearray(39)
    name = b'GSLANG.SYSTEM'
    record[0] = 32+len(name)
    record[1:1+len(name)] = name
    record[16] = 255
    record[17:19] = blocks[0].to_bytes(2,'little')
    record[19] = 3
    record[21:24] = len(exe).to_bytes(3,'little')
    record[30] = 0xe3
    record[32] = 0x20
    record[37] = 2
    disk[entry:entry+39] = record
    disk[header+37] += 1
    return disk


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as td:
        obj = Path(td)/'gslang.o'
        binary = Path(td)/'GSLANG.SYSTEM'
        subprocess.run(['ca65', HERE/'gslang.s', '-o', obj], check=True)
        subprocess.run(['ld65', '-C', ROOT/'clients/a2radio-prodos/prodos.cfg',
                        obj, '-o', binary], check=True)
        with open(sys.argv[1], 'xb') as out:
            out.write(image(binary.read_bytes()))
