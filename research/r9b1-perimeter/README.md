# R9B1 — IIgs perimeter horizontal geometry (2026-12-24)

Hardware-test candidate derived directly from the R9A7 golden source
`42885edc66efc348ebfc85476a406cfb81e8bcb3`. Independent from the research
branch `petar/m10-raster-r9b-research`, which contains the GSplus patch and
Cycle analysis.

## Design delta

Only production HDL changed: `hdl/video/gs_border_history.sv`.
* FIRST_TICK: 1200 -> 1125 logic clocks from the extended-cycle origin.
* Right capture: 132 -> 212 clocks (4 * nominal 53).
* Accumulator: 10/53 pixel per logic clock over the 40-pixel side regions,
  retaining 16/53 over the 640-pixel central region. A constant tick comparison
  selects rate, avoiding a feedback comparator on cap_x. No extra registers,
  RAM blocks, CDC stages or capture/replay buffers.
* Native line index/right-to-previous-line assignment, frame handshakes,
  event order, vertical lock, SCB/palette generator and SHR enable unchanged.
* No changes to audio, SDRAM, bus priorities, text mode logic, timing constraints,
  frame buffer or MCU. Build script whitelist and framebuffer project mapping
  allow R9B1.

The 1125 phase is a measured replay compromise, not a measured native bus
phase. Multiple left placements (1109, 1119, 1122, 1125, 1135, 1162) and right
placements (0, 26, 53, 79) were simulated. This selection improves total
errors against both reference models. The right starts at the original
extended-cycle edge, preserving the R9A7 row boundary convention.

## Executed tests — Icarus Verilog 12.0

Six complete captured Synchro Cyclo animation frames, R9A7 vs final R9B1.
The test included top/bottom full width, left/right active sides, and both
HDMI output copies for each native line. Excludes x=0 because the R9 lookahead
preline is not represented as an active pixel in the harness.
Native rows -20..219, x=1..719 where border replay applies.

| Metric | R9A7 | R9B1 |
|---|---:|---:|
| Nominal horizontal phase, entire perimeter mismatch pixels | 632 | 512 |
| Alternate effective GSplus timing convention, entire perimeter mismatch pixels | 1156 | 972 |
| Nominal horizontal phase, side-only mismatch pixels | 134 | 45 |
| Alternate effective timing convention, side-only mismatch pixels | 235 | 184 |
| Replay events, total six frames | 302 | 302 |
| Doubled-HDMI copy inconsistency | 0/267360 | 0/267360 |
| Invalid frame / overflow at capture | 0/6 | 0/6 |
| FTA fixtures (8 across uploaded capture), identical measured side rows to R9A7 | 8/8 | 8/8 |

Tradeoffs: nominal top margin 245 -> 276 mismatches, alternate effective left
side 34 -> 53, despite both aggregate metrics improving. Neither reference
measures physical Mega II phase. These are controlled single-module replays
with ideal hsync and no VGC, SDRAM, or physical bus timing model. They do not
prove complete HDMI alignment, fill-mode correctness, or FPGA timing closure.

To reproduce, use the private trace CSV generated using the R9B research
branch's instructions and run its compare.py to generate stim0..5.txt.
Run `python3 prepare_fta.py /path/to/split-fresh.csv` in the same temporary
directory to generate fta0..7.txt. Invoke `bash run_replay.sh /path/to/r9a7/hdl/video/gs_border_history.sv /path/to/r9b1/hdl/video/gs_border_history.sv`.
The traces and executable demo/ROM are not included in the repo.

## Hardware acceptance

Build Enhanced FB using the same known-good Gowin installation and P0/R2
options used for the R9A7 deployed baseline. Inspect full setup/hold timing,
TNS and 54 MHz Fmax; zero unrouted nets. Do not program an unverified result.
Load volatile FPGA SRAM only, retaining known-good R9A7 flash.
1. Verify cold boot text background and white foreground.
2. Synchro Cyclo title and animated bars: compare left/right sides and full
   upper/lower border to corresponding SHR changes throughout animation.
3. FTA X-MAS Split Demo: native row alignment unchanged, scrolling text clear.
4. Colors by Deluxe: 3200 mode, fill mode, full border, no snow/static or tearing.
5. Existing DOC audio and PCM/plugin chain unchanged audibly.
If alignment remains, measure or calibrate one horizontal phase separately
rather than changing vertical line numbering or memory timing. No blind
C032-based interrupt lock: IRQ service latency is large and variable.

Gowin P&R and hardware testing are pending on the user's workstation.
