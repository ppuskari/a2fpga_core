# R9B Synchro Cyclo cycle-level investigation (2026-12-24)

Research-only branch based on R9A7 (42885edc66efc348ebfc85476a406cfb81e8bcb3).
No production HDL or build whitelist changes. The proposed window is a simulation trial only.

## Measurements

Executed the user-supplied Synchro Cyclo executable in headless GSplus/KEGS 1.38, with the supplied ROM03. The launcher initialized the ROM, loaded the ProDOS SYS executable at $2000 and transferred control to it; it did not boot the original disk through ProDOS. Audio disabled. GSplus set to stock 2.8 MHz mode, not ZipGS. Timing is the emulator's 16-fractional-bit native-cycle clock, 65 cycles per native line and 262 lines per NTSC frame.

* Long run: 3,600 emulated frame calls, 468,386 C034 writes at PC $00:A1E (3,522 frames containing border writes; the introduction loads and prepares the scene).
* Extra-instrumented 420-call run: 45,446 writes at same PC; 44,763 consecutive intra-frame intervals of exactly 58 cycles, 45,446 matched palette-low writes +7 cycles; 45,445 matched high writes +11 cycles.
* The executed delay subroutine at $0CE9 contains 20 DEX/BNE iterations. See asm-results.txt for the measured instruction table; total loop = 58 native bus cycles, not 58 CPU instructions/cycles.
* One initial C019 poll sequence (958 reads); no recurring horizontal or vertical counter polling in the captured active sequence. The demo sets scan-interrupt bit ($40) in SCB $E1:9DB1, native line 177, and enables scan IRQ with C023. The IRQ trace captures 341 IRQs at line 177, one at line 192 during initialization. IRQ to acknowledge C032 = 136 or 136.571 native cycles, IRQ to first C034 = 182 or 182.571 cycles. Do not directly treat C032 as the IRQ scanline.
* C02B was read once as $08. The demo text states the first cycle works in 50 and 60 Hz. This trace does not demonstrate a change of hardware refresh rate; the emulator is fixed 262 lines.
* At stock speed a border/SHR palette event advances relative to the start of a line by -7 cycles every iteration (58 vs 65). Palette byte updates are intentionally staggered. Both left/right transitions can cross their distinct windows and the palette fetch point. A blanket native-row delay is not a valid general correction.
* R9A7 side capture is nominally 40 pixels at 16/53 pixels per logic clock: about 132 clocks, or 2.5 native cycles; GSplus comments model each side as four cycles. R9A7 left begins at clock 1200 (~22.73 cycles), right closes at 132. Trial: left starts 1109 ticks, right closes at 211, 10/53 side stepping, 16/53 center stepping. This does not change row indices or alter the existing vertical timer.

## Icarus Verilog replay

Actual R9A7 RTL and trial derived from it were simulated with six full frames from the extra-instrumented trace. Provided ideal hsync origin and 3432 logic clocks per native row; this does not model the physical bus CDC, capture latency, SHR pixel pipeline, external RAM or Gowin timing. Compare only first HDMI copy of native rows 0..199, sides x=1..39 and x=680..719; x=0 excluded because existing look-ahead. The native event window positions are reference models, not physical measurements.

Under GSplus's documented nominal geometry (left 21..24, right 0..3 on following native line), mismatches drop 134 -> 18 (86.6% reduction). Under the emulator renderer's effective integer mapping (left 22..25, right 2..5), mismatches 235 -> 211; left gets worse, right improves. This sensitivity is why the trial should **not** be promoted without measuring physical phase. See score-results.txt.

The prior FTA Split Demo fixture was also replayed against both modules: identical 24 events and identical visible side-row counts (lines 368/369, 374/375, 382/383, 392/393, 404/405). This is a regression result for that fixture only, not full Colors or P&R validation.

## Reproduce locally

Provide your own GSplus source archive, ROM03, and extracted S.C.DEMO ProDOS SYS file. No ROM, demo source, music, disk image, or copyrighted executable is stored here.

1. In a pristine GSplus source tree, run `bash build_headless.sh /absolute/path/to/gsplus/src`.
2. In a separate run directory place your ROM03 as `ROM` and the extracted SYS file as `S.C.DEMO`. Touch `config.kegs`. Run `RASTER_FAST=1 /absolute/path/to/gsplus/src/gshead`. It produces raster.csv, instructions.csv, irq.csv, palette_lines.csv, and periodic PPM screenshots. Exact boot/init phase depends on machine configuration; use only complete measured loops. The driver captures 420 calls to run_16ms; there is an initial setup interval before the first active frame.
3. `python3 /path/to/analyze_instructions.py /path/to/run`. This is the executed-instruction timing analysis, not a static CPU frequency estimate.
4. From a clean output directory with Icarus 12.0 installed: `bash /path/to/replay.sh /path/to/run/raster.csv /path/to/r9a7/hdl/video/gs_border_history.sv`.

## Next hardware decision

Keep R9A7 as golden. Measure physical extended-cycle phase against left/SHR/right transitions and SCB IRQ source; check event ordering for C034, paired palette writes, and the framebuffer's SCB/palette latch point. Use existing diagnostics or a narrowly scoped capture, not another whole-row delay. Consider a side-only phase/window calibration first. Do not lock the timer blindly to C032 (ROM and IRQ service introduce measured delay). Do not change SDRAM, bus priority, audio, fill handling or production timing constraints during this research.
