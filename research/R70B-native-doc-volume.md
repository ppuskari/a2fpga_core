# R70B: native IIgs master volume, without disturbing R69 video

Parent: R69 `347a2f8db86962eee68a9ddd5ad1f73ac815e86b`.
R70A reference: `9a6ad3f05ba58c15524492a5b172782c458f665d`.

## Measured control-register behavior

A ROM 01 GS Squared 1.2.2194 Linux emulator was instrumented at the
Sound GLU write callback, with 14M-clock timestamps and aggregate PCM
statistics. The private disk inputs and raw traces are not distributed.

* FTA X-MAS intro: 89.35 seconds, 167,918 GLU writes, 3,951 $C03C
  writes, 1,091 changes of the lower nibble. 541 short 5 -> 15 -> 5
  pulses, 0.941–2.284 ms (median 1.095 ms). All 541 pulse-end callbacks
  produced nonzero PCM on the active DOC stream.
* AirCorgi: 44.49 seconds, 175,355 GLU writes, 26 $C03C writes,
  20 nibble changes. Deliberate V controls reached 0, 15, 7 and 3.
  The game was also booted into flight. The trace shows stable user
  settings lasting seconds, as well as loading-time transient writes.

R69 passes completed DOC mix through at unity. R70A instead directly
applies the 2 dB nominal volume table after each control write. In the
X-MAS pulse train, gain jumps from 26/256 to 256/256 (~19.9 dB) and
back, although oscillator playback continues. This reproduces a
plausible staccato/amplitude-pumping mechanism, not a proof of the only
hardware failure. A bad routing result can independently corrupt video
or audio. GS Squared source models the analog MC3340 control with a
20 ms one-pole response.

## RTL implementation

R70B retains the exact R69 framebuffer, border, text, DOC oscillator,
memory arbitration and HDMI transport sources. The sole RTL change is
in sound_glu.sv after the existing completed mix output. The
motherboard-native qualification is identical to R70A. Raw GLU
control, its readback, pointer and data transactions are not delayed.

A one-pole fixed-point gain stage (7.159 MHz / 128, alpha 1/1024,
18.3 ms nominal tau) separates slow analog gain from temporary control
writes. Q8 gain with 12 fractional bits converges to all 16 original
R70A levels, including exact silence at zero. A single signed 17-bit
adder performs the stereo attenuation in 17 logic clocks. Both
channels are captured and published together. There are no added DSP
multipliers, RAM buffers, SDRAM accesses, audio FIFOs, or clock domains.
Non-native modes and unity retain the original one-clock output
register bypass. The design deliberately does not attempt a video
alignment correction.

## Verification

Run `tests/run_native_doc_master_gain_test.sh` with Icarus Verilog.
The script extracts the actual production module (Icarus does not
parse the surrounding SV interfaces). The basic simulation checks 16
levels, 544 signed stereo samples, default divider timing, short
pulse response, bypass, exact mute and reset. Optional private trace
files contain pairs of duration in 7M/128 ticks and volume nibble; the
replay bench uses a shorter divider and identical per-tick filter
arithmetic.

Results: both traces pass. X-MAS 1,091 transitions, 541 short pulses,
maximum filtered Q8 gain 53 versus R70A 256; maximum error versus the
discrete floating one-pole model 0.715 Q8 step. AirCorgi 20 transitions,
maximum error 0.606 Q8 step. Unit and replay tests exercise the RTL
gain block with synthetic constant/signed PCM, not a complete
oscillator/SDRAM/HDMI replay. Hardware audio quality and full timing
closure are separate acceptance gates. No raw game bytes, music, or
private trace output is committed.

Windows: use `Build-FPGA-Matrix-R70B.ps1 -Profile Standard -Parallel 6`.
P1R1 and P1R0 are first in the queue. Test only timing-clean images.

The full Gowin synthesis completed. The hierarchy report for the new
master_gain instance reports 167 registers, 73 ALU cells, 117 LUTs,
and zero DSP, BSRAM or SSRAM cells. Whole-design synthesis reports
20,287/20,736 logic cells and 45/46 BSRAM; placement is therefore still
a sensitive test even with no extra memory. These are synthesis
figures, not routing acceptance.
