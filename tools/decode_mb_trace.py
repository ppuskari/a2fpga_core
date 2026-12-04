#!/usr/bin/env python3
"""Decode a frozen MBT1 capture exported by the Enhanced MCU menu.

Times are relative to the first captured event (not necessarily first note).
A capture is a passive bridge decision trace, not a complete AY bus log.
"""
import argparse
import csv
import math
import pathlib
import struct
import sys

FLAG_NAMES = (
    "active", "previous_active", "raw_restart", "effective_restart",
    "hold", "pending", "tail_swap", "native_event", "amp_attack",
    "pitch_step", "zone_change", "independent", "fx", "mcs_driver",
)
VOICES = ("LA", "LB", "LC", "RA", "RB", "RC", "-", "-")
KIND = {1: "VOICE", 2: "DOC_RUN", 3: "RAM_SHADOW", 4: "IRQ_VECTOR", 5: "HIDDEN"}
FIELDS = ("ms", "kind", "voice", "physical", "period", "hz", "amp_hex",
          "zone", "flags", "address", "hidden_voices", "fade_ms", "run_wait_ms")


def decode(data):
    if len(data) < 8 or data[:4] != b"MBT1" or data[7] != 2:
        raise ValueError("not an MBT1 half-ms trace")
    status = data[4]
    count = int.from_bytes(data[5:7], "little")
    if status & 1 or count > 1024 or len(data) != 8 + 8 * count:
        raise ValueError("active, truncated or invalid capture")
    rows = []
    pending = {}
    waiting = {}
    prior = -1
    for (word,) in struct.iter_unpack("<Q", data[8:]):
        tick = word >> 48
        if tick < prior:
            raise ValueError("non-monotonic timestamp")
        prior = tick
        kind = (word >> 44) & 15
        voice = (word >> 41) & 7
        phys = (word >> 38) & 7
        period = (word >> 26) & 4095
        amp = (word >> 18) & 255
        bits = word & 0x3ffff
        ms = tick / 2
        row = dict.fromkeys(FIELDS, "")
        row.update(ms=ms, kind=KIND.get(kind, f"UNKNOWN_{kind}"))
        if kind == 1:
            row.update(voice=VOICES[voice], physical=phys, period=period,
                       hz=round(1022727 / (16 * period), 3) if period > 1 else "",
                       amp_hex=f"{amp:02X}", zone=bits >> 14,
                       flags="|".join(n for i,n in enumerate(FLAG_NAMES) if bits & (1 << i)))
            raw, effective, hold, was_pending = (bool(bits & (1 << i)) for i in (2,3,4,5))
            if raw and hold and not was_pending:
                pending[voice] = ms
            if was_pending and not hold:
                t = pending.pop(voice, None)
                if t is not None:
                    row["fade_ms"] = ms - t
            if effective and not hold and bits & 1:
                waiting[phys] = (ms, VOICES[voice])
        elif kind == 2:
            row.update(physical=phys, amp_hex=f"{amp:02X}")
            t = waiting.pop(phys, None)
            if t is not None:
                row.update(voice=t[1], run_wait_ms=ms-t[0])
        elif kind in (3,4):
            row.update(voice=VOICES[voice], address=f"{period:04X}", amp_hex=f"{amp:02X}",
                       flags="|".join(n for i,n in enumerate(
                           ("qualified", "M2B0", "RAMWRT", "mcs_driver")) if bits & (1<<i)))
        elif kind == 5:
            row["hidden_voices"] = "|".join(VOICES[i] for i in range(6) if bits & (1<<i))
        rows.append(row)
    return status, rows


def self_test():
    def record(t,k,v,p,period,amp,flags):
        return struct.pack("<Q", (t<<48)|(k<<44)|(v<<41)|(p<<38)|
                           (period<<26)|(amp<<18)|flags)
    body = b"".join([
        record(0,1,0,0,116,10,1|4|8|16),
        record(8,1,0,0,116,10,1|8|32),
        record(10,2,7,0,0,16,0),
        record(11,5,0,0,0,0,0b100001),
        record(12,4,7,7,0x3ff,0x49,1),
    ])
    status, rows = decode(b"MBT1"+bytes([16,5,0,2])+body)
    assert status == 16 and rows[1]["fade_ms"] == 4
    assert rows[2]["voice"] == "LA" and rows[2]["run_wait_ms"] == 1
    assert rows[3]["hidden_voices"] == "LA|RC"
    assert rows[4]["address"] == "03FF"
    print("MBT1 decoder synthetic packet self-test passed")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("input", type=pathlib.Path, nargs="?")
    p.add_argument("--output", type=pathlib.Path)
    p.add_argument("--self-test", action="store_true")
    a = p.parse_args()
    if a.self_test:
        self_test()
        return
    if not a.input:
        p.error("capture file required")
    status, rows = decode(a.input.read_bytes())
    output = a.output or a.input.with_suffix(".csv")
    with output.open("w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=FIELDS)
        writer.writeheader()
        writer.writerows(rows)
    from collections import Counter
    print(f"{len(rows)} records; last event {rows[-1]['ms'] if rows else 0} ms")
    print("Event totals:", dict(Counter(r["kind"] for r in rows)))
    print(f"Full={bool(status&2)} Collision={bool(status&4)} TimeLimit={bool(status&8)}")
    if status & 6:
        print("WARNING: capture full or concurrent events omitted; not a complete ledger.",
              file=sys.stderr)
    print(output)


if __name__ == "__main__":
    main()
