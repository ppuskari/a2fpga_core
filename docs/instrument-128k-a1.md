# Enhanced instrument banks: 128K A1 (experimental)

Based on Trace A2, d86219a7c90d79f47b592d3eb9f0aff5f9b96df4. Existing Trace A2 and Transparent A2 branches remain unchanged.

## Hardware and loading

Flash the matching FPGA and BL616 stage2. INS2 capability 4 advertises the new memory map. The new MCU still recognizes older INS1 capabilities; an old MCU cannot accidentally commit to the relocated slots.

Physical SDRAM byte addresses:
- Native DOC: 0x040000–0x05FFFF (unchanged).
- External instrument slot A: 0x080000–0x09FFFF.
- External instrument slot B: 0x0A0000–0x0BFFFF.
- Disk II/HDD windows at 0x200000 and framebuffer at 0x700000 are unchanged.

Each external slot has 128 KiB capacity. The loader writes only the inactive slot, checks file length, descriptor bounds, zero-byte exclusion, payload CRC and per-chunk readback, then commits. The active slot is protected from generic MCU writes. A 64 KiB file is not duplicated or padded into an imaginary 128 KiB instrument. Native DOC access and its upper-bank unlock are independent.

## Format

A2I1: existing 5,632-byte fixed seven-zone loop layout.
A2I2: existing 16-byte header, 128-byte table, up to 64 KiB PCM, unchanged files.
A2I3: same header/table structure, magic A2I3, layout 3, up to 128 KiB PCM.

Header (little-endian): 4-byte magic, 32-bit payload length, 32-bit payload CRC32, 32-bit layout number. CRC covers table and PCM. A full 128 KiB file is 131216 bytes. A full 64 KiB A2I2 file is 65680 bytes.

Each of the sixteen 8-byte descriptors contains: 16-bit maximum AY period; 8-bit WTP; 8-bit RTS (bits 0–2 RES, 3–5 WTS, bit 6 upper 64 KiB in A2I3 only, bit 7 reserved on disk); 24-bit frequency numerator; 8-bit articulation flag. Descriptors cover periods 2–4095 in ascending order; unused descriptors repeat the last one. PCM is 8-bit unsigned offset binary, zero forbidden. Every power-of-two table is aligned and contained within one 64 KiB page.

Flags:
0 = prepared full-table loop.
1 = attack/one-shot (existing fade and natural end).
2 = attack + second-half stable loop + generated release (Transparent A2 behavior).
3 = attack + second-half stable loop, no generated release (A2I3 only).

Generated release uses the existing spare oscillator and decaying sustain waveform, not a separately recorded release sample. No separate release-sample descriptor is defined in A2I3.

## MCU selection

Audio Config → Instrument Type + File. Select a filename with the existing .A2I picker. The menu displays the active filename, PCM byte count, detected file capability and current type. A successfully committed file returns the profile to AUTO.

AUTO follows descriptor flags. Built-in and A2I1 retain existing legacy behavior. A2I2 flag-0 prepared loops now follow the direct sustain interpretation in AUTO on this new FPGA. Flag-2 concert behavior is intentionally unchanged.

SUSTAIN ONLY is available for built-in/legacy loops and banks with no attack-only zone. On half-loop tables the DOC fetch forces the second-half address bit without changing FC, RTS bank, WTS or phase increment. Fixed-volume notes omit synthetic piano decay, pitch changes within the same zone do not force a hammer restart, and generated overlapping tails are suppressed. Actual YM envelope and explicit note-token handling are retained. A zone change still requires a short de-click/restart.

ATK+SUSTAIN is available for all-half-loop banks and disables generated release while retaining recorded attacks and sustain. Unsupported overrides are skipped in the type selector. Stop the music before changing profile or bank; the MCU briefly uses Original mode to reinitialize the bridge. Selection is volatile, not a persistent boot preference.

## Packer

Existing 64 KiB packer commands and file format remain supported. The new `--bank-kib 128` doubles the twelve Salamander zone table lengths and increases their target sampling rates up to 44.1 kHz. It keeps the Transparent A2 bass fundamental ratio and stable harmonic fitting. This increases sample storage and source-rate fidelity, not the number of zones. Real audio must be auditioned; no claim that the 128 KiB bank sounds identical to the 64 KiB one.

`--no-release` optionally produces flag-3 half-loop banks. The same effect is selectable on flag-2 banks from the MCU without repacking.

## Validation

Reference-model checks of the actual preset and address equations: 8188 valid AY-period frequency cases, 20400 representative fetch-address combinations (both slots and both halves), 65536 active-slot protection checks at 256-byte spacing. These are not compiled HDL/MCU tests.

Run the packer --self-test, generate the real 128 KiB bank, and run --audit-bank. Build FPGA and MCU locally. Test:
1. Existing 64 KiB Transparent A2 AUTO on IIe (regression).
2. Same bank SUSTAIN ONLY with Electric Duet.
3. New 128 KiB bank in AUTO and SUSTAIN ONLY; verify upper-bank zones actually sound.
4. ATK+SUSTAIN and older attack-only A2I2 / A2I1 files.
5. Failed CRC and unsupported profile rejection; native IIgs 128 KiB DOC and storage/video regressions.
6. Check Gowin resource use and timing. No actual synthesis, hardware capture, or real Salamander source conversion has been executed in the remote authoring environment.
