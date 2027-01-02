"""Synthetic bus fixture mirrors the IIgs Applesoft smoke test, no hardware."""
from pathlib import Path
import struct
import tempfile
import wave
from phasor_slot import decode, records
from render import events, render


def pack(rows, status=0x10, tick_code=2):
    if tick_code == 0x88:
        states = [1]
        for _ in range(32766):
            v = states[-1]
            states.append(((v * 2) % 32768) + ((v >> 14 ^ v >> 13) & 1))
        rows = [(states[t], dev, offset, value) for t, dev, offset, value in rows]
    words = [(tick << 17) | (dev << 16) | (offset << 8) | value
             for tick, dev, offset, value in rows]
    return b"PST1" + struct.pack("<BHB", status, len(words), tick_code) + struct.pack(f"<{len(words)}I", *words)


def fixture():
    rows = [(0, 1, 0xCD, 0)]
    def wr(tick, base, reg, value):
        rows.append((tick, 0, base + reg, value))
    for base in (0x10, 0x80):
        for reg, value in ((2, 255), (3, 255), (0, 0), (0, 28)):
            wr(0, base, reg, value)
    def ay(tick, chip, reg, value):
        base, select = (0x80 if chip & 1 else 0x10), (16 if chip & 2 else 8)
        for via_reg, data in ((1, reg), (0, select+7), (0, 28),
                              (1, value), (0, select+6), (0, 28)):
            wr(tick, base, via_reg, data)
    for chip in range(4):
        for reg, value in ((0, 100 + 23*chip), (1, 1), (7, 62), (8, 12)):
            ay(1, chip, reg, value)
    for chip in range(4):
        ay(1200, chip, 8, 0)
    return rows


def bad(data):
    try:
        decode(data)
    except ValueError:
        return
    raise AssertionError("unexpectedly accepted corrupt/incomplete capture")


rows = fixture()
data = pack(rows)
decoded, counts = decode(data)
assert [counts[f"chip{i}_writes"] for i in range(4)] == [5]*4, counts
assert len(rows) == 129, len(rows)
assert list(events(data, 4)) == decoded
for i in range(4):
    written = [(r,v) for _,c,r,v in decoded if c == i and r != 16]
    assert written == [(0,100+23*i),(1,1),(7,62),(8,12),(8,0)], written
assert list(records(data))[0] == (0, True, 0xCD, 0)
assert decoded[-1] == (600000, 3, 8, 0)
lean_data = pack(rows, tick_code=16)
lean_decoded, lean_counts = decode(lean_data)
assert lean_counts == counts
assert [e[1:] for e in lean_decoded] == [e[1:] for e in decoded]
assert lean_decoded[-1] == (435374, 3, 8, 0)
lfsr_data = pack(rows, tick_code=0x88)
lfsr_decoded, lfsr_counts = decode(lfsr_data)
assert lfsr_counts == counts
assert [e[1:] for e in lfsr_decoded] == [e[1:] for e in decoded]
assert lfsr_decoded[-1] == (217687, 3, 8, 0)
assert list(records(pack([(0,1,0xCD,0),(32766,0,0x10,28)],tick_code=0x88)))[-1][0] == 5943946
bad(pack(rows + [rows[-1]] * 128, tick_code=0x88))
bad(pack(rows + [(0,0,0x10,28)], tick_code=0x88)) # wrap/backward time
bad(lfsr_data[:8] + struct.pack("<I", 0x1cd00) + lfsr_data[12:]) # zero state
bad(pack(rows + [rows[-1]] * 128, tick_code=16))
bad(pack(rows + [(16384,0,0x10,28)], tick_code=16))
bad(pack(rows, tick_code=9))
bad(data[:-1])
bad(pack(rows, 0x11))
bad(pack(rows, 0x14))
bad(pack(rows[1:]))
bad(pack([(0,1,0xCD,0),(1,0,0x10,7)]))
bad(pack(rows + [(1200,1,0xC8,0)]))
bad(pack([(0,1,0xBD,0)]+rows[1:]))
bad(pack(rows[:2]+[(0,0,0x10,0x07)]))
# Native bit4/bit7 dual-VIA selection, primary AY on both sides,
# identical envelope re-triggers and no-select writes.
dual = [(0,1,0xCD,0)]
for reg,val in ((2,255),(3,255),(1,13),(0,15),(0,28),
                (1,9),(0,14),(0,28),(0,14),(0,28),(0,30)):
    dual.append((0,0,0x90+reg,val))
d, c = decode(pack(dual))
assert [c[f"chip{i}_writes"] for i in range(4)] == [2,2,0,0], c
assert [(chip,reg,val) for _,chip,reg,val in d if reg!=16] == [(0,13,9),(1,13,9)]*2
with tempfile.TemporaryDirectory() as td:
    wav=Path(td)/"phasor.wav"
    render(data,wav,4,250)
    with wave.open(str(wav)) as f:
        pcm=struct.unpack("<%dh"%(2*f.getnframes()),f.readframes(f.getnframes()))
        assert max(map(abs,pcm[::2]))>500 and max(map(abs,pcm[1::2]))>500
        assert pcm[::2] != pcm[1::2]
        assert max(map(abs,pcm[-500:])) < 20
print("PASS PST1 four chips, dual VIA, envelope writes, strict validation, stereo PCM")
