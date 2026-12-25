# Cyclo border schedule research

This is a simulation-only experiment. The production HDL and FPGA project are unchanged.

## Method

The six fixtures in research/r9b2-rtl-replay contain GSplus C034 color changes in
nominal logic ticks relative to the native frame. The testbench assumes an ideal
3432 logic ticks per line and places hsync at tick zero. It does not establish
the actual phase between the board's extended_cycle, the sampled C034 value,
and the Mega II video output.

The GSplus-derived effective reference uses one extra slow cycle for the left
and central areas and two for the right area, as in the existing replay scorer.
The nominal reference omits these additions. These are renderer models, not
independent physical measurements.

The R9B2 capture treats the entire left-to-right span as 16 pixels per 53 logic
ticks. The GSplus coordinate mapping instead assigns four slow cycles to each
40-pixel side border and 40 slow cycles to the 640-pixel main window.
The candidate uses 10 pixels per 53 ticks in the side borders and 16 per 53
in the main window. It starts the right capture at tick 100 and the left
capture at tick 1156, relative to the testbench hsync. The phase accumulator
resets at the left-to-main transition. These values are experimental.

## Results

Icarus Verilog replay of six frames, comparing R9B2 with candidate.sv.
Counts are mismatched sampled pixels. Each pair of HDMI rows is counted once.

| Reference | Region | R9B2 | Candidate |
|---|---|---:|---:|
| Effective | Top | 494 | 27 |
| Effective | Bottom | 524 | 9 |
| Effective | Left | 42 | 0 |
| Effective | Right | 201 | 0 |
| Nominal | Top | 181 | 680 |
| Nominal | Bottom | 202 | 609 |
| Nominal | Left | 57 | 89 |
| Nominal | Right | 61 | 140 |

Both runs had zero duplicate-row mismatches in 267360 checked copies.
The candidate fits the effective model and performs worse against the nominal
model. No physical HDMI, bus phase, FPGA timing closure, or other demo has
been validated for this candidate. Do not treat the fitted values as measured
hardware offsets.

## Reproduce

From a full clone with the baseline commit available, install Icarus Verilog
and Python 3, then run

    bash research/border-schedule/run.sh

To reproduce the approximate continuous timing fit, install NumPy and run

    python3 research/border-schedule/fit.py research/r9b2-rtl-replay/fixtures.json

Use --model nominal to examine the alternate reference. The fit is a
continuous approximation. The Icarus test exercises the candidate HDL.

## Next measurement

Measure the logic-clock interval from the board's extended_cycle/hsync to
observed C034 changes, including CDC latency, on several lines. Establish the
HDMI coordinate relationship with a known border transition and retain the
existing SHR path. The reference choice shifts the fitted schedule by about
one slow cycle on the left and two on the right. Until that phase is measured,
the schedule is suitable for a controlled hardware experiment only.
