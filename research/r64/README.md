# R64 — shared legacy frame lease, measured Stripes edge palette

Base: R63 `2374fdc35712565cf27adcecab60f4c0a040c63f`, including the build-helper fix. R62B remains the LowerPlanes hardware reference. R64 does **not** change the PLL decay arithmetic, character generator/ROM, text displacement/clipping, SHR pixel generator, palette tables, Cyclo detector or Cyclo border override.

## Why another static offset is insufficient

The supplied Stripes ProDOS raster loop was executed in the GSSquared 1.2.0 65816 CPU and native clock core (headless harness from R63). A further 7,200-frame pass at initial CPU phase 129 recorded 57,593 I/O accesses; a second 1,600-frame pass at phase 17 recorded 12,793 accesses. The 7,200-frame pass is about 33 complete up/down traversals; all completed capture windows qualify the paired blanking pattern in the trace model. C034 changes at H9–14, C022 at H18–24, with completion modeled one slow slot later. Both travel directions and reversals occur; no SHR writes are made by this loop. The full emulator user interface/physical bus was not traced here; this is actual GS2 CPU execution with the R63 minimal MMU/scanner.

Separately, replay the production `apple_video_gen` + `framebuffer_writer` RTL. The first packed pixel is at tick 62; the final one at tick 2298. The C022 transitions fall between these points. The left edge therefore corresponds to the preceding row's paired border palette on a transition row, while the right corresponds to the current row's palette. This applies both to background linkage and to foreground linkage (black border/white foreground reset remains the program's intentional special case).

R63's perimeter `pending`/`ack` and SDRAM's single continuously updated image were independent. The native and HDMI clocks are not frame-locked: nominal 59.922743 vs 59.940060 Hz, about one frame of relative phase over 3,460 frames. In the phase model the independent renderer and perimeter can select different native generations and the old calibration is not invariant. This is a plausible cause of the reported rare slips, **not** a claim to replicate their exact hardware frequency. A 7,200-frame trace-driven ownership/edge model at five starting HDMI phases verifies bank separation and the measured row relationship even with 74 deliberately rejected publications and phase-crossing backpressure per run.

## RTL changes

* Retain one unbanked region for ordinary non-GS, non-text GS, full SHR, Videx and console modes. For captured IIgs legacy text (including mixed legacy/SHR), write one complete native image into the same bank lease as the existing three-bank border history. The history capture starts at native line 238, the pixel writer takes its lease at native line zero, and the pair is published at the following line 238 only if 192 rows, the write FIFO and pending row metadata are complete. An incomplete/overflowed/skipped capture retains the previous complete pair. HDMI takes the bank, pitch and border events together at y=480, before its next prefetch. No new memory port, BSRAM or SDRAM bandwidth is required; three additional *address regions* are within the existing framebuffer reservation. This adds a complete-frame handoff (up to approximately one native frame of extra latency).
* 32-bit word address ranges, relative to the existing `FB_WORD_BASE=0x1C0000`: unbanked `[0x00000,0x11000)`, bank 0 `[0x11000,0x20000)`, bank 1 `[0x21000,0x30000)`, bank 2 `[0x31000,0x40000)`. Maximum unbanked image is 640×216 / 2 = 0x10E00 words; each legacy bank holds 640×192 / 2 = 0xF000 words. No overlap with the existing 7 MiB allocation below the framebuffer. The final bank ends exactly at the end of 8 MiB SDRAM.
* In a completed, pure legacy frame of paired blanking changes, suppress R63's empirical 3-row background delay and 1-row right advance. Instead use the measured previous-row border on the left (including dot zero), current row on the right. Both HDMI copies use the same saved state. Restrict qualifier to changes inside the measured renderer window; unrelated legacy color effects keep the original history replay. Full SHR never uses this lease or calibration.
* LowerPlanes: only the exterior rails of the stable mixed SHR interior are delayed one native scanline. The actual LowerPlanes register trace has two blue bars on rows 86–87 and 104–105; the hardware report says they are one row early, so output them on rows 87–88 and 105–106. Do not delay the SHR enable mask, the first/last mixed mode boundary, or the text borders. Reject this correction if the mixed SHR border has visible-area writes. All existing PLL marker use and text shift remain unchanged.
* Preserve displayed-row diagnostic tracking during native vsync in a leased image; native writer vsync cannot invalidate already prefetched display rows.

## Validation and reproduction

From repository root (Icarus Verilog 12 and Python 3):

```sh
python3 research/r64/trace_long.py /path/gssquared-1.2.0 '/path/Demoscene_P8(3).2mg' /tmp/stripes-long.csv
python3 research/r64/replay.py --continuous
python3 research/r64/mixed_bank.py /path/to/32KiB-KEGS-SHR-snapshot
```

The trace disk, ROM and snapshot are external user assets; not committed. `mixed-fixture.txt` contains only derived register timing/data from the existing R61 LowerPlanes trace (`tools/r61/tlp.csv`).

* GS2 trace/phase model: pass, five relative HDMI phases, 7,200-frame pass and independent 1,600-frame pass. This is a model, not 7,200 frames of RTL simulation.
* Actual renderer: pass, six rows with background/foreground transitions at early and late C022 phases, first/last pixel colors and timing asserted.
* Actual history RTL: pass for eight GS2 trace fixtures (two CPU phases, two locations per travel direction); both borders, both HDMI copies, top/bottom checked. R5 Standard/Left1/Native320/Native640 edge and capture/overflow tests pass with the optional lease path disabled.
* LowerPlanes actual register replay: pass, blue rails delayed exactly one line, text borders, masks, top/bottom unchanged. Actual mixed renderer + bank writer on supplied SHR snapshot: pass, all 23,040 original SHR words checked against independent pixel decode, 120 PLL metadata markers and 56,800 total packed writes; complete bank published.
* Continuous HDL integration with a trace-derived synthetic palette/row producer and modeled memory responder: pass, five native frames, four published leases, including deliberate incomplete frame 3 (not published); 269,360 reads, 268,520 writes, three checked HDMI frames. Assert no writes to displayed bank, all fetched rows match displayed generation, both paired edges match, actual line-buffer center matches same generation, zero end-of-run not-ready counter. The model is not the physical SDRAM controller or a complete GS2/FPGA co-simulation.
* PowerShell 7 parser passes both scripts. No Gowin place/route or hardware run in this turn; hardware validation is required, including text-mode transitions and any other legacy raster effect. Route resource/timing impact must be checked on the Tang Nano 20K. No assertion of a final hardware pass.

## Build / acceptance

```powershell
Set-Location C:\AppleIIgsDev_02 && git clone --single-branch --branch petar/m13-video-r64-sync https://github.com/ppuskari/a2fpga_core.git a2fpga-m13-video-r64-sync && Set-Location .\a2fpga-m13-video-r64-sync && pwsh -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\Build-FPGA-Matrix-R64.ps1 -Profile Standard -Parallel 6
```

All six placement/route combinations retained, P1R0 first. Use timing-clean P1R0 volatile SRAM first. Observe Stripes for at least 35 full up/down traversals, including reversals. Verify LowerPlanes both blue rails, gradient and final numeral 3; Synchro Cyclo, FTA split, cold boot and transitions between IIgs text, GS/OS SHR, Videx and MCU console. Preserve R62B and R63 branches for rollback.
