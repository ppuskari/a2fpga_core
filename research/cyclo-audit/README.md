# Synchro Cyclo border timing audit

Research branch from R9B2 a185f4cff99604e05a3b89bab424222af6b11759. This branch changes no board HDL, bitstreams, build scripts or constraints. The objective is visual continuity with the SHR background on HDMI. An exact reproduction of the native border write times can show different colors on the two sides of the same row.

## What ran

I ran the extracted S.C.DEMO SYS in an instrumented GSplus/KEGS 1.38 C engine with ROM03, stock 2.8 MHz setting and audio off. The headless harness initialized for 90 calls, started the executable directly at $2000, then ran 1,200 calls to run_16ms. This covers the observed execution, including the ROM interrupt path. It does not exhaust every possible demo state or boot through ProDOS. BORDER.S belongs to a separate program.

The run logged 14,392,813 instruction fetches, call and return edges, scan interrupts, relevant I/O, SCB and palette stores, writes to the outermost bytes of SHR rows and GSplus renderer samples. calls.csv groups the observed control transfers by opcode, source and next PC. It includes repeated emulator block moves in the instruction stream, but only subroutine calls, jumps and returns are tabulated. The logged SYS SHA256 is f6c61de4688060c2cf3fbc83f7d54f660beb4f9d39f37b634edac55842f79562.

All row numbers below start at zero. The measured emulation is 262 lines of 65 native cycles. $C02B was read once as $08. There is an initial $C019 polling sequence and no recurring $C02E/$C02F synchronization in this trace. Compatibility with two refresh rates does not demonstrate simultaneous rasters. This run cannot characterize PAL.

## How the demo paints

* The program enables SHR ($01:C029 = $A1) and sets the scan IRQ bit in $E1:9DB1 ($4A on row 177). One initialization interrupt was on row 192, then 1,121 on row 177. ROM $FF:BDAD calls $E1:0028, which jumps to $00:0A0E. $0A13 clears bit 5 via $C032. $0A18 calls the initial delay at $0CE1.
* Exactly 46 native cycles after each acknowledgment, $0A1E stores the current $0D00,Y color in $C034. The regular bursts start on line 179 at cycle 53 or 54. $0A22 selects the following entry. Tables at $0E00 and $0E10 provide its low and high RGB bytes. $0A29 writes $E1:9E00 at +7 and $0A30 writes $E1:9E01 at +11. $0A34 calls $0CE9 for 20 DEX/BNE iterations. Y advances through 0..132.
* 149,186 border writes form 1,121 complete bursts and a final 93 writes. All 148,064 within-burst intervals are 58 cycles, including those crossing frame wrap. Every completed pair at +11 matched the RGB444 of the next border write. There were only 57,350 changes between successive writes. A change-only event list loses the clock of the loop.
* The IRQ builds the next table after the timed loop. $0A3C..$0A4C rotates a 78-byte sequence. $0A8A and $0A8D write 16 entries into slots 19..34 and 67..82 in opposite directions. $0A51 clears from $0DA4 down through $0D54. The two passes at $0A62 and $0A76 insert 19-entry ramps from $0E33 and $0E20 at $0D54 plus their moving offsets. The offsets initially run 0 to 29 and 29 to 0, then reverse. The order of the passes changed 25 times. They overlapped in 761 of the 1,121 updates. The last store wins. Offsets also pause or take larger steps later. The demo does not run one routine for each side.
* motion.csv ties each upper display frame to the prior IRQ table update. Reapplying these stores in execution order, with zeros in the gaps, matched all 127,754 subsequently observed slots 19..132, including the captured part of the last burst. This checks table construction against the subsequent bus writes, not an independent emulation of the movement generator.
* Slot 84 lands on native row 254, slot 93 on row 0 and slot 132 on row 35. One table step moves a transition by 58/65 of a line. Each successive write arrives seven cycles earlier within the next line until it wraps. The two sides sample different times. The R9B2 history records the right side against the preceding row, which is consistent with this geometry.

## The lower-left edge

The scroller moves pixels independently of the color loop. At $0C0B a block move shifts 158 bytes by two bytes toward the left. $0C82 writes incoming data on the right. Each outside byte of rows 185..191 was touched 582 times per edge. The first and last nibbles were sometimes white (412 left and 502 right samples). Extending the literal outermost pixel would smear letters. Both outside nibbles of rows 0..55 were zero throughout.

The 1,119 complete observation frames used palette 8 on rows 184..192. Its background entry at $E1:9F00/01 stayed $009. The loop continued updating palette 0 underneath. Rows 179..183 and 193..199 select palette 0. The earlier R9B4 comparison only scored SCB zero below row 192. It missed this entire palette-8 region and the return to palette 0. R9B4 held the midline color through row 191, then switched back to chronological border replay at row 192.

| Native row | HDMI y at 40 + 2r | Early SHR background | R9B4 at measured 58 cycles, L / R | R9B4 at synthetic 60 cycles, L / R |
|---|---|---|---|---|
| 180 | 400–401 | 6AF | 6AF / 6AF | 6AF / 6AF |
| 181–182 | 402–405 | 22F | 22F / 22F | 22F / 22F |
| 183–190 | 406–421 | 009 | 009 / 009 | 009 / 009 |
| 191 | 422–423 | 009 | 22F / 22F | 009 / 009 |
| 192 | 424–425 | 009 | 22F / 22F | 22F / 22F |
| 193 | 426–427 | 6AF | 6AF / 6AF | 22F / 6AF |
| 194 | 428–429 | 000 | 000 / 000 | 6AF / 000 |

The early SHR column uses a modeled palette response at logic tick 6. At 58 cycles the lower pale blue write (slot 15) lands on row 193 at cycle 13/14. In the synthetic test only the period changes to 60. Slot 1 slips two cycles, but slot 15 slips thirty. It now lands at cycle 43/44, after the left window and before the right. Black arrives at 38/39 on row 194. The late left stripe therefore persists for exactly one native row. The earlier blue line still matches. This demonstrates sufficiency, not the cause on a physical IIgs. Many combinations of bus phase, cadence, frame age and read latency can create similar symptoms.

GSplus itself does not draw a seamless reference. In all ten actual PPM snapshots the inner edge at row 193 was black while both sides were $6AF. The inner top highlight was on 179, the right on 180 and the left on 181. See pixels.txt. Renderer snapshots are batched and cannot substitute for the palette read used by the FPGA.

## Matching the background on HDMI

Define B(t) as the IIgs RGB444 lookup of the latest $C034 low nibble. For the measured 58-cycle loop, at a palette-0 read time t the matching word is

    (B(t + 47) & 0xF00) | (B(t + 51) & 0x0FF)

The offsets are the loop interval minus the measured high and low byte delays. This is a delayed trace reconstruction. It cannot look ahead on a live bus. At other periods the offsets change. The palette-8 reference uses its own initialized background. A single 4-bit index cannot reproduce all the mixed words seen between byte writes.

* At tick 6, the center sample missed 1,334 of 62,664 upper observations. All 1,334 references were outside the fixed 16-color LUT. Two timed samples matched every upper row. Taking the same prediction one frame late missed 16,849 of 62,608 upper observations. Both rising and falling motion were affected. The experiment does not establish the board's frame age.
* In the lower 184..192 region, the center sample missed two rows per frame, or 2,238 observations. The palette-aware prediction matched. It also matched 179..183, 193..194 and 195..199. The five tick sweeps are in score.txt. This is a background comparison and excludes glyph pixels from the target.
* The [Icarus run](https://github.com/ppuskari/a2fpga_core/actions/runs/51772397528) uses R9B2 and R9B4 history RTL and the VGC generator with flattened ports. Six measured Cyclo frames plus two phase perturbations of the first frame cover both HDMI copies of rows 0..55 and 179..199, x=1..39 and 680..719. Across 97,328 side positions the historical outputs disagreed with the modeled background 14,998 times for R9B2 and 7,010 for R9B4. The testbench reconstruction had zero disagreements. These are repeated comparisons of one predicted RGB word per row. The reconstruction is a scoreboard, not a new HDMI output circuit. Palette 8 is initialized to the observed constant on both sides of the check.
* Eight archived FTA Split fixtures kept identical historical border output. The tests check identical capture RAM, masks and duplicate rows, four synthetic fill lines and replay release on SHR exit. They use ideal 3,432-tick rows and a simple memory response. They omit SDRAM contention, actual text glyphs, physical clocks, continuous concurrent scanout and place and route. They do not clear the prior text, fill or red-spray regressions.

## Capture and playback recommendation

1. Keep R9B2. Observe writes at the qualified data strobe in apple_memory_sdram.sv before change suppression. Include $C032, every $C034 including repeated values, $C029, the qualified auxiliary SCB and palette writes, and their line-relative tick. The board derives E1 from aux_mem_r or m2b0. Use its existing qualified writes and byte enables. A software PC and a 24-bit bank address are not available as direct triggers.
2. Use the $C032 acknowledgment as a provisional anchor. Buffer the start, check the first $C034 and verify several successive palette-byte pairs against the following border colors. detect.py identified all 1,122 starts and 1,121 complete bursts. Eight FTA controls failed even with simulated matching palette writes and an initial acknowledgment. The bounds are test hypotheses. A production detector needs timeouts and mode gating. Three pairs arrive too late for the top stripe unless the start is retained. Never use the acknowledgment to reset scan_timer.
3. On hardware, measure the first and sixteenth strobes and the individual intervals. With the same starting phase their separation is 870 cycles in the measured trace or 900 in the sensitivity case. Record the row-193 left/right cutoffs and the timestamp when the VGC accepts palette entry zero. Check the row and generation actually fetched for HDMI. A mismatch already present in the write timestamps calls for different handling from a mismatch introduced at replay.
4. For an opt-in continuity experiment, retain the full 12-bit entry zero from the actual ST_FETCH_PAL ready response when pal_fetch_cnt_r is zero, with render_line_r, validity and a generation tag. Associate it with the corresponding framebuffer row as fetched, not blindly with the most recently completed border frame. Reuse the same value for both HDMI copies. Preserve ordinary history for independent border art, top/bottom, foreground, 640 mode, fill, console, legacy text, unqualified rows or any generation mismatch. A matched burst alone does not establish that every row uses its background at the edge. Qualify the target rows separately. Do not replace the global timing domain or add a combinational path into pixel selection without a timing review.
5. Test the hardware observation path separately before driving video. Reject any build with new glyph corruption, color spray, fill streaks, missing events, routing failures or negative timing slack. Good RTL results alone cannot rule out those failures.

## Reproduce the tests

From a full clone on this branch with Python 3 and Icarus, run the following commands from the repository root. Fetch the historical R9B4 branch first if missing. The [extended replay](https://github.com/ppuskari/a2fpga_core/actions/runs/51772913424) includes a clearly labeled synthetic stretch after the first measured frame and two phase checks. Its 474 assertions cover the two sides of rows 180, 193 and 194 on both HDMI copies. The extra trial is excluded from the measured totals above.

    git fetch origin petar/m10-raster-r9b4
    python3 research/cyclo-audit/run.py 0
    python3 research/cyclo-audit/run.py 1

To regenerate from private inputs, prepare an empty working directory outside the repository. Use Linux x86-64, GCC, make, patch, Python 3 and NumPy. Supply the pristine GSplus gsplus/src tree from 41e71031debbde98e66ea5c5c67498e9b4726a6d as src, plus run/ROM and run/S.C.DEMO. The commands modify the local GSplus copy and write roughly 500 MB. Set REPO to the absolute path of your full a2fpga_core checkout.

    git -C "$REPO" fetch origin petar/m10-raster-r9b-measure
    git -C "$REPO" archive 11b51fbff07d938993bb30d2ed1509909c13cf9c research/r9b-synchro-cyclo research/r9b-cyclo-measurement | tar -xf -
    git -C "$REPO" show f9398c010e31b332026d96fe62d13e692f39ed9c:research/r9b4/fta.json > fta.json
    cp "$REPO"/research/cyclo-audit/*.py .
    bash research/r9b-cyclo-measurement/build_measurement.sh "$PWD/src"
    python3 instrument.py
    (cd src && touch engine_c.c && make -j4 engine_c.o video.o CCOPTS='-O2 -Wno-incompatible-pointer-types -Wno-int-conversion' OBJECTS1='' XOPTS='' && gcc -O2 headless.c *.o -o trace -lm)
    (cd run && touch config.kegs && RASTER_FAST=1 ../src/trace >log 2>&1)
    python3 audit.py >audit.txt
    python3 align.py >score.txt
    python3 detect.py >detect.txt
    python3 fixtures.py
    python3 pixels.py >pixels.txt

The six-fixture file contains timing, control bytes and color register events. No ROM, demo executable, full instruction trace or image data is committed. The detector uses native cycles. The RTL stimulus uses 52.8 logic ticks per native cycle. The historical bin projection in align.py assumes ideal sequential consumption and omits x=0, as does the historical scoreboard. Use the Verilog results for actual replay cursor behavior.

A second build from a clean copy of the supplied GSplus source also completed. It entered the SYS at a slightly different ROM initialization phase. Its 14,392,815 instruction records and raw trace hashes differ. The first regular burst began at cycle 53 instead of 54. The upper single-sample mismatch count changed from 1,334 to 1,335. The 58-cycle period, paired RGB result, reconstructed table, zero split-time errors, detector results and rendered lower-edge pixel summary all held. Use the committed fixtures for exact RTL regression counts.
