"""M11-A3.1/A3.2/A3.3 PST1 slot-4 export -> four-chip AY register events.

This is a bounded passive bus capture, not local Phasor readback emulation.
Phasor mode/VIA select and AY control behavior referenced against the MIT-licensed
project a2picoMb, commit 88060ec83ec09886e2a7a769d971124caa3c2a74,
board.c and mb_core/src/mb_core.c. The implementation below decodes the
recorded bus independently; no Pico firmware is required.
"""
from collections import Counter
from dataclasses import dataclass, field
from pathlib import Path
import argparse
import struct
import sys


@dataclass
class Via:
    ora: int | None = None
    ddra: int | None = None
    ddrb: int | None = None
    latched: list = field(default_factory=lambda: [None, None])
    selected: list = field(default_factory=lambda: [False, False])

    def reset_ay(self):
        self.latched = [None, None]
        self.selected = [False, False]


def _lfsr_ticks():
    """Inverse map for x^15+x^14+1, seed 1. Zero is invalid."""
    state = 1
    ticks = {}
    for tick in range(32767):
        ticks[state] = tick
        state = ((state << 1) & 0x7fff) | (((state >> 14) ^ (state >> 13)) & 1)
    assert state == 1 and len(ticks) == 32767
    return ticks


def records(data):
    """Validate header and yield (microseconds, DEVSEL, offset, data)."""
    if len(data) < 8 or data[:4] != b"PST1" or data[7] not in (2, 16, 0x88):
        raise ValueError("not a supported PST1 slot trace")
    status, count = struct.unpack_from("<BH", data, 4)
    limit = 512 if data[7] == 2 else 256
    if (status & 0xE1 or not status & 0x10 or not 0 < count <= limit
            or len(data) != 8 + 4 * count):
        raise ValueError("need a stopped, nonempty PST1 capture with valid length")
    if status & 4:
        raise ValueError("Apple reset interrupted capture; rearm before initialization")
    prior = -1
    lfsr = _lfsr_ticks() if data[7] == 0x88 else None
    for word, in struct.iter_unpack("<I", data[8:]):
        tick, dev, offset, value = word >> 17, (word >> 16) & 1, (word >> 8) & 255, word & 255
        if lfsr is not None:
            if tick not in lfsr:
                raise ValueError("invalid LFSR timestamp state")
            tick = lfsr[tick]
        if tick < prior or (prior == -1 and tick != 0) or (data[7] == 16 and tick >= 16384):
            raise ValueError("invalid capture timestamps")
        if dev and offset >> 4 != 0xC:
            raise ValueError("unexpected DEVSEL address (expected slot 4)")
        prior = tick
        us = (tick * 8_000_000 + 22050) // 44100 if lfsr is not None else (tick * 16_000_000 + 22050) // 44100 if data[7] == 16 else tick * 500
        yield us, bool(dev), offset, value


def decode(data):
    """Return events and diagnostic counts. Only native Phasor audio is rendered.

    The two VIA clock/readback paths stay on the Apple for future A3 work.
    Engine channel order is primary L/R (0/1), secondary L/R (2/3).
    An explicit native-mode access must be captured to establish clock regime.
    """
    raw = list(records(data))
    vias = [Via(), Via()]
    counts = Counter()
    out = []
    mode = 0
    native = False
    for us, dev, offset, value in raw:
        if dev:
            counts["devsel"] += 1
            mode = (0 if offset & 8 else mode) | (offset & 7)
            if mode == 5 and not native:
                native = True
                for v in vias:
                    v.reset_ay()
                for chip in range(4):
                    out.append((us, chip, 16, 0))
            elif native and mode != 5:
                raise ValueError("Phasor mode changed after native entry; mixed clock capture not supported")
            continue

        counts["iosel_write"] += 1
        # Native Phasor: bit 4 selects left VIA; bit 7 right; both can
        # be active. Prior to native entry, observe MB-compatible init only.
        if native:
            sides = [s for s, mask in enumerate((0x10, 0x80)) if offset & mask]
        else:
            sides = [] if offset & 0x40 else [int(bool(offset & 0x80))]
        reg = offset & 15
        for side in sides:
            v = vias[side]
            if reg in (1, 15):
                v.ora = value
            elif reg == 2:
                v.ddrb = value
            elif reg == 3:
                v.ddra = value
            elif reg != 0 or not native:
                continue
            else:
                # Do not invent control/data state if capture started late.
                if v.ddrb is None or v.ddrb & 0x1F != 0x1F:
                    raise ValueError(f"VIA {side}: capture missing output DDRB initialization")
                ctrl = value & 7
                if not value & 4:
                    v.reset_ay()
                    out.extend((us, side + 2 * ay, 16, 0) for ay in range(2))
                    continue
                primary = not value & 0x10
                secondary = not value & 0x08
                if ctrl in (6, 7) and (primary or secondary):
                    if v.ddra != 255 or v.ora is None:
                        raise ValueError(f"VIA {side}: capture missing output DDRA/ORA")
                if ctrl == 7 and (primary or secondary):
                    if v.ora > 15:
                        raise ValueError(f"VIA {side}: invalid AY latch byte {v.ora}")
                    if primary:
                        v.latched[0] = v.ora
                        v.selected = [True, False]
                    if secondary:
                        # Reference native behavior: AY2 latch also latches AY1.
                        v.latched = [v.ora, v.ora]
                        v.selected = [True, True]
                elif ctrl == 6:
                    # The reference native implementation allows the primary
                    # select to write both after a dual/secondary latch.
                    mask = [primary, secondary or (primary and v.selected[1])]
                    for ay in range(2):
                        if mask[ay] and v.selected[ay]:
                            if v.latched[ay] is None:
                                raise ValueError("AY write without established latch")
                            chip = side + 2 * ay
                            out.append((us, chip, v.latched[ay], v.ora))
                            counts[f"chip{chip}_writes"] += 1
                        elif mask[ay] and v.latched[ay] is None:
                            raise ValueError("AY write without established latch")
    if not native:
        raise ValueError("no native Phasor mode switch observed; arm before $C0CD")
    if not any(counts[f"chip{i}_writes"] for i in range(4)):
        raise ValueError("no decoded AY writes in native Phasor mode")
    return out, counts


def events(data):
    decoded, _ = decode(data)
    if data[4] & 10:
        print("warning: PST1 capture is a bounded prefix (full/time limit)", file=sys.stderr)
    yield from decoded


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("--events", type=Path, help="export renderer-compatible timestamped text")
    args = parser.parse_args()
    try:
        data = args.source.read_bytes()
        raw = list(records(data))
        decoded, counts = decode(data)
        print(f"PST1: {len(raw)}/{512 if data[7] == 2 else 256} records, {raw[-1][0]/1000:.1f} ms")
        print(f"DEVSEL={counts['devsel']} IOSEL writes={counts['iosel_write']}")
        for chip in range(4):
            print(f"AY{chip} ({'L' if chip % 2 == 0 else 'R'}): {counts[f'chip{chip}_writes']} writes")
        if data[4] & 10:
            print("WARNING: capture full/time-limited; prefix only")
        if args.events:
            with args.events.open("x", encoding="ascii") as f:
                for row in decoded:
                    f.write(" ".join(map(str, row)) + "\n")
            print(args.events)
    except (OSError, ValueError) as exc:
        parser.error(str(exc))


if __name__ == "__main__":
    main()
