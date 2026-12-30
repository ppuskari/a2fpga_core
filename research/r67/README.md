# R67 — LowerPlanes mixed SHR rail alignment

Base: `8daa729fef70dc9e686b45161d86574d3e519e0b` (R66).
Petar reported stable Stripes alignment over his longevity run, clean
text, good italics/backfill, smooth scrollers, and correct text-side
borders. Only the two mixed-mode SHR blue rails were one native line high.

The sole production RTL change is in `hdl/video/gs_border_history.sv`.
The original event address, count, replay cursor, mixed-mode mask,
framebuffer observer, pixel output and SDRAM arbitration are unchanged.
On the capture side, retain two palette samples and SHR mode history at
native hsync. Delay the palette in the legacy viewport only after text
has been observed and only in the interior of an inserted SHR region.
The right edge belongs to the preceding native row, so use the older
sample. Keep the SHR-disabled event bit live. No frame lease, new
memory, new SDRAM transaction, or additional pixel-path multiplexor.
This targets flat per-row rails like LowerPlanes; arbitrary horizontally
varying colors inside a mixed SHR rail have not been validated.

## Simulation

- Actual LowerPlanes register-write fixture, candidate and pinned R66
  side by side: shift the blue rail transitions from native rows
  86/88/104/106 to 87/89/105/107. 632 changed interior edge samples
  plus explicit first/last-dot checks; both HDMI copies verified.
  All replay and foreground masks match R66 over 480 x 858 clocks.
  Outside the inserted SHR area, replay colors match R66.
- Existing history regression: capture, overflow, mode switching,
  full top/bottom, both sides, linked text and viewport handling passed.
- Edge regression: Standard, Native320 and Native640, both LEFT_DELAY
  settings passed.
- Stripes instruction trace regenerated using GS Squared CPU/clock
  harness: 27,500 frames, 109,996 paired writes, 121 complete round trips.
  R66 observer/history crossing replay: 53,105 cases passed, including
  26,273 upward and 26,832 downward and both HDMI copies.
  This is an accelerated RTL crossing test, not a complete 121-traversal
  continuous renderer simulation.
- SDRAM controller and CDC regression: 21,000 pairs across 10 clock phases, zero completion-order errors; 20 read overtakes exercised.
- Synchro Cyclo first recorded frame: lock, 256,000 active samples,
  12,166 side samples and 76,954 fallback samples passed.
- Both PowerShell scripts parse successfully in PowerShell 7.

Run `bash research/r66/regress.sh` from the branch for the border
regressions. The script reads the R66 oracle directly from Git history.

R67 is a hardware-test candidate. No complete Gowin physical timing
report or R67 bitstream has been produced in this session. The matrix
preserves R66's build stamp, variants and strict timing verification.
Only passing routes are exported; use volatile SRAM for testing.

```powershell
Set-Location C:\AppleIIgsDev_02 && git clone --single-branch --branch petar/m13-video-r67-shr-rails https://github.com/ppuskari/a2fpga_core.git a2fpga-m13-video-r67-shr-rails && Set-Location .\a2fpga-m13-video-r67-shr-rails && pwsh -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\Build-FPGA-Matrix-R67.ps1 -Profile Standard -Parallel 6
```
