#!/usr/bin/env python3
"""Decode MBT1/MBT2 captures exported by the Enhanced MCU menu.

Times are relative to the first captured event (not necessarily first note).
MBT2 mode 0 is articulation, mode 1 raw AY, mode 2 raw AY+publication+route.
Register state inferred from writes starts unknown until observed/reset.
MBT1 accepted-start oscillator metadata is unreliable; do not correlate it.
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
KIND = {1: "VOICE", 2: "DOC_RUN", 3: "RAM_SHADOW", 4: "IRQ_VECTOR", 5: "HIDDEN",
        6: "AY_BUS", 8: "ROUTE"}
MODES = ("ENHANCED", "ORIGINAL", "NATIVE", "SHARED")
FIELDS = ("ms", "kind", "voice", "physical", "period", "hz", "amp_hex",
          "zone", "flags", "address", "hidden_voices", "fade_ms", "run_wait_ms",
          "audio_mode", "left_reg", "left_data", "right_reg", "right_data",
          "ay_bypass_voices", "ay_reset_n", "publication", "route_changed",
          "left_published_state", "right_published_state")


def decode(data):
    if len(data) < 8 or data[:4] not in (b"MBT1", b"MBT2") or data[7] != 2:
        raise ValueError("not an MBT1/MBT2 half-ms trace")
    v2 = data[:4] == b"MBT2"
    status = data[4]
    mode = (status >> 5) & 3 if v2 else 0
    if mode > 2:
        raise ValueError("unknown capture mode")
    count = int.from_bytes(data[5:7], "little")
    if status & 1 or count > 1024 or len(data) != 8 + 8 * count:
        raise ValueError("active, truncated or invalid capture")
    rows = []
    pending = {}
    waiting = {}
    prior = -1
    ay = [[None] * 16 for _ in range(2)]

    def mask_names(mask):
        return "|".join(VOICES[i] for i in range(6) if mask & (1 << i))

    def register_state(regs):
        # Values unavailable at arm time remain unknown, never fabricated.
        return " ".join(f"R{i:X}={v:02X}" if v is not None else f"R{i:X}=?"
                        for i, v in enumerate(regs))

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
        if v2 and ((mode == 0 and kind not in (1,2,3,4,5,8)) or
                   (mode in (1,2) and kind != 6)):
            raise ValueError(f"record kind {kind} incompatible with mode {mode}")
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
            # MBT1 used an unrelated live debug view, not the accepted
            # oscillator address. Leave correlation empty for old captures.
            t = waiting.pop(phys, None) if v2 else None
            if t is not None:
                row.update(voice=t[1], run_wait_ms=ms-t[0])
            if not v2:
                row["flags"] = "MBT1_OSC_UNVERIFIED"
        elif kind in (3,4):
            row.update(voice=VOICES[voice], address=f"{period:04X}", amp_hex=f"{amp:02X}",
                       flags="|".join(n for i,n in enumerate(
                           ("qualified", "M2B0", "RAMWRT", "mcs_driver")) if bits & (1<<i)))
        elif kind == 5:
            row["hidden_voices"] = mask_names(bits)
        elif kind == 6:
            reset_n = (word >> 8) & 3
            pub = (word >> 6) & 3
            row.update(audio_mode=MODES[(word >> 40) & 3],
                       ay_bypass_voices=mask_names((word >> 10) & 63),
                       ay_reset_n=f"{reset_n:02b}",
                       publication="|".join(side for i,side in enumerate(("L","R"))
                                            if pub & (1<<i)),
                       route_changed=int(bool(word & 32)))
            for side, name, valid_shift, reg_shift, data_shift in (
                (0,"left",43,36,28), (1,"right",42,24,16)):
                if not (reset_n & (1<<side)):
                    ay[side] = [0] * 16
                if word & (1<<valid_shift):
                    reg = (word >> reg_shift) & 15
                    value = (word >> data_shift) & 255
                    row[name+"_reg"] = reg
                    row[name+"_data"] = f"{value:02X}"
                    if reset_n & (1<<side):
                        ay[side][reg] = value
                if pub & (1<<side):
                    row[name+"_published_state"] = register_state(ay[side])
        elif kind == 8:
            row.update(ay_bypass_voices=mask_names(bits & 63), route_changed=1,
                       flags="previous="+mask_names((bits >> 6)&63))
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
    assert rows[2]["run_wait_ms"] == "" and rows[2]["flags"] == "MBT1_OSC_UNVERIFIED"
    status, rows = decode(b"MBT2"+bytes([16,5,0,2])+body)
    assert rows[2]["voice"] == "LA" and rows[2]["run_wait_ms"] == 1
    assert rows[3]["hidden_voices"] == "LA|RC"
    assert rows[4]["address"] == "03FF"
    # Two simultaneous AY writes + publication + route in one packet.
    raw = ((10<<48)|(6<<44)|(1<<43)|(1<<42)|(0<<40)|
           (7<<36)|(0x38<<28)|(9<<24)|(0x0a<<16)|
           (0b100001<<10)|(3<<8)|(3<<6)|(1<<5))
    status, rows = decode(b"MBT2"+bytes([0x50,1,0,2])+struct.pack("<Q",raw))
    row = rows[0]
    assert row["ms"] == 5 and row["audio_mode"] == "ENHANCED"
    assert (row["left_reg"],row["left_data"],row["right_reg"],row["right_data"]) == (7,"38",9,"0A")
    assert row["publication"] == "L|R" and row["ay_bypass_voices"] == "LA|RC"
    assert row["route_changed"] == 1 and "R7=38" in row["left_published_state"]
    assert "R9=0A" in row["right_published_state"] and "R0=?" in row["right_published_state"]
    print("MBT1/MBT2 synthetic packet self-test passed")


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
    data = a.input.read_bytes()
    status, rows = decode(data)
    print("Format:", data[:4].decode(), "capture mode:",
          ("ARTICULATION", "RAW AY", "AY/PUBLISH/ROUTE")[(status>>5)&3] if data[:4]==b"MBT2" else "ARTICULATION")
    if data[:4] == b"MBT1":
        print("WARNING: MBT1 DOC oscillator metadata is unverified.", file=sys.stderr)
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
