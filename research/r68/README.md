# R68 — one-HDMI-line mixed SHR rail correction

R66 (`8daa729fef70dc9e686b45161d86574d3e519e0b`) was reported slightly
high, and R67 (`f72171abfd1f7d93f67695c941242e20cfc6f462`) slightly low.
The hardware measurements are visual estimates; R68 deliberately tests
the midpoint (one HDMI line, half a native IIgs row).

Restore the R66 capture logic exactly. On replay, retain the prior native
row's last color and mode for each flat SHR rail. On the first HDMI copy,
select this color only if both rows are in an inserted SHR area of a
legacy frame, after a text row has been seen. The second HDMI copy is
unaltered. The existing side-color register preselects the rail palette
during blanking/interior clocks; R66's paired legacy metadata retains
priority. The preline first pixel uses the next-line parity.
No mode mask or event positions move. No framebuffer or SDRAM controller
change, additional BSRAM, SDRAM transaction, or frame lease. This targets
flat per-row mixed SHR rails; arbitrary horizontally varying mixed SHR
border patterns have not been established by these tests.

## Validation

- Actual LowerPlanes register-write fixture, R66/R67/R68 side by side:
  R68 matches R67 on the first copy and R66 on the second at the four
  rail transitions. 316 changed interior rail samples versus R66;
  first and last dots separately checked. All 480 x 858 replay and
  foreground mask samples match both references.
- Existing compact capture, overflow, linked text/full SHR and mode
  switching tests pass.
- Full SHR edge regression passes in Standard, Native320 and Native640,
  with both LEFT_DELAY settings.
- Stripes instruction trace regenerated with the GS Squared CPU/clock harness:
  27,500 frames, 109,996 paired writes, 121 round trips. Accelerated RTL
  observer/history replay passed 53,105 crossings, both directions and
  both HDMI copies. This is not a continuous full renderer simulation.
- Synchro Cyclo first recorded frame: lock, 256,000 active samples,
  12,166 side samples and 76,954 fallback samples pass.
- Both new/updated PowerShell scripts parse in PowerShell 7.

Run `bash research/r66/regress.sh` on R68 to reproduce the border
regressions (the pinned R66 and R67 commits must be available in Git
history).

No R68 physical route/timing report or bitstream was produced in this
session. Use the timing-gated six-way matrix; retain R66/R67 as rollback
references, and test only via volatile SRAM.

```powershell
Set-Location C:\AppleIIgsDev_02 && git clone --single-branch --branch petar/m13-video-r68-halfline https://github.com/ppuskari/a2fpga_core.git a2fpga-m13-video-r68-halfline && Set-Location .\a2fpga-m13-video-r68-halfline && pwsh -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\Build-FPGA-Matrix-R68.ps1 -Profile Standard -Parallel 6
```
