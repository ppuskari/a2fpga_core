# R9B4 playback-only hardware experiment

Based on R9B2 a185f4cff99604e05a3b89bab424222af6b11759. Only the replay target in gs_border_history.sv changes in production HDL. The PowerShell branch lists enable the same Enhanced framebuffer project. Capture, event RAM, clock crossings, row numbering, SHR renderer, framebuffer, audio and bus priorities remain as in R9B2. This is a logical separation using the existing capture coordinates as timestamps. Raw bus timestamps are not added.

## Why use the middle of the line?

In a fresh 420-call GSplus run of S.C.DEMO, 45,446 C034 writes came from PC 000A1E. In all 45,104 adjacent pairs exactly 58 slow cycles apart, the palette-zero word after 11 cycles matched the NEXT border color. This includes pairs across VBL. The low and high bytes arrive at +7 and +11. The VGC generator loads SCB then palette at the start of a row. The border matching that palette should usually be available about 47 to 51 cycles later. Writes between byte fetches can produce intermediate colors. The earlier perimeter score only compared border timestamps with a renderer geometry.

At capture x=448, the final clock for the bin is approximately 2,682 clocks from HSYNC (50.8 slow cycles). The replay cursor advances to that point during the eight preline pixels and holds through both sides of native lines 0 through 191. Normal sequential replay continues for rows 192 through 199, top and bottom. No extra event RAM is used. This deliberately collapses independent side effects on those 192 rows. Dense events can exceed the preline read budget. This candidate is an experiment, not a general solution for all raster programs.

A separate sweep of 20,679 SCB-zero row observations with palette sampled at logic tick 6 found 394 mismatched rows, all in the upper group. The previous frame's border gave 5,208 upper mismatches. The previous or following native row gave 5,854 or 5,660 upper mismatches and 1,017 lower mismatches each. The framebuffer is updated in place while border history uses completed frames. Actual frame age and bus phase remain unmeasured. Watch for direction-dependent movement on the upper bars.

## Reproduction

Run from the repository root with full history, Python 3 and Icarus Verilog 12.

    python3 research/r9b4/run.py 0
    python3 research/r9b4/run.py 1

Mode 0 uses six fresh Cyclo captures. Mode 1 uses eight Split frames selected from 375 complete frames with the expected five markers. Their native rows are 164, 167, 171, 176 and 182. The test runs R9B2 and R9B4 side by side and compares captured events, masks, duplicate copies and protected colors. The VGC generator is adapted by flattening its interface ports. SCB data comes from renderer snapshots for Cyclo. The VGC memory model supplies palette zero from the captured writes, synthetic pixel words and four synthetic fill rows (110 through 113). Mode 1 tests FTA border and mode changes with synthetic VGC memory. The score counts both HDMI copies, x=1..39 and 680..719. It compares palette entry zero on SCB-zero rows to the displayed side sample. It does not assert the actual artwork uses palette zero in every edge pixel. Mismatch totals are printed for inspection.

To regenerate, use the GSplus instrumentation from petar/m10-raster-r9b-measure with the supplied ROM03, audio disabled, RASTER_FAST=1 and stock 2.8 MHz. Run its gshead launcher in run/ with S.C.DEMO. Link mouse.c in place of headless.c with the same object files for the X-MAS disk boot in xmas/ with s5d1 set to xmas.2mg. The mouse sequence assumes matching boot timing. Create test/ and run prepare.py in the parent of those folders. Keep the private inputs outside git.

The test uses 3432 logic ticks per native line, 262 lines and a pixel clock enable every four logic clocks for the VGC. Capture and HDMI replay are staged, with a 2:1 logic-to-pixel ratio during capture. No post-route delays, real SDRAM stalls, continuous frame drift, text glyphs, PAL timing or physical display are simulated. The disabled-SHR test only checks that border replay and foreground release.

## Hardware acceptance

Use the same compiler and P0/R2 as R9B2. Check routing and setup/hold plus zero TNS and 54 MHz logic Fmax before SRAM testing. Preserve the working R9B2 bitstream. Check boot text and colors, Colors by Deluxe fill, FTA and Cyclo. Reject on flashing, glyph corruption, fill streaks or a regression in Split. Compare stationary and moving bars independently.

## Results

[GitHub Actions run 51749858659](https://github.com/ppuskari/a2fpga_core/actions/runs/51749858659) used the following simulation output. The six zero-phase Cyclo frames had 57,828 eligible samples. Left mismatches fell from 6,044 to 624 and right from 2,930 to 640. The +/-26 tick cases are sensitivity checks on frame zero only. FTA passed pixel equality on 794,880 replay samples. Its eligible count is zero because only Cyclo uses the palette comparison.

```
PASS mode=0 phase=0 checked=89120 fill=2560 eligible=9638 L=1132->0 R=560->0
PASS mode=0 phase=-26 checked=89120 fill=2560 eligible=9638 L=1116->0 R=560->0
PASS mode=0 phase=26 checked=89120 fill=2560 eligible=9638 L=1148->156 R=706->160
PASS mode=0 phase=0 checked=89120 fill=2560 eligible=9638 L=1054->156 R=560->160
PASS mode=0 phase=0 checked=89120 fill=2560 eligible=9638 L=1164->78 R=610->80
PASS mode=0 phase=0 checked=89120 fill=2560 eligible=9638 L=1054->156 R=560->160
PASS mode=0 phase=0 checked=89120 fill=2560 eligible=9638 L=1100->156 R=480->160
PASS mode=0 phase=0 checked=89120 fill=2560 eligible=9638 L=540->78 R=160->80
PASS mode=1 phase=0 checked=99360 fill=2560 eligible=0 L=0->0 R=0->0
PASS mode=1 phase=0 checked=99360 fill=2560 eligible=0 L=0->0 R=0->0
PASS mode=1 phase=0 checked=99360 fill=2560 eligible=0 L=0->0 R=0->0
PASS mode=1 phase=0 checked=99360 fill=2560 eligible=0 L=0->0 R=0->0
PASS mode=1 phase=0 checked=99360 fill=2560 eligible=0 L=0->0 R=0->0
PASS mode=1 phase=0 checked=99360 fill=2560 eligible=0 L=0->0 R=0->0
PASS mode=1 phase=0 checked=99360 fill=2560 eligible=0 L=0->0 R=0->0
PASS mode=1 phase=0 checked=99360 fill=2560 eligible=0 L=0->0 R=0->0
```
