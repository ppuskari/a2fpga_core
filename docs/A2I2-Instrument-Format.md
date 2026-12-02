# Enhanced Mockingboard Instrument Loader A2

A1R1 remains the hardware-validated rollback branch. A2 changes FPGA and BL616
Stage2; do not change fused Stage1. Hardware timing, audio and concurrent storage
regression remain pending. A2I1 instruments and ROM fallback retain the old
seven-zone layout. A2I2 requires the A2 FPGA and MCU.

## File format

All integers little endian. Header 16 bytes: magic A2I2, uint32 payload length,
uint32 IEEE CRC32 of entire payload, uint32 layout identifier 2. Payload begins
with 16 descriptors of 8 bytes each, followed by 256-byte-aligned 8-bit
offset-binary waveform data (up to 65536 bytes). Byte 0 is illegal in this
format (DOC end-of-wave marker); silence is 128.

Each descriptor:
- bytes 0..1: inclusive upper AY period, ascending from high to low pitch,
  final limit 4095; duplicate trailing entries must exactly repeat last zone.
- byte 2: DOC WTP (256-byte units).
- byte 3: DOC RTS, bits 5:3 size, bits 2:0 resolution, bits 7:6 zero.
- bytes 4..6: 24-bit unsigned numerator K; frequency word floor(K/period).
- byte 7: 0 full-table loop, 1 one-shot (no repeated RUN after natural halt).

Waveform sizes are 256 << WTS, base aligned to size. The packer allocates
largest first, then sorts the descriptor table by ascending period. The
loader rejects invalid extents, bounds, frequency overflow, unknown flags,
zero sample bytes, CRC mismatch, or metadata/wave readback mismatch.

K = round(sample_rate * 2^(9+RES-WTS) * AY_clock/(16*DOC_frame*root_hz)).
Defaults AY_clock 1022727 and DOC_frame 7159090/80 are the prior bridge's
nominal clock model; real hardware and source tuning must be verified.

SPACE0 0x800200..0x800207: INS1 capability, byte 4 bank state A0/A1/A2 or
A5/A6 (bit 2 selects A2 descriptor format), byte 5 capability 2.
SPACE0 0x800300..0x8003ff: two 128-byte descriptor slots. Active slot
is write-protected. SDRAM physical byte slots 0x060000 and 0x070000, 64 KiB each.
Commit only in Original mode after verified upload. Native DOC remains
0x040000..0x05ffff. Power cycle restores built-in instrument.

## Conversion

Run from repository root:
    py -3 tools/pack_a2i2.py --self-test
    py -3 tools/pack_a2i2.py Instruments/A2-Diagnostic.a2i --diagnostic
    py -3 -m pip install numpy scipy soundfile
    py -3 tools/pack_a2i2.py Instruments/Salamander-Grand-A2.a2i --salamander Samples/Salamander --download

The diagnostic uses synthetic decaying sine waves and is not a grand piano.
Salamander uses 12 medium-layer recordings from Alexander Holm's CC BY 3.0
Salamander Grand Piano V3. See https://sfzinstruments.github.io/pianos/salamander/
and https://github.com/sfzinstruments/SalamanderGrandPiano. Keep the generated
.license.txt alongside any redistributed instrument. Alternatively extract
the original WAV or FLAC sample library and point --salamander at its directory.

Generic --manifest JSON has a zones array; each entry has file (relative to
manifest), midi or root_hz, rate, size, one_shot (default true), optional gain
(default .8) and start_sec. Loop input must be a prepared full-table loop.
Gain is baked into PCM, not an FPGA gain register.

A2 one-shot samples include recorded hammer/decay and end naturally. This is
not yet an automatic attack-to-sustain transition engine; long notes can end
early. Full 128 KiB per instrument and persistent selection are future work.

## Regression order

1. Compile both components and check Gowin timing. Reflash only MCU Stage2.
2. Verify ROM and existing A2I1 piano first, including the A3 demo disk.
3. Load the diagnostic bank, play notes in each zone, repeat same pitches.
4. Load Salamander, listen to upper midrange and record peaks; compare A3 songs.
5. Return to A2I1 and restore ROM. Repeat native AY effects and native DOC,
   SSI263, simultaneous MOD, storage and graphics tests. Reject malformed file
   and confirm previous bank still works. Power cycle and check ROM fallback.
