# M11-A3.3 — Slot 4 Phasor trace/export experiment

Base: M13 integrated R70B Standard P1R2, commit
`60ecc0787f700d7a08b497c08f6fc52cf23ec09b`.
Branch: `petar/m11-a3-slot4-export`. This is **not** a new release image.

## Scope / first hardware gate

Keep the existing Mockingboard virtual card ID in slot 4 (both DEVSEL and
IOSEL). In Original audio mode the optional FPGA profile passively observes
the qualified Apple-bus sample strobe, selected card/slot, DEVSEL accesses
and IOSEL writes. It does not add a second peripheral, decode the mode into
the FPGA VIA readback path, alter IRQ wiring, change the local PSG clock,
or implement live streaming. Existing Mockingboard functionality remains
unchanged. No readback compatibility claim is made for Phasor-aware players;
the first test is an explicit, write-only Apple-side smoke test. The actual
four-chip decode is done by the Debian/Pi host after export. Do not use a
physical sound card in the same slot or change the slot map mid-capture.

The Standard profile remains the original default. PhasorSlot is opt-in;
it reuses the previously reserved MBT2 SPI aperture at $800420, not the
resource-heavy development diagnostics (those take precedence if enabled).
A3.1 failed placement on all six variants with PR0003 (40 LUT equivalents unplaced).
A3.2 shrinks the recorder from 512 to 256 words, reuses the existing
logic-domain 44.1 kHz PCM sample pulse, replaces the separate 15-bit
clock divider and 15-bit timestamp with an 18-bit elapsed-sample counter,
and derives full/started from the count. All six A3.2 placements failed
PR0003 with 18 LUT equivalents unplaced (22 fewer than A3.1).
A3.3 replaces the binary timestamp adder with a 15-bit maximal-length
LFSR and 3-bit sample phase counter, and moves per-record bounds checking
from the raw FPGA read aperture into the MCU exporter. All normal exports
remain count-bounded; privileged direct SPI reads of unused in-range
addresses after a nonempty frozen capture may return stale RAM contents.
This is a resource optimization candidate; actual A3.3 Gowin utilization
and timing remain unverified.
R70B had 45/46 BSRAM and 20,538/20,736 logic in an independent P1R2 build.
A single block and remaining logic/routing are **not guaranteed** to fit
or meet timing. Never use an artifact with setup/hold, TNS or Fmax failures.

## Build on Windows (PowerShell 7)

Use an isolated checkout and the established Gowin 1.9.11.03 Education tool.
The verified piano ROM is required; the matrix script searches the known
prior workspaces. If it cannot find it, add `-PianoRom <verified path>`.
Keep the release FPGA and previously working MCU binary backed up. The
tracked release binaries in this experimental source tree are still R70B
and are **not** A3.3 payloads.

```powershell
Set-Location C:\AppleIIgsDev_02; git clone --single-branch --branch petar/m11-a3-slot4-export https://github.com/ppuskari/a2fpga_core.git a2fpga-m11-a3-slot4-export; if ($LASTEXITCODE -eq 0) { Set-Location a2fpga-m11-a3-slot4-export; git log -1 --oneline }
```

Build all six placement/routing variants:

```powershell
.\Build-FPGA-Matrix-R70B.ps1 -Profile PhasorSlot -Variant All -Parallel 6 -GowinCli 'C:\Gowin\Gowin_V1.9.11.03_Education_x64\IDE\bin\gw_sh.exe'
```

The script uses fresh isolated clones and copies each new
`R70B-PhasorSlot-PxRy.fs` only after its timing gate. Collect summary.csv,
timing.log, logic/BSRAM utilization and the fresh Gowin log. If no PASS,
stop; do not program. Test the FPGA in SRAM only, not external flash.

The A3.3 timestamp code requires a freshly compiled Stage2 from this same branch;
the usual lab endpoint is 192.168.7.74:

```powershell
$env:A2XBUS_SERVER_IP='192.168.7.74'; $env:A2XBUS_RADIO_IP=$env:A2XBUS_SERVER_IP; $env:A2XBUS_PUBLISH_IP=$env:A2XBUS_SERVER_IP; $env:A2XBUS_REMOTE_ROUTE='1'; .\M4.ps1 Build
```

Do not use the old tracked release binary for this test. Stage2 build output
and manifest must match the actual compiled candidate. Only after review of
both builds, use the existing reviewed **Stage2-only** procedure in
[the release build guide](releases/M13-R70B-BUILD.md#5-safe-upgrade--rollback)
with verified recovery files; no auto flash, Stage1, full erase or address
zero. Keep rollback Stage2. The FPGA stays a volatile SRAM test.

## First IIgs capture

1. With the candidate FPGA/Stage2 pair, use the IIgs control panel's external
   slot setting as appropriate. Set both Mockingboard maps to slot 4; save.
   Select Original audio mode and Save + Apply Audio, check active routing.
   Do not reset or change audio/slot mode while capturing.
2. Prepare the following program in Applesoft **before** arming. It directly
   accesses native Phasor mode ($C0CD) and both VIAs ($C410 and $C480), then
   plays four diagnostic tones and mutes them. This is not a song or full
   Phasor detection routine. It initializes directions and AYs.
3. MCU Audio Config -> PHASOR SLOT TRACE (M11-A3) -> ARM SLOT 4 TRACE.
   Close the overlay, RUN the program, then reopen the menu and FREEZE TRACE.
   Select SAVE TRACE TO STORAGE. Note the exact MBTRACE##.BIN name; files are
   created in the root of storage without overwriting existing captures.
4. The expected controlled sequence contains 129 intended slot accesses,
   actual captured count may differ due to bus cycles. Every AY must show five
   register writes (period low/high, mixer, volume on/off). No FULL, RESET
   INVALID or TIME LIMIT for the initial test. If no capture, verify
   both maps, active Original mode, and PST1 signature before debugging.
   If timeout/full, use a shorter program. Do not claim a complete song.
   Mute local HDMI while listening to host replay to avoid confusion.

```basic
10 POKE 49357,0
20 FOR Q=0 TO 1:B=50192+112*Q:POKE B+2,255:POKE B+3,255:POKE B,0:POKE B,28:NEXT Q
30 FOR C=0 TO 3:GOSUB 900:R=0:V=100+23*C:GOSUB 1000:R=1:V=1:GOSUB 1000
40 R=7:V=62:GOSUB 1000:R=8:V=12:GOSUB 1000:NEXT C
50 FOR D=1 TO 200:NEXT D
60 FOR C=0 TO 3:GOSUB 900:R=8:V=0:GOSUB 1000:NEXT C
70 END
900 B=50192:S=8:IF C=1 OR C=3 THEN B=50304
910 IF C>1 THEN S=16
920 RETURN
1000 POKE B+1,R:POKE B,S+7:POKE B,28:POKE B+1,V:POKE B,S+6:POKE B,28:RETURN
```

## Debian/Pi and Windows

In a fresh Debian checkout (or separate existing checkout of this branch):

```bash
git clone --depth 1 --single-branch --branch petar/m11-a3-slot4-export https://github.com/ppuskari/a2fpga_core.git ~/a2fpga-m11-a3-slot4-export
cd ~/a2fpga-m11-a3-slot4-export/tools/a2xbus && make -C audio test
```

Copy the captured file using your preferred trusted-LAN FTP/SD transfer to
Debian (not the synthetic test fixture). Substitute the exact filename:

```bash
python3 audio/phasor_slot.py MBTRACE00.BIN --events captured-slot4.txt
python3 audio/render.py MBTRACE00.BIN captured-slot4.wav --chips 4
python3 -u a2xbus_audio_replay.py MBTRACE00.BIN --chips 4 --bind 192.168.7.74 --allow 192.168.7.61 --port 48727
```

Use fresh filenames; no overwrites. Keep port 48727 free before starting.
The same Windows M11 Audio direct client and AudioFX R6-R1 relay/receiver
from the M13 guide can subscribe (one listener at a time). No changes to
Windows VST or the PCM protocol are required. Stop the replay with Ctrl+C.

The decoder explicitly requires native mode and a valid VIA initialization
and refuses reset-interrupted, malformed or ambiguous clock-mode captures.
Full/timeout captures are marked partial, and replay emits a warning. Four
AYs are rendered at the existing M11-A2 2x clock; SSI speech and Echo+ are
not synthesized from this raw trace.

## PST1 wire/format contract (local capture, not network)

Eight-byte header: ASCII PST1, status bits [0]=armed [1]=full [2]=invalid
(Apple reset) [3]=time limit [4]=started, count LE16, timestamp code.
A3.3 code 0x88 means a 15-bit LFSR state, seed 1 = time zero,
updated every 8 samples at 44.1 kHz (~181.406 us). The polynomial
x^15+x^14+1 uses left shift and feedback bit 14 XOR bit 13. The host
inverts the complete 32767-state sequence and rejects zero, backward
timestamps and a first state other than seed 1. A3.2 code 16 means
16 samples per tick (~362.812 us); legacy A3.1 code 2 means two ticks/ms.
The new MCU and host support all three.
Records are little-endian 32-bit: bits [31:17] tick, [16] DEVSEL
(or IOSEL write), [15:8] low address byte, [7:0] sampled data (ignored for
DEVSEL). A8 arm, 5A freeze at +4; record index LE16 at +8/+9; four
record bytes at +16..19 only when frozen. A3.3 count capped at 256 and
time at 262136 audio samples (~5.944s) after the first event; it stops
before the LFSR wraps. A3.2 is also capped at 256 and 262144 samples;
legacy A3.1 was capped at 512 records and 16.384s. The A3.3 MCU validates
count and reads only indexes 0..count-1; raw SPI reads outside count but
inside the physical buffer are not bounds-checked by FPGA. The same storage exporter uses the signature to
choose record width; old MBT2 retains 8-byte records.

Host native decoding follows the select behavior of a2picoMb commit
88060ec83ec09886e2a7a769d971124caa3c2a74 (board.c and mb_core/src/mb_core.c):
DEVSEL bit 3 clears mode, low 3 bits set it; mode 5 is native, VIA select
bits 4/7, ORB active-low chip select bits 4/3. The native secondary latch
also establishes primary latch as in that reference. The engine channel
map is AY0/AY2 left and AY1/AY3 right. No claim of exact real Phasor
electrical behavior until physical validation.

## Verification on development host

* Existing native C renderer regression, PST1 four-chip decoder, dual-VIA,
  repeated envelope, malformed capture and stereo PCM tests passed.
* Synthetic PST1 → M11 TCP server: 32 sequential CRC-correct PCM packets,
  both stereo channels active. Existing 16-packet loopback passed.
* Verilator bounded recorder test passed (arm/freeze, time origin, bounds,
  reset, full, timeout). Changed SV files parsed without errors.
* A3.1 isolated Gowin-family RAM inference: 1 SDPX9B. All six actual
  A3.1 placements failed PR0003; no timing results.
* A3.2 Icarus recorder and existing PCM bridge regression passed, including
  timestamp units, bounded capture, timeout, reset, and observer ticks while
  PCM playback is disabled. Python decoder and mocked MCU tests passed for
  both timestamp encodings. A3.2 placement failed as described above.
* A3.3 Icarus recorder, Python decoder/render and C MCU mock tests passed.
  Tests cover full LFSR period and decode, seed, last state, timeout,
  monotonic decoded time, legacy codes and malformed header count.
  No measured A3.3 placement or timing results yet.
* MCU actual export/arm functions compiled against SPI/storage mocks and
  verified PST1/MBT2 exact bytes and batch widths.
* Gowin P&R, BL616 SDK compile and physical IIgs test remain pending.

Next stage after confirming the capture: implement true local mode-dependent
VIA/AY readback and detection, then continuous FIFO draining and live
register transport, with explicit loss/sequence monitoring. No new AY
synthesis or network bus stalls.
