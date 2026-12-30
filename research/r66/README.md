# M13 R66 border replay candidate

R66 is based directly on the R62B continuous framebuffer baseline
(`77170406f36e4ec2a2042eaef5c7a58f357cf743`).
The final RTL is in `bb1aef1a0600bba2babe35308507d4830094a055`;
`60e2cb9697186d6736ca7cf559cdb1d836634d3b` adds the final test sweep.
Do not deploy the intermediate request-order implementation.

## Previous-session validation (recovered results)

* GS Squared 1.2.0 CPU and IIgs raster clock trace of the supplied
  Stripes executable, beginning at the raster loop after ROM setup:
  27,500 native frames, 109,996 paired C034/C022 writes, 121 complete
  round trips. This was an instruction trace, not a complete ROM boot.
* Extended phase model: 84,455,424 edge samples, four phase/latency
  combinations, zero candidate errors. Baseline periodic generation slips
  were reproduced in the model. This is not a 121-traversal continuous
  RTL simulation or proof of the observed physical hardware cadence.
* Separate Icarus production renderer/framebuffer/history comparisons in
  three selected continuous windows: 645,120 active pixels identical to
  R62B; 2,304 border samples, 72 baseline errors, zero candidate errors;
  310 split line copies. Both directions and both HDMI scanline copies
  exercised; read/write addresses, data and requests matched.
* Extracted production observer and real history: 53,105 crossing cases
  including both directions and clock ties.
* Real SDRAM controller and CDC bridge: 21,000 pairs over ten clock
  phases, 20 read-priority overtakes. Request-order tracking failed these
  overtakes; completion-order tracking had zero observed errors.
* Mixed-mode rail and Synchro Cyclo replay regression passed.
* No extra BSRAM or SDRAM requests. The design reuses spare border-event
  RAM space and associates metadata using completed framebuffer writes
  and the first read beat, not frame publication or a pixel-bus tag.

## Physical compile status

Prior session Gowin Education 1.9.11.03, Standard, fixed stamp
20261228160000:

| Metric | R62B P1R0 | final R66 P1R0 |
|---|---:|---:|
| Synthesis logic | 19806 | 20138 |
| Synthesis registers | 10858 | 11001 |
| BSRAM | 45/46 | 45/46 |
| Placed logic | 20091/20736 | 20441/20736 |
| Placed CLS | 10282/10368 | 10340/10368 |
| Timing | PASS, +0.035 ns worst setup | no report; PR0004 |

Final P1R0 synthesis succeeded; routing failed with PR0004 despite a
message of zero unrouted nets. Alternate P1R2 and P0R2 runs were started
but no verified result or downloadable artifact survived the session
interruption. The earlier timing-clean P1R0 request-order build was
superseded because of the controller arbitration race. Do not use it.
Physical timing closure and hardware rendering remain unverified.
The small zero-delay R65 control also passed simulation despite reported
physical text corruption, so simulation alone does not establish
hardware correctness.

## Windows build

Run the six Standard variants with PowerShell 7:

```powershell
Set-Location C:\AppleIIgsDev_02 && git clone --single-branch --branch petar/m13-video-r66-replay https://github.com/ppuskari/a2fpga_core.git a2fpga-m13-video-r66-replay && Set-Location .\a2fpga-m13-video-r66-replay && pwsh -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\Build-FPGA-Matrix-R66.ps1 -Profile Standard -Parallel 6
```

The build prepares isolated clones, uses the same fixed stamp as the
physical comparison, searches prior checkouts for the piano ROM, verifies
assets and refuses stale outputs. Only passing routes are copied to the
R66 matrix output directory along with summary.csv and manifest.json.
Program SRAM only during hardware validation; retain the known-good flash.
The new PowerShell scripts were syntax-checked with PowerShell 7; the
full six-route matrix has not been rerun in the resumed session.
