# R9B5 Enhanced framebuffer candidate

Hardware target is a2n20v2-Enhanced, Tang Nano 20K. Base is R9B2 a185f4cff99604e05a3b89bab424222af6b11759. Only the Enhanced framebuffer top enables the new mode. The Apple video generator, VGC, history RAM and cursor, SDRAM controller, CPU priorities, timing constraints, audio and MCU are unchanged.

## What is enabled

A passive monitor in gs_border_history.sv recognizes the Cyclo scroller prologue in the raw bus writes. It starts on a $C032 write clearing bit 5. The first $C034 write must be black at age 40..51 PHI0 rises. Four following low-nibble colors 7,6,6,2 must arrive after 55..62 rises each. Repeated colors count. The auxiliary $9E00/01 pair in each interval must predict the next color, with low-byte age 5..9 and high-byte age 10..14. The signature tolerates the experimental 60-cycle interval. It does not change sync or memory writes.

A completed match enables playback at the next Apple frame boundary. Missing a match in the next frame expires it. Leaving live SHR clears it. The level crosses through two pixel-clock registers. Console and VDP take precedence, and the existing foreground flag bypasses the correction.

During horizontal blanking the existing synchronous line-buffer read port previews the leading pixel of the upcoming SHR row. The stored 18-bit color already includes SDRAM quantization and any intermediate palette word used for that row. This avoids a separate palette-history RAM, a new SDRAM transaction or another cross-clock RGB bus. The odd HDMI line before each doubled row latches the preview at x=840. Its two copies use the same value.

This is deliberately specific to the captured scene. Both edge nibbles selected palette entry zero throughout the measured rows 0..55 and 179..199, except on the seven glyph rows 185..191. Those seven reuse the background from row 184. A general-purpose edge extender would smear white glyph pixels into the border. The preview depends on normal line prefetch and assumes the observed palette-8 background is constant. It does not repair missed SDRAM transactions. A different prologue or hidden auxiliary writes can prevent detection on a real machine.

## Windows PowerShell 7

From a fresh directory, with Git, Python 3 and Gowin Education 1.9.11.03 on PATH, run the following single line.

```powershell
Set-Location C:\AppleIIgsDev_02 && git clone --single-branch --branch petar/m10-raster-r9b5 https://github.com/ppuskari/a2fpga_core.git a2fpga-m10-raster-r9b5 && Set-Location .\a2fpga-m10-raster-r9b5 && .\Build-M4-FPGA.ps1 Build -PlaceOption 1 -RouteOption 0
```

The helper also accepts -GowinCli with the full path to gw_sh.exe. For an offline build copy the verified piano_multisustain.mem to boards/a2n20v2-Enhanced/hdl and add -Offline. Only use freshly generated a2n20v2_enhanced_fb outputs in boards/a2n20v2-Enhanced/impl/pnr. There are old artifacts already tracked in that directory. Verify setup and hold endpoints, every clock and total negative slack after each route. Keep the R9B2 image and test in volatile SRAM first.

## Replay

Use a full Git clone including the historical petar/m10-raster-cyclo-audit and petar/m10-raster-r9b4 refs for the measured fixtures. From the repository root with Icarus and Python 3, run both commands.

```sh
python3 research/r9b5/run.py 0
python3 research/r9b5/run.py 1
```

The harness flattens the interface ports for Icarus. It uses the production detector, history, VGC and SDRAM framebuffer. A behavioral two-beat memory stores packed writes, then supplies reads for HDMI scanout. The $C032 anchor is injected 46 cycles before the first regular $C034 write, based on the extended GSplus trace. Bus strobes and PHI0 are modeled. A white-edge stress pattern uses selected foreground entry 1 on the glyph rows, and four synthetic fill rows exercise color propagation. The archived Split events include mode changes. This is staged capture and playback, not full-board simulation. It does not emulate DOC load, real SDRAM arbitration, external bus skew or the text ROM.

On hardware check cold boot text, CoGS, ordinary SHR, Colors by Deluxe fill, Split and then Cyclo. Check the moving bars at both extrema and while crossing. On the scroller compare the two pale blue edges on both sides. Any new red spray, repeated columns or glyph corruption disqualifies the route even if timing passes.

The [R9B5 replay run](https://github.com/ppuskari/a2fpga_core/actions/runs/51857789084) passed all 17 cases on commit f44f21d7b2734c5458b9ffc66ae78e9d7db740b5. Six Cyclo captures and a synthetic 60-cycle interval each matched the expected background at 12,166 checked side pixels (both HDMI copies, x=1..39 and 680..719). The missing ACK, corrupted palette pair and eight FTA fixtures did not trigger. The test also checks active colors and the unchanged border fallback. It does not cover HDMI x=0, text ROM output or physical board timing. The test reruns use a primed VGC mode latch and a two-beat memory with modeled response delay. A zero-wait memory can overrun the read FIFO in simulation. No controller or FIFO changes were made for these tests.

## Selected Linux build

Gowin Education 1.9.11.03 on Linux, P1/R0, version stamp 20261225163353. The design reached 54.253 MHz logic, 121.643 MHz SDRAM, 43.854 MHz pixel and 117.440 MHz SPI. Setup and hold each had zero violated endpoints, with all TNS entries at zero. Worst setup slack was +0.087 ns. 19,634/20,736 logic resources, 10,239/10,368 CLS and 45/46 BSRAM blocks were used. PR1014 warns of generic clock routing on clk_d and spi_sclk_d. The reported timing passes under the existing board constraints. Verify on real hardware and check each local build independently. The initial P0/R2 build had a setup violation and the P1/R2 build left one net unrouted.

The selected image SHA-256 values are

```
3e5f3065b6a8eb7f788c6d2a4d5e1fd841ce121a02411a54a20a74c0609c1186  BIN
a3c5fa0c709fd1651320e3ad701b6e0f80c0dbe40fce5a3a16732a2ebcb76a59  BINX
38fea4e7272a778a78c86a3a77aebc7c61c303ab0ae124e08f5c885cbb788df0  FS
```
