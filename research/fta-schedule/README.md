# FTA Split Demo regression replay

Eight saved Split Demo event traces from the prior GSplus capture are replayed
through R9B2 and the experimental border-schedule candidate. The testbench
feeds C034 color and C029 SHR state changes. It assumes a fixed 262-line frame
and an ideal hsync origin. No executable or ROM is included.

## Icarus results

| Reference | Region | R9B2 | Candidate |
|---|---|---:|---:|
| Effective | Top | 0 | 0 |
| Effective | Bottom | 818 | 0 |
| Effective | Left | 0 | 0 |
| Effective | Right | 0 | 0 |
| Nominal | Top | 0 | 0 |
| Nominal | Bottom | 206 | 1024 |
| Nominal | Left | 0 | 0 |
| Nominal | Right | 0 | 0 |

Both runs recorded 367 events and zero mismatches between 356480 doubled
rows. Counts are sampled pixel mismatches against the specified timing model.
The effective reference includes the renderer timing adjustments documented
in research/border-schedule/README.md. The nominal reference omits them.

These tests cover border color history. They do not validate SHR pixels,
fill mode, physical clock phase, timing closure or a 50 Hz hardware mode.
Synchro Cyclo and FTA should remain the primary hardware border tests.
ShoddyDemo is useful for SHR regression and does not exercise border effects.

Reproduce with bash research/fta-schedule/run.sh from a full clone with
Icarus Verilog and Python 3 installed.
