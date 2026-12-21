# IIgs lower border experiment R1

Based on micro 2ef710e5888937be10270f9dd6bd9952a13a4e54. Target only the Enhanced framebuffer project. No demo or host software edits.

## What the disk contains

The ZIP member and standalone 819264-byte 2IMG match. The volume directory is empty. Boot block 0 reads block 1 to $0A00 and blocks 7 through 16 to $9000. The decoder at $0A00 expands backward. Run `python tools/xmas_raster_audit.py XMASDEMO.2MG` to reproduce the selected unpacked windows. All disk offsets below exclude the 64-byte header. Scene names are inferred from code, without a running IIgs trace.

* Payload $20A00 expands to 26624 bytes. With inferred base $2000, +$0160 enables scan interrupts ($02 to $C023). +$0EFE polls $C019. The handler at +$1F90 saves banks and direct page, calls $43BC and $4697, restores $C029 to $C1, clears bit 5 of $C032, clears the border and returns with RTL.
* At $43BC the code clears the fast bit in $C036, sets D=$C000, waits for $C02E=$DF, stores $41 to $C029, waits for $E1 and reads $C02F. Comparisons against $46 through $4D and a NOP runway adjust horizontal entry. $4425 begins repeated $64 $34 (STZ $C034 via D). The updater shifts opcode bytes two addresses at a time and inserts $64 or $86 (STX) according to data. Different X values paint the pattern. This is strong evidence for the buildup effect.
* Payload $6E800 expands to 32768 bytes. +$0200 waits on vertical values and emits pairs of border writes. +$0271 waits for $DE, changes $C029 to $41 and performs the $E1 horizontal alignment sequence. Seven indexed loads from $3E00 through $3EC0 in $20 steps feed seven absolute STA $C034 instructions per iteration, for 32 iterations followed by STZ $C034. This is a separate raster effect.
* Under scan_timer's mapping, $DE/$DF indicate lines 188/190 and $E1 indicates 194, each with one line ambiguity. The demo can begin drawing before SHR line 200. $C019 VBL alone cannot reconstruct horizontal phase.

## Scope and tradeoffs

apple_memory_sdram.sv latches $C034[3:0]. scan_timer follows extended bus cycles and corrects using $C02E or tight $C019 polls. It does not decode $C02F. The host already times the writes. framebuffer_writer passes active pixels, while top.sv selects VGC at vsync and supplies live border color independently to sdram_framebuffer. The framebuffer uses a rolling SDRAM surface with line buffers. There is no shared full-frame bank ID to attach to.

R1 replaces only SHR HDMI y=440..479 with captured lines 200..219 doubled. 23 horizontal samples per line cover 720 pixels in 32-pixel bins. The first sample at logic tick 1200 and spacing 96 are initial estimates. Phase and scale require physical calibration. Each bank is a sparse 1024 x 4 region. Three banks use one logical 4096 x 4 array. A toggle handshake publishes a complete lower border at Apple vsync and adopts it at HDMI y=480. A late reader causes a dropped update. The last valid border can persist through missed frames or briefly reappear on SHR re-entry. The border can lag active content. It is internally coherent, without an exact active-frame match.

No change to SDRAM traffic, VGC source selection, clocks, audio RTL or VDP priority. R1 cannot reproduce a legacy/SHR mid-line switch or replace active lines 188..199. Top and side borders remain live. Do not treat this as a complete split-screen fix.

## Repeat tests

Run from the checkout root on Linux with Icarus and Verilator installed.

```sh
iverilog -g2012 -s gs_border_tb -o /tmp/gs_border_tb hdl/video/gs_border_history.sv tests/gs_border_tb.sv && vvp /tmp/gs_border_tb
verilator --lint-only hdl/video/gs_border_history.sv
```

The bench drives synthetic timing and known colors. It does not run the demo, exercise the entire HDMI path or model analog timing. Compare with the same unchanged disk on hardware. Observe the lower 40 HDMI rows for several minutes at both scenes. Check the active area above that band separately. Check static borders and console entry/exit, 3200-color rendering, then NTP at 20 MHz and Native DOC publication with CoGS. Record drift, fixed offset, tearing and missing rows separately. Return to the known working micro image on any regression.
