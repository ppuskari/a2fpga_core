# IIgs perimeter R2

Experimental FPGA only. Preserve the known working micro image and test in volatile SRAM. Keep the MCU, Apple disk, Windows receiver and Debian services unchanged.

## Hardware evidence from R1

The menu photos show a green/white duplicate above the main area and then along both sides. The Split Demo blue/white/red side bands move downward independently of the ticker. R1 used live color outside the bottom 40 HDMI lines. That explains how one Apple effect can appear twice. The lower pattern itself remains coarse.

A cold boot also shows cyan text on CoGS and the IIgs Control Panel. The panel explicitly says White, Medium Blue, Medium Blue. This is an unresolved hardware regression. It precedes the demo. R1 did not change the text palette or C022 latch. No claim that R2 fixes the colors.

## R2 changes

All SHR perimeter pixels use the displayed bank after a valid capture. Active x=40..679 and y=40..439 remains untouched. Sides use separate samples at ticks 1200 and 3312. Each top line uses one sample at tick 2256. Lower bins retain R1 timing. Blank lines 220..241 are omitted from storage. Top lines 242..261 wrap above line zero. The address map stays within three 1024-nibble banks and one logical 4096x4 memory. New build allowlist includes petar/m10-raster-r2.

A new bank requires an ordered sweep of 262 lines. If scan_timer corrections repeatedly skip lines, updates may freeze or replay may never engage. Check this explicitly. HDMI adopts all edges together at y=480. R2 does not implement exact active-frame association, mid-line C029 switching, or horizontal detail across the top. One color per side per line cannot reproduce transitions inside a side margin.

## Tests

From repository root on a host with Icarus, Python and Verilator:

```sh
iverilog -g2012 -s gs_border_tb -o /tmp/r2 hdl/video/gs_border_history.sv tests/gs_border_tb.sv && vvp /tmp/r2
verilator --lint-only hdl/video/gs_border_history.sv
python3 tests/gs_text_check.py > /tmp/colors.sv && iverilog -g2012 -o /tmp/colors /tmp/colors.sv && vvp /tmp/colors
```

The color test extracts the latch, palette values and RGB conversion functions. With ideal storage F6 yields RGB F7F3F7 on 2020F7 and border 6 yields 2020F7. It excludes actual bus sampling, SDRAM, physical routing and the display. The test for all 256 register values verifies that C034 writes leave C022 unchanged.

## Physical checks in order

1. Before the demo, compare the same Control Panel screen with micro and R2 on separate cold boots, same DIP switches, cable and monitor. White text and matching blues are required. A mismatch blocks promotion.
2. If wrong, enter the IIgs monitor from BASIC with CALL -151. Try C022:F0 (white on black), C022:0F (black on white), C022:F6 (restore white on medium blue), one at a time. Leave C034 alone. Note whether explicitly rewriting F6 restores matching colors. The monitor test changes display colors temporarily. Use the original screen for the cold boot comparison.
3. Watch the menu for top duplication and scrolling fragments. In Split Demo watch whether the blue side bands stay level with the ticker and whether bottom animation continues. Record a fixed offset separately from drift or frozen updates.
4. Recheck 3200-color SHR, NTP at 20 MHz, Native DOC publication with CoGS and console entry/exit. No release tag until physical checks pass.
