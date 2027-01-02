"""M11-A1 offline replay. Input is MBT2 or timestamped register text."""
import argparse
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import wave

RATE = 48000
ENGINE = Path(__file__).with_name("engine.exe" if os.name == "nt" else "engine").resolve()


def events(data, chips):
    if data.startswith(b"PST1"):
        if chips != 4:
            raise ValueError("PST1 requires four-chip native Phasor rendering")
        if __package__:
            from .phasor_slot import events as slot_events
        else:
            from phasor_slot import events as slot_events
        yield from slot_events(data)
        return
    if data.startswith(b"MBT"):
        if chips != 2 or len(data) < 8 or data[:4] != b"MBT2" or data[7] != 2:
            raise ValueError("need a two-chip MBT2 trace")
        status, count = struct.unpack_from("<BH", data, 4)
        if status & 1 or (status >> 5) & 3 not in (1, 2) or not 0 < count <= 1024 or len(data) != 8+8*count:
            raise ValueError("need a stopped RAW AY or combined trace with valid length")
        if status & 4:
            raise ValueError("capture collision, cannot replay faithfully")
        if status & 10:
            print("warning: capture reached capacity or time limit", file=sys.stderr)
        for word, in struct.iter_unpack("<Q", data[8:]):
            if (word >> 44) & 15 != 6:
                raise ValueError("unexpected MBT2 record")
            us = (word >> 48)*500
            yield us, -1, 0, 0
            for chip, valid, shift in ((0, 43, 28), (1, 42, 16)):
                if not word & (1 << (8+chip)):
                    yield us, chip, 16, 0
                elif word & (1 << valid):
                    yield us, chip, (word >> (shift+8)) & 15, (word >> shift) & 255
        return
    for n, line in enumerate(data.decode("ascii").splitlines(), 1):
        parts = line.partition("#")[0].split()
        if not parts:
            continue
        if len(parts) != 4:
            raise ValueError(f"line {n}: expected us chip register value")
        us, chip, reg, val = (int(x, 0) for x in parts)
        if not ((0 <= chip < chips and 0 <= reg <= 16) or
                (chip == 4 and 0 <= reg <= 4)) or not 0 <= val <= 255:
            raise ValueError(f"line {n}: invalid chip, register or value")
        yield us, chip, reg, val


def render(data, dest, chips=2, tail_ms=500):
    last = writes = 0
    if chips not in (2, 4) or tail_ms < 0:
        raise ValueError("invalid chip count or tail")
    with tempfile.TemporaryFile() as src, tempfile.TemporaryFile() as pcm:
        for us, chip, reg, val in events(data, chips):
            if not last <= us <= 3600000000:
                raise ValueError("timestamps must increase or stay equal within one hour")
            last = us
            if chip >= 0:
                src.write(f"{(us*RATE+999999)//1000000} {chip} {reg} {val}\n".encode())
                writes += 1
        frames = ((last+tail_ms*1000)*RATE+999999)//1000000
        if not writes or not 0 < frames <= RATE*3600:
            raise ValueError("empty or overlong recording")
        src.write(f"{frames} 5 0 0\n".encode())
        src.seek(0)
        subprocess.run([str(ENGINE), str(chips)], stdin=src, stdout=pcm, check=True)
        if pcm.tell() != frames*4:
            raise ValueError("short PCM output")
        pcm.seek(0)
        with wave.open(str(dest), "wb") as wav:
            wav.setparams((2, 2, RATE, frames, "NONE", "PCM"))
            while block := pcm.read(65536):
                wav.writeframesraw(block)
    return frames


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("source", type=Path)
    p.add_argument("output", type=Path)
    p.add_argument("--chips", type=int, choices=(2, 4), default=2)
    p.add_argument("--tail-ms", type=int, default=500)
    args = p.parse_args()
    if args.output.exists():
        p.error("choose a new output file")
    try:
        print(render(args.source.read_bytes(), args.output, args.chips, args.tail_ms), "frames")
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        p.error(str(exc))
