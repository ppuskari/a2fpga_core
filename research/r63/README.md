# R63: Stripes right-edge replay trial

Base: **77170406f36e4ec2a2042eaef5c7a58f357cf743** (hardware-accepted R62B Standard P1R0).
Only the border-history RTL changes. The R62B PLL-displaced text frame,
rightmost LowerPlanes glyph, SHR gradient, line markers, and Cyclo override are
not modified. No new RAM, memory port, clock or timing constraint is used.

## Instruction-level measurements

The user's Demoscene_P8(3).2mg (SHA256
f548164ceada582f2bec53d6db6ffd319b4d02f6eb5c3e2dc294ec03c54ab1af) contains
a ProDOS STRIPES/STRIPES system file, load address $2000, length 1331.
The actual raster loop is entered at $2025 (past the ROM text initialization).
Run the unmodified GS2 1.2.0 65816 emulation-mode CPU core and NClockIIgs at
2.8 MHz, with the original GS2 vertical counter encoding and NTSC 262x65
timing. A minimal MMU and scanner feed text/border I/O and blank keyboard.
The full GS2 AppImage was started using ROM01 and the actual disk, but its
debug socket was denied by the environment; this is **not** a full-ROM boot
trace or physical bus measurement. The headless harness executes the actual
demo instructions, including polling, counter updates and reversal.

Five initial clock phases (0, 1, 17, 64, 129 CPU cycles), 260 native
frames each, including both travel directions:

| PC | Access | Writes | H (slow cycles, I/O handler entry) | Native line |
|---|---|---:|---|---|
| $2052 | STA $C034 (border) | 5,180 | 9–14 | all even |
| $206D | STA $C022 (background) | 2,920 | 19–24 | all even |
| $2060 | STA $C022 (foreground) | 2,260 | 18–23 | all even |

The four border transitions per pass are four native rows apart. The
background pass moves two native rows per iteration; the other pass moves
two rows in the opposite direction. The upward foreground phase restores
white foreground when the border returns to black. There are no NEWVIDEO
or SHR pixel writes in the traced raster loop. This is legacy 80-column
text palette animation, not SHR.

The R62B perimeter captures the preceding right edge during the first
132 FPGA clocks (about 2.5 slow cycles) and starts the current left edge at
tick 1194 (about H22.5). Measured C034 changes lie in the intervening
blanking window; on an ideal trace they are captured at x=0 of the current
line. That proves the demo does not deliberately write a later right-edge
color. The previous trace also establishes that the legacy text generator
starts before the C022 writes and samples live palettes, and the SDRAM
and perimeter generations are independently handed off. The emulator
does not reproduce the actual HDMI/framebuffer phase or explain the
physical intermittent offset alone.

## Candidate

Based on the hardware report that the right side is generally one native
row low, peek at the already-prefetched **next native row, x=0** event in
the right 80 pixels, only inside the active legacy text height. Advance
the right-side transition by one row (two HDMI scanlines), without
consuming the event or changing the left/top/bottom, current state,
duplicate-row cursor, or existing three-row background delay.

Qualify only completed frames with at least two sequential C034 then
C022 changes, linked to foreground or background, with no unpaired
change, no C034 visible-area write, and no live SHR anywhere in the frame.
The qualification travels with the captured bank. Ordinary text,
unlinked border effects, LowerPlanes mixed frames, and full SHR retain
R62B replay. Other programs with the exact same paired blanking pattern
can also qualify; no executable address or color sequence is used.
The one-row advance is a deliberate hardware-trial calibration, not
an assertion GS2 proved the physical FPGA phase.

## Reproduction

The demo disk and GS2 source archive remain external. From repository root:
```sh
python3 research/r63/trace.py /path/to/gssquared-1.2.0 '/path/Demoscene_P8(3).2mg' /tmp/stripes-trace
python3 research/r63/replay.py
```

The fixture contains only derived register timing and data, not demo code.
The Icarus bench drives captured timing through the production history,
with +1 slow slot for I/O completion. It verifies both HDMI copies, left
and right borders, top/bottom, the background shift, and rejects mixed
SHR, independent border and full SHR frames. R62B reference simulations
for frame 30 and 150 retain the previous symmetric border; R63 changes
only the right at four transition rows. The existing R5 history, capture,
overflow, Standard/Left1/Native320/Native640 edge benches also pass.
The CPU trace is not a framebuffer synchronization or post-route test.

## Windows build

Run the separately numbered matrix; all six original placement/routing
pairs are retained, with P1R0 queued first. PowerShell 7 syntax checked;
Gowin routing and physical RGB/HDMI verification remain outstanding.

```powershell
Set-Location C:\AppleIIgsDev_02 && git clone --single-branch --branch petar/m13-video-r63-stripes https://github.com/ppuskari/a2fpga_core.git a2fpga-m13-video-r63-stripes && Set-Location .\a2fpga-m13-video-r63-stripes && pwsh -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\Build-FPGA-Matrix-R63.ps1 -Profile Standard -Parallel 6
```

Use a timing-clean R63-Standard-P1R0.fs via volatile SRAM first. Compare
three complete Stripes traversals against native RGB, especially the
right border at both turning points; verify LowerPlanes numeral 3,
italic gradient, blue SHR borders, Synchro Cyclo and cold boot text. If
the right side is now high, or still changes alignment with motion, do
not increase the offset blindly. The remaining issue then needs a
shared frame-generation/row-palette capture and hardware bus-phase trace.
