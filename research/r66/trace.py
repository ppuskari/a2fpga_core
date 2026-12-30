#!/usr/bin/env python3
"""Execute only the supplied Stripes raster loop in the GS2 v1.2.0 CPU/clock.
No guest ROM, disk payload, graphics, or music is embedded in the repository.
"""
import argparse
import hashlib
import subprocess
import tempfile
from pathlib import Path


HERE=Path(__file__).resolve().parent
DEMO_SHA='f7a86d7a9614de328000af5eed8e7ed3a735ccac9a986d4a4349caff8d3089d9'

def extract_2mg(path):
    d=path.read_bytes()
    assert d[:4]==b'2IMG'
    offset=int.from_bytes(d[24:28],'little')
    disk=d[offset:offset+int.from_bytes(d[28:32],'little')]
    def block(n):
        return disk[n*512:(n+1)*512]
    def entry(key,name):
        while key:
            b=block(key)
            for i in range(13):
                e=b[4+39*i:4+39*(i+1)]
                if e[0]>>4 in (1,2,3,13) and e[1:1+(e[0]&15)]==name:
                    return e
            key=int.from_bytes(b[2:4],'little')
        raise ValueError(name)
    folder=entry(2,b'STRIPES')
    e=entry(int.from_bytes(folder[17:19],'little'),b'STRIPES')
    assert e[0]>>4==2
    assert int.from_bytes(e[31:33],'little')==0x2000
    length=int.from_bytes(e[21:24],'little')
    ix=block(int.from_bytes(e[17:19],'little'))
    b=b''.join(block(ix[i]+256*ix[i+256]) for i in range((length+511)//512))[:length]
    assert hashlib.sha256(b).hexdigest()==DEMO_SHA
    return b

def main():
    p=argparse.ArgumentParser()
    p.add_argument('gs2',type=Path,help='extracted GSSquared 1.2.0 source root')
    p.add_argument('disk',type=Path,help='user-supplied Demoscene_P8(3).2mg')
    p.add_argument('out',type=Path,help='CSV output file')
    p.add_argument('--frames',type=int,default=27500)
    p.add_argument('--phase',type=int,default=129)
    a=p.parse_args()
    src=(a.gs2/'src').resolve()
    a.out.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.TemporaryDirectory() as td:
        td=Path(td)
        demo=td/'stripes.bin'; demo.write_bytes(extract_2mg(a.disk))
        exe=td/'trace'
        subprocess.run(['g++','-std=c++20','-O0','-I',str(HERE/'shim'),'-I',str(src),
                        str(HERE/'gs_trace.cpp'),*[str(src/f) for f in
                        ('cpu.cpp','mmus/mmu.cpp','debugger/trace.cpp',
                         'debugger/trace_opcodes.cpp','util/HexDecode.cpp','util/EventTimer.cpp')],
                        '-o',str(exe)],check=True)
        with a.out.open('w') as f:
            subprocess.run([str(exe),str(demo),str(a.phase),str(a.frames)],stdout=f,check=True)


if __name__=='__main__':
    main()
