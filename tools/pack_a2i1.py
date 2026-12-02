#!/usr/bin/env python3
"""Pack fixed-layout seven-zone DOC sustain waves for Instrument Loader A1.

Input is the original Gowin piano_multisustain.mem (little-endian 32-bit
words), or 5632 raw offset-binary bytes with --raw. No PCM is distributed.
Layout: C1/G1/E2/C3 1024 bytes each, B3/F4/D5 512 bytes each.
Zero bytes are illegal (DOC end-of-wave marker); silence is 0x80.
"""
import argparse
import pathlib
import struct
import zlib

SIZE = 5632
HEADER = struct.Struct("<4sIII")

def pack(data):
    if len(data) != SIZE:
        raise ValueError(f"expected {SIZE} waveform bytes; got {len(data)}")
    if 0 in data:
        raise ValueError("DOC sustain data must contain no zero bytes")
    return HEADER.pack(b"A2I1", SIZE, zlib.crc32(data), 1) + data

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("source", type=pathlib.Path)
    p.add_argument("output", type=pathlib.Path)
    p.add_argument("--raw", action="store_true")
    a = p.parse_args()
    if a.raw:
        data = a.source.read_bytes()
    else:
        words = a.source.read_text(encoding="ascii").split()
        data = b"".join(int(w, 16).to_bytes(4, "little") for w in words)
    result = pack(data)
    a.output.parent.mkdir(parents=True, exist_ok=True)
    a.output.write_bytes(result)
    print(f"{a.output}: {len(result)} bytes, payload CRC32={zlib.crc32(data):08X}")

if __name__ == "__main__":
    main()
