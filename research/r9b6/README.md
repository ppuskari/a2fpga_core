# R9B6 diagnostic for the Enhanced framebuffer

Baseline R9B5 at 59eebe5bdc5812123123f97b16e0341e059c7823. Build either branch in its own checkout with PowerShell 7, Git, Python 3 and Gowin Education 1.9.11.03. The compiler must be on PATH or supplied using -GowinCli. Keep the proven flash image and test in volatile SRAM.

## Automatic

```powershell
Set-Location C:\AppleIIgsDev_02 && git clone --single-branch --branch petar/m10-raster-r9b6 https://github.com/ppuskari/a2fpga_core.git a2fpga-m10-raster-r9b6 && Set-Location .\a2fpga-m10-raster-r9b6 && .\Build-M4-FPGA.ps1 Build -PlaceOption 0 -RouteOption 2
```

## Forced control

```powershell
Set-Location C:\AppleIIgsDev_02 && git clone --single-branch --branch petar/m10-raster-r9b6-force https://github.com/ppuskari/a2fpga_core.git a2fpga-m10-raster-r9b6-force && Set-Location .\a2fpga-m10-raster-r9b6-force && .\Build-M4-FPGA.ps1 Build -PlaceOption 0 -RouteOption 2
```

Use the fresh a2n20v2_enhanced_fb outputs under boards/a2n20v2-Enhanced/impl/pnr. The R9B6 helper checks clocks, TNS and setup/hold endpoints after successful routing. A failed check can still leave files in that directory. If necessary retry from the same checkout with ` .\Build-M4-FPGA.ps1 Build -PlaceOption 1 -RouteOption 0`. Each placement and build timestamp can change timing.

## What to look for

In IIgs SHR an 8 by 8 square appears in the left border roughly a fifth of the way down the picture. It samples the actual side selection there. Give the demo several frames to settle.

| Color | Meaning |
|---|---|
| Magenta | Ordinary border path. Expected on normal SHR including Split. If persistent in Cyclo, try the forced control. |
| Green | Automatic recognition selected the displayed row background. |
| Cyan | Forced control selected the displayed row background. This variant applies the Cyclo treatment to every eligible SHR screen. Use it only for isolated Cyclo tests. |

Record whether the square is steady, switches colors or is absent. Check both upper bars as they reverse direction. Compare the two cyan scroller rails on both sides. A green square with remaining steps moves the investigation to the sampled background, row coverage and bank readiness. A magenta square with good results in cyan isolates recognition. Different builds also change placement, so check text and fill independently. Return to automatic or R9B5 after the control.

## Design and test scope

The detector watches registered border changes 0,7,6,2,6,7,0 with the first 7 on native lines 176 through 183 and the final 0 on 192 through 199. This absorbs repeated writes without requiring visible IRQ acknowledgments, palette bytes or PHI0 spacing. Another program producing the same sequence in those windows could trigger the diagnostic. The state crosses two pixel registers and latches at HDMI x=0 y=480. SHR exit and console/VDP overrides gate the effect. Both variants reuse the R9B5 displayed line buffer preview at x=840 including the glyph protection in rows 185 through 191. The original history banks, global row mapping, VGC, memory arbitration, audio and clock constraints are unchanged. This does not retime the border outside the selected row windows.

Run the three replay modes from a full clone with both fixture commits available, Python 3 and Icarus Verilog. The workflow checks out full history. A single-branch checkout may lack the separate fixture branches.

```sh
python3 research/r9b6/run.py 0
python3 research/r9b6/run.py 1
python3 research/r9b6/run.py 2
```

Mode 0 exercises six Cyclo traces, a synthetic stretched cadence, a damaged rail and a displaced burst. Mode 1 checks eight FTA traces. Mode 2 forces playback on the damaged rail while the detector stays unlocked. The bench checks the 64 marker pixels, both line copies, active pixels, fallback and selection expiry. It uses a modeled memory responder and synthetic pixel patterns. It excludes x=0, the physical bus, text output and real SDRAM timing. No IRQ acknowledgment is invented for this test.
