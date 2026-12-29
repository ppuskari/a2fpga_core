# R61 mixed IIgs video

Use **Standard** on the Enhanced Tang Nano 20K, ROM 01, NTSC, 2.8 MHz. Program volatile SRAM only. Keep the R9B9 flash image and BL616 unchanged.

## What the demo does

I used [KEGS 1.33](https://github.com/a2kegs/kegs/tree/bc26a96805dd997340164d9c737811863a426f82/src) and the supplied 6,250-byte TLP.DEMO. The [raw writes](tlp.csv) give the CPU PC, address, data and absolute frame, scanline and horizontal slow cycle for initialization and six loops. [Positions](positions.csv) covers 65 starting phase offsets and six loops each. It lists all observed H positions, including disjoint values. Six of 236 events cross a scanline boundary in different runs and have two rows in that table.

The fixture links the unmodified KEGS 65816 execution engine. It enters at $00:2020 after ROM setup with native 16-bit registers, DB and DP zero, 80STORE active, shadowing enabled and no key or interrupt. It executes initialization, relocation, self-modification and the $2170 raster loop. The model steps at KEGS fast speed with its slow I/O and shadow write rounding. Each frame starts at displayed line zero and has 262 lines of 65 slow cycles H0–64. The position is the KEGS I/O callback time. H is an elapsed cycle index. The raw $C02F encoding differs. [Apple IIgs Technical Note 39](https://apple2.gs/technotes/tn-iigs-039/) describes VA in $C02F and the two-line granularity of $C02E. The emulator cannot determine physical slot strobe delays or the board's horizontal alignment.

| Operation | Line | H across trials | Consequence |
|---|---:|---:|---|
| $22EB writes $E1 to $E0C029 | 60 | 4–7 | Start SHR before active pixels |
| $0FD7 / $0FE0 switch $C055 / $C054 | 63–73 | See events 36–115 | Alternate aux and main, $0650–0677, text row 20 |
| $C034 changes to 2, then 0 | 86 / 88 | 10–12 / 14–16 | Upper rule |
| $C034 changes to 2, then 0 | 104 / 106 | 15, 16, 18 / 14–16 | Lower rule |
| $0FD7 / $0FE0 switch $C055 / $C054 | 107–117 | See events 120–199 | Alternate aux and main, $0580–05A7, text row 3 |
| $23A4 writes $41 to $E0C029 | 132 | 7–9 | Resume legacy text |
| 40 border writes per loop | Multiple | 10–21 | Preserve previous right border through H0–3 |
| 34 text color writes per loop | Multiple | 15–24 | Begin text after palette writes |

The two $C029 stores select lines 60–131. The eleven stores starting at $26B1 inject bytes into $01:597F through $01:5FBF at a stride of 160, the final byte of lines 91–101. Comparing passes 59 and 60 showed 382 changed bytes, all on those eleven lines. Lines 108–115 use SCB $81 (640 mode, palette 1). The other SHR rows use 320 mode. The lower text scroll updates row 20 before display at lines 160–167. The captured writes do not identify a glyph slant control. R61 makes no font or artificial shear change.

## Comparison with R5

R5 latches both VGC generation and source selection at vsync. A text-start frame therefore loses the central SHR interval. R5 starts its Apple renderer near H0 and uses live $C022, allowing writes through H24 to affect only the latter part of an already rendering row. Its border history already assigns the first clocks to the preceding right edge.

R61 observes an SHR sample during a GS text frame. If the frame returns to text by vsync, the next frame uses a 640 by 192 surface. The first detection frame still has R5 geometry. A split is sampled once per line around H12 using the existing VDP divider. SHR starts there and text starts near H26. Source selection stays fixed across the following raw hsync until the next decision. The writer uses a 320-word stride and skips 20 words on either side of text. The existing history bit masks the unwritten margins. The active region is centered in 720 by 480 with two HDMI copies per native row.

| Path | Packed writes per frame | Surface | Horizontal HDMI pixels |
|---|---:|---|---|
| Text | 53,760 | 560 × 192 | 80–639 |
| This mixed trace | 56,640 | 640 × 192 | Text 80–639, SHR 40–679 |
| Full SHR | 64,000 | 640 × 200 | 40–679 |

Mixed playback fetches 61,440 packed words including the margins. No extra pixel buffer, palette RAM, memory port, clock or timing exception is added. Full-SHR frames keep the R5 source selection and Cyclo detector. The mixed path excludes Videx, MCU takeover at qualification, native 1:1 profiles and non-GS systems. No demo address, fixed split row or color sequence is used to select a renderer.

Limits include the original scan timer phase uncertainty, finite history capacity, possible stale margins during invalid or delayed history, and no within-row mode splice. The mixed surface has 192 rows. The detector expects a recurring split. A physical board still needs to check both edges, the lower scrolling row, and SDRAM contention with audio. A global one-row border shift would also affect working software and is deliberately absent.

## Reproduction

From the repository root with Python 3 and Icarus 12, run the checks below. The replay flattens interface ports for Icarus and drives the production scheduling fragment, generators, writers, packing and history with ideal line timing and modeled 18-cycle reads. The standard replay uses synthetic pixels. Use --stress to change the modeled line from 3,441 clocks to 3,432 and read latency from 18 clocks to 42. The optional snapshots check each of the 23,040 SHR words per frame against a separate Python decoder. The replay uses loop 2 timing for the snapshot tests. It does not model the entire slot, PLL, SDRAM arbitration or a boot ROM.

```sh
python3 research/m13-stripes/r5_test.py
python3 tools/r61/replay.py
python3 tools/r61/sides.py
```

The sides smoke test uses the first archived Cyclo and Split captures and checks the old 8 by 8 diagnostic rectangle as ordinary image pixels. For shallow clones pass a folder holding cyclo.json and fta.json from the revisions in research/r9b6/run.py.

For a fresh local trace set KEGS to a checkout of the pinned revision and TLP to the matching extracted system file. Use a fresh temporary directory for the snapshots. The demo, its RAM and KEGS sources remain external.

```sh
work=$(mktemp -d)
gcc -O2 -I"$KEGS/src" tools/r61/tlp_trace.c "$KEGS/src/engine_c.c" -o "$work/tlp"
"$work/tlp" "$TLP" 0 6 > "$work/tlp.csv"
cmp "$work/tlp.csv" tools/r61/tlp.csv
python3 tools/r61/sweep.py "$work/tlp" "$TLP" > "$work/positions.csv"
cmp "$work/positions.csv" tools/r61/positions.csv
for n in 59 60; do
    "$work/tlp" "$TLP" 0 "$n" "$work/$n.bin" > "$work/$n.csv"
    python3 tools/r61/replay.py "$work/$n.bin"
done
python3 tools/r61/replay.py --stress "$work/60.bin"
```

## Windows PowerShell 7

```powershell
Set-Location C:\AppleIIgsDev_02 && git clone --single-branch --branch petar/m13-video-r61 https://github.com/ppuskari/a2fpga_core.git a2fpga-m13-video-r61 && Set-Location .\a2fpga-m13-video-r61 && pwsh -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\Build-FPGA-Matrix-R61.ps1 -Profile Standard -Parallel 6
```

The script checks the R5 checkout for the local piano ROM and uses the existing Gowin Education 1.9.11.03 path. It exports summary.csv and copies only timing-clean images to the run root. Compare RGB and HDMI after at least two loops. Check both horizontal rules at 86–87 and 104–105, moving pixels at 91–101, the fine text at 108–115, text return at 132 and the lower text at 160–167. Then recheck Synchro Cyclo, FTA Split, Stripes, MouseText, Colors by Deluxe and DOC coexistence.
