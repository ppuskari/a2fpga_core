"""Read-only unpack of two FTA blocks using the boot code at $0A00.
Usage: python tools/xmas_raster_audit.py XMASDEMO.2MG
Offsets printed are unpacked offsets, not positions in the 2IMG container.
"""
import hashlib
import sys
from pathlib import Path

image = Path(sys.argv[1]).read_bytes()
if hashlib.sha256(image).hexdigest() != 'b034194f5f48c0d580395eccf075e6bbbe9797eecd174f131109274c74f93d81':
    raise SystemExit("Expected the verified XMASDEMO.2MG revision")
d = image[64:]


def unpack(p):
    # The loader restores four displaced bytes, then expands backwards.
    n = int.from_bytes(d[p:p+3], 'little')
    src = list(d[p+n:p+n+4] + d[p+4:p+n])
    literal, limit, pages = d[p+n+4:p+n+7]
    out = bytearray()
    while True:
        for _ in range(literal):
            out.append(src.pop())
        if not src:
            break
        op = src.pop()
        mode, val = divmod(op, 64)
        if op == 0:
            literal = 256
            continue
        if mode == 0:
            length, offset, literal = 2, val, 0
        elif mode == 1:
            length, offset, literal = 3, src.pop(), val
        else:
            if mode == 2:
                length = 4
                literal = val if val < 63 else src.pop()
            else:
                length = val if val >= 5 else val * 256 + src.pop()
                literal = src.pop()
            high = src.pop()
            threshold = min(limit, (len(out)+255)//256)
            offset = high*256 + src.pop() if high <= threshold else high-threshold
        assert 0 < offset <= len(out)
        for _ in range(length):
            out.append(out[-offset])
        if not src:
            break
    assert len(out) == pages*256
    return bytes(reversed(out))


for start, points in [(0x20a00,[0x160,0xefe,0x1f88,0x23bc,0x2425]),
                      (0x6e800,[0x200,0x271,0x2c6])]:
    b = unpack(start)
    print(f'payload +{start:06x}  {len(b)} bytes  {hashlib.sha256(b).hexdigest()}')
    for pos in points:
        print(f'  +{pos:04x}  {b[pos:pos+64].hex(" ")}')
    assert bytes.fromhex('a9 41 8d 29 c0 a9 e1 cd 2e c0 d0 fb ea ad 2f c0') in b
    if start == 0x20a00:
        assert b[0x2425:0x242d] == bytes.fromhex('64 34')*4
    else:
        assert b''.join(bytes([0xbd,i,0x3e,0x8d,0x34,0xc0]) for i in range(0,224,32)) in b
