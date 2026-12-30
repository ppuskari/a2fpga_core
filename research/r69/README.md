# R69 — Stripes horizontal beam research (not deployable firmware)

Baseline R66 P0R0 source: `8daa729fef70dc9e686b45161d86574d3e519e0b`.
Hardware capture 14:40:10: red at y198 on x20..300 and y196 at
x340..700; white y206 vs y204. This is a two-HDMI-line discontinuity
inside active text, not just an external border offset. R67/R68 only
change mixed SHR rails; their qualifications exclude pure legacy Stripes.

## Actual emulator trace

Executed the supplied Stripes raster loop from the Demoscene 2mg with
the GS Squared 1.2.0 CPU and IIgs clock harness, phase 129, 7200 frames
(31 complete round trips). Fresh CSV is byte-identical to the earlier
trace, SHA256
`67cae620c269a15b96b6a20d7d3393cccfcfe97b293950766ec42aed025079f0`.
No guest code, ROM, artwork or audio is committed. This is a CPU/clock
instruction-level trace, not a full GS2 GUI/ROM boot.

* 28,796 C034 writes: H9..14.
* 14,356 C022 foreground writes at PC 2060: H18..23.
* 14,440 C022 background writes at PC 206d: H19..24.
* GS2 VideoScannerII::is_hbl() is H<25. These palette writes happen
  before the 40-column visible interval in the emulator's clock model.

## Source seam, reproduced in production renderer

R66 `apple_video_gen` starts from raw hsync and uses live C022 while
emitting text pixels. The first/last writer pixels are measured at
logic ticks 63/2299; a C022 write at H18 changes the palette at native
pixel 238, HDMI x318. H21 -> x358; H24 -> x398. This precisely explains
the fixed mid-beam step, independent of SDRAM.

A simulation-only late-launch treatment uses the existing LowerPlanes
H26 launch phase (1376 logic clocks). First/last writer ticks move to
1439/3675, so all traced C022 writes have settled before pixel zero.
The row extends past raw hsync, which is permitted provided ownership
is held until the next delayed launch and the next C034 is still later.
The quick harness verifies all 560 dots for each of the observed H
values in both directions (12 early cases, 12 delayed cases); every
early case has a source seam, every delayed case is uniform.
The forced timing is not yet a production classifier or top-level edit.

## Full R66 renderer, writer, framebuffer and history

Actual modules compiled with Icarus, interfaces flattened with the
existing replay utility. Text uses a normal/inverse space probe for the
animated component, with real glyph probes outside the beam. Memory
uses a behavioral SDRAM response model; real controller arbitration
is not included in this test. Both HDMI copies of 176 active probe
rows are compared at the edges; native row checks observe every pixel.

| Direction | Launch | Source split rows / 704 | HDMI split copies / 352 | Border vs corresponding active edge mismatch |
|---|---|---:|---:|---:|
| Down, native frame 30 | R66 | 16 | 8 | 0 |
| Down | H26 | 0 | 0 | 0 |
| Up, native frame 150 | R66 | 16 | 8 | 0 |
| Up | H26 | 0 | 0 | 0 |

Each normal test reads 215,040 words and writes 215,040 words (including
warmup). Another delayed case at offset 822000 passed with zero splits,
but that offset does not guarantee a generation crossing.

The result also explains why the R66 border looked stepped: it
correctly follows the two differently colored ends of the *same*
source row. A fixed offset to either border cannot repair that row.

## Independent asynchronous generation seam

The targeted `cross_tb` initializes memory with an old black row and
runs an actual H26 renderer/packer/fetch/line-buffer across the next
red row. All 560 source pixels are uniform. At HDMI phase y45 the
read starts after the first new word has been stored and overtakes
the slower writer. It produces a color change at HDMI x257 on y50
AND y51, owners 0/-1. At y44 phase, all fetched words are generation
0, and both copies have zero changes. This check examines every active
dot of both copies. The old row is deliberately preseeded in simulation
to isolate the collision; it is not a reproduction of the complete
physical frame or a claim that this exact x occurs in hardware.

An independent envelope model over the 7200-frame trace and 12
phase/burst-stride combinations gives R66 ~24,456–24,490 split rows,
mostly same-generation. H26 eliminates all modeled same-generation
splits, but still gives 5–53 cross-generation color mismatches in
1–10 output frames, depending on the phase/stride. The simplified
model does not exhaust all real arbitration schedules.

## Engineering direction

Candidate stage A: reuse the H26 launch for a frame-latched classifier
that qualifies paired foreground/background legacy changes finishing in
horizontal blanking. Keep mixed-frame launch, PLL, SHR, full text,
SuperSprite and R66 observer unchanged for unqualified frames.

Stage B must make the selected palette coherent across an entire
prefetched row, including both borders, without holding framebuffer
generations. A possible approach is to keep foreground/background glyph
identity and compact palette metadata in spare RGB565 bits in qualified
RGB444 text words, latch the row palette from the first fetched word,
decode in the existing unpacker before line-buffer write, and publish
that same border state for both sides. This has no extra memory
transactions or frame leases in principle, but has not been implemented
or verified; mode transitions, arbitrary text/overlay pixels, exact
fallback, controller CDC/timing and resource utilization must be tested.
Do not restore the R65 pixel-path tagging without a new validation.

Alternatively investigate a bounded row-level read/write reservation
using the existing FIFO, but prove the read deadline and FIFO occupancy
under DOC and refresh traffic before considering hardware.

No production RTL or build scripts are modified in this research branch.
Do not generate the six-route matrix until both seams have a simulated
correction. R66 remains the hardware-validated rollback candidate.

## Reproduce

Use Icarus and Python 3 + numpy. The quick tests require no guest image.
```sh
python3 research/r69/quick.py
python3 research/r66/trace.py /path/to/gssquared-1.2.0 '/path/to/Demoscene_P8(3).2mg' stripes.csv --frames 7200 --phase 129
python3 research/r69/phase_envelope.py stripes.csv
python3 research/r69/run.py stripes.csv 30 0 0 out-early-down
python3 research/r69/run.py stripes.csv 30 0 1 out-late-down
python3 research/r69/run.py stripes.csv 150 0 0 out-early-up
python3 research/r69/run.py stripes.csv 150 0 1 out-late-up
python3 research/r69/run.py stripes.csv 30 822000 1 out-alternate-phase
```
