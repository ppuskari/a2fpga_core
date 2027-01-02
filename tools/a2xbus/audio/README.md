# A2XBus M11-A1 • offline renderer

On Debian with build-essential, Python 3.10+ and unzip, run from the extracted directory

    make test && make demo

This rebuilds the C engine locally. No network, FPGA, BL616, root privileges or audio device needed. The demo replaces its own mockingboard, phasor and phonemes .txt and .wav files. Listen with aplay phasor.wav or copy the WAVs to another machine.

## Replay

    python3 render.py MBTRACE00.BIN replay.wav --tail-ms 0
    python3 render.py phasor.txt twelve.wav --chips 4
    python3 render.py phonemes.txt voice.wav

Choose a new output name. Defaults are two PSGs and 500 ms after the last event. WAV is signed 16-bit stereo at 48 kHz. One hour maximum, with temporary disk space needed for raw PCM plus the WAV. Supply your own MBTRACE00.BIN for the first command. No personal captures are bundled. The recording ends at the last timestamp with tail zero.

MBT2 uses a stopped Enhanced RAW AY or combined capture, little-endian kind 6, 500 us per tick, up to 1024 records. Active low reset, simultaneous writes and repeated R13 writes are preserved. Capture before initialization to avoid missing register state. Collision, articulation-only and MBT1 inputs are rejected. Publication and routing metadata do not affect this original AY replay. No DOC instruments, analog chain, or SSI events can be inferred from these AY writes.

## Text events

Each ASCII line has four integers separated by spaces. Use decimal or 0x hex, # for comments.

    # microseconds  chip  register  byte
    0 0 0 145
    0 0 7 62
    0 0 8 15
    500000 0 8 0

Absolute times must be nondecreasing. Equal-time events run in file order at the next sample boundary. PSGs 0 and 2 feed left, 1 and 3 right. Two chips use 1,022,727 Hz. Four use twice that clock. Registers 0–13 control sound, 14–15 have no audible function, 16 resets that chip. Chip 4 is one centered SSI-263, registers 0–4. Supply explicit pauses or power down after the last phoneme. The demo is a phoneme sequence, not text-to-speech.

The C engine consumes integer frame events from render.py and writes raw stereo PCM to stdout. Its private stdin format is not an A2XBus network protocol. No physical Phasor mode decode, VIA, live transport, resampling or HDMI return is included. A DC blocker and conservative fixed mix gain are applied. Very loud input is saturated at full scale.

## Verification and provenance

Native Windows Zig CC 0.14.1 build passed test.py for chip isolation, 440/880 Hz clock ratio, envelope retrigger, speech, dual writes, reset and malformed input. A static x86-64 Linux musl cross-build ran under Unicorn with emulated system calls. Two 1500-frame test vectors (2 and 4 chips with SSI) matched native PCM byte for byte. No Debian machine or board was exercised in this session.

Four full MBT2 captures replayed. MBTRACE00, 01 and 02(1) span 28.886 seconds, 03(1) spans 23.543 seconds. All have only left PSG writes. The two older stereo WAVs could not be matched reliably to those captures. No hardware fidelity claim. Keep personal trace data out of public commits.

Vendor files are unmodified from https://github.com/shunkita/a2picoMb/tree/88060ec83ec09886e2a7a769d971124caa3c2a74/mb_core with license in vendor/LICENSE. See individual notices including Peter Sovietov (Ayumi), Robert Elmer (Casso), and a2picoMb. Trace format follows decode_mb_trace.py from the M10 A7R7 unified UI tree.

## M11-A3.4 slot export experiment

The opt-in PhasorSlot profile introduces PST1 passive slot-4 bus capture.
A3.4 restores the A3.2 256-record, 16-sample (44.1 kHz) timestamp format.
The host also accepts historical A3.3 LFSR code 0x88 and the A3.1 512-record,
0.5 ms format. The new PhasorSlotIIgs build omits the legacy Videx card
only; the universal PhasorSlot profile retains it.
It is not live Phasor hardware emulation. See
[the build and capture procedure](../../../docs/M11-A3-SLOT4-EXPORT.md).
PST1 requires `--chips 4` for render/replay; old MBT2 requires `--chips 2`.
