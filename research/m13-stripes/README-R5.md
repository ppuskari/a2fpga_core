# R5 · ROM 01 video lab

Use a Tang Nano 20K on the a2n20v2 Enhanced board in the IIgs configuration. Keep a native RGB monitor attached as the reference. Program **volatile SRAM only**. Leave the BL616 and FPGA flash unchanged. Cold power cycling returns to the installed flash build.

## First comparison

1. Start with **Standard** at stock ROM 01 speed. Check cold boot text and open and close the MCU console. Load the separate ProDOS test disk and launch **GSLANG.SYSTEM** from the file selector. It writes the display and soft switches only. The system identification call checks for a IIgs.
2. Compare the two symbol rows, the MouseText row and the long title rule. Record the displayed hex byte at the top and any column that disagrees with RGB. The test starts in US 40-column mode with the alternate set enabled.
3. Press **R** for a stationary raster ruler. Compare the stripe edges at the left, center and right with RGB. Press **I** or **K** once per step and let both displays settle. A step changes the phase by one vertical counter unit, or two native rows. **B** toggles independent border-only playback. Return with **Esc**, then use **Esc** again to quit. This provides a steady reference for distinguishing an edge displacement from a moving-image delay.
4. Run Stripes for three full traversals. Compare both directions, the turnarounds and the top and bottom crossings. In TheLowerPlanes check the left and right edges separately, particularly where the text meets the center. Compare **Left1** at the same spot. Keep Standard unless the one-row change improves the image without a new error.
5. Recheck FTA X-MAS Split, Colors by Deluxe, Synchro Cyclo and 3200-color screens. Check DOC playback during a busy scene. Repeat on ROM 03 separately. The existing Videx and bus readback changes inherited from R4B still warrant II Plus and IIe hardware checks.

| Key | Test |
|---|---|
| 0, 1, 2, 3 | US, UK, French, Danish |
| 4, 5, 6, 7 | Spanish, Italian, German, Swedish |
| Space | Toggle LANGSEL bit 3 with the bank held |
| W | 40 or 80 columns. Labels occupy main memory. Patterns exercise both main and auxiliary text |
| M | MouseText or flash |
| R | Enter the raster ruler |
| I, K | Step the ruler up or down |
| B | Toggle linked background and independent border |
| Esc | Leave ruler or exit the chart |

## What changed

The Enhanced framebuffer now snoops qualified writes to $C02B. ROM 01 at $FFB79C and ROM 03 at $FFBC3C set the switch with TSB after ORA #$08. This matches MAME's localized display selection and differs from the polarity described by an early firmware draft. Bit 4 is preserved by the test. This remains a 262-line NTSC implementation.

Flash and ALTCHAR resolution still happen before lookup. The $80–$9F normal uppercase aliases reuse $C0–$DF, freeing 32 slots in the original 2 KiB addressable footprint. The stock ROM file is unchanged. The Enhanced path consumes one block RAM for the font. The IIgs $46 return and $47 rule follow the Hardware Reference figure. The rule uses rows 0, 2, 4 and 7. The regional artwork is hand drawn and requires RGB comparison. The supplied system firmware archives do not contain the Mega II character generator. In the built-in artwork uppercase and lowercase O with umlaut share a pattern.

The event reader fetches the next entry on the same clock as consumption. Consecutive changes can now appear on neighboring pixels. Dot zero comes from the last blanking clock, accounting for the HDMI pipeline. The default preserves the three-row R4B adjustment on qualified linked background text frames. Capture still has three banks of 256 changes each. Incomplete, out-of-order or overflowing captures do not replace the last valid frame. The single SDRAM image and independent perimeter handoff can still be a frame apart. A timing pass cannot establish RGB alignment.

## HDMI profiles

All builds keep 720×480p, the 27 MHz pixel clock and the existing HDMI audio path. Positions below are zero-based inside the digital signal. For visual comparison, turn off overscan and monitor zoom.

| Profile | Active SHR rectangle | With borders | Intended use |
|---|---|---|---|
| Standard | 640×400 at (40,40) | 720×480 | First choice for 320, 640 and mixed scanlines |
| Left1 | Same | Same | Delay the 40-dot left edge by one native row across the 200 active SHR rows. Right edge and text stay unchanged |
| Native320 | 320×200 at (200,140) | 360×240 at (180,120) | Retain the first of each doubled pixel pair. A 640 line loses alternate dots |
| Native640 | 640×200 at (40,140) | 720×240 at (0,120) | Preserve every 640 dot. A 320 line remains horizontally doubled |

The native views are fixed experimental profiles. They bypass the Cyclo side approximation and vertical scanline dimming in SHR. Both keep text, console and Videx at their existing sizes. A monitor may stretch a 480p signal. Horizontal and vertical proportions can differ from analog RGB. A mixed 320/640 screen uses a single canvas in each profile. No mode renegotiation occurs during a demo.

Native320 halves the writer and reader width. Native640 halves the line time. Its revised reader can queue another two-word request as soon as the first word returns, while the prior burst drains. Under write FIFO pressure it waits for the normal gap. The SDRAM controller and its two-word burst length are unchanged. The synthetic memory model does not simulate every arbitration or refresh delay.

## Reproduction

Use a clean clone of `petar/m13-video-r5` and PowerShell 7 with the existing verified piano ROM. The matrix checks the current commit out into six separate directories, applies the requested profile, runs ROM preflight and generates the Gowin Tcl from the framebuffer project. It feeds Tcl on standard input, records the fixed stamp, shows progress and exports a CSV. Only fresh images meeting the endpoint, Fmax and TNS checks are copied to the run root. Use the images in that root only. Older files under the repository's impl directory are not R5 deliverables.

```powershell
.\Build-FPGA-Matrix-R5.ps1 -Profile Standard
```

Choose Left1, Native320 or Native640 in place of Standard for another six-route sweep. Use `-Parallel 2` for limited memory. Use `-PianoRom` to supply the full local file path when automatic lookup fails. The optional `-MegaII` argument accepts a local 16 KiB 344S0047 character dump matching MAME's identifier. It repacks localized differences in the temporary build clones. The importer was exercised with synthetic bank data. Physical dump validation is outstanding.

Run the RTL tests from the repository root with Python 3 and Icarus 12. The runner flattens the two interface ports for Icarus and extracts small control sections from the production sources. It runs the original history bench, back-to-back events, overflow and recovery, the text ROM matrix and the line-fetch FSM with modeled burst responses.

```sh
python3 research/m13-stripes/r5_test.py
```

Build the separate diagnostic disk with ca65 and ld65 on PATH, then check it with py65. The builder requires the pinned 8 MiB A2MEDIA image and a new output name. It preserves the base image.

```sh
python3 research/m13-stripes/gslang_disk.py R5-GSLANG.po
python3 research/m13-stripes/test_gslang.py R5-GSLANG.po
```

References include the [Apple IIgs Hardware Reference, Appendix C](https://downloads.reactivemicro.com/Apple%20II%20Items/Documentation/Manuals/IIgs/IIgs%20Hardware%20Reference.pdf#page=139), [MAME character decoding](https://github.com/mamedev/mame/blob/master/src/mame/apple/apple2video.cpp) and [Mega II dump identification](https://github.com/mamedev/mame/blob/master/src/mame/apple/apple2gs.cpp).
