# R69 candidate — qualified legacy raster launch

R66 P0R0 remains the hardware-validated rollback. This branch descends
from R66 (not the experimental R67/R68 mixed SHR offsets).

R69 reuses the existing H26 launch strobe only on a completed, clean
paired legacy palette history. C034 must not change in the previous
delayed row's write tail (before tick 256 is rejected); C022 must change before tick 1344. The producer
decision is latched at native vsync, independently of HDMI publication.
Mixed SHR wins, and Videx, full SHR, MCU console and SuperSprite-enabled
configurations are excluded. No SDRAM or BSRAM arrays, traffic, pixel
pipeline, or R66 replay rules change. The original R66 paired border
observer remains active.

## Evidence and limits

* GS Squared: 7200 native frames, 31 complete Stripes cycles; analysis of
  7197 complete interior capture windows finds all four pairs per frame
  satisfy the additional timing bounds (actual C034 >= 530; C022 <= 1325). This is a trace analysis, not a
  7197-frame RTL simulation.
* Actual RTL qualifier: two positive windows (both directions), four
  negative cases (late C022, early C034, disabled tracking, live SHR);
  all pass. Reproduce with python research/r69/qualify.py TRACE.csv.
* Actual renderer/writer: 12 C022 timing/direction combinations at the
  original launch produce a stair; all 12 at H26 produce 560 uniform
  probe pixels. Run python research/r69/quick.py.
* Earlier renderer + framebuffer + history beam replay (forced H26) in
  both directions: source splits 16/704 -> 0/704 and HDMI splits 8/352 ->
  0/352, border mismatches zero. Read/write counts unchanged.
* Forced asynchronous crossing is still reproducible: phase 45 yields
  a mixed-generation seam at x257 on both HDMI copies; phase 44 does not.
  Do not claim atomic scanlines, 100 full traversal RTL coverage, or
  final hardware release acceptance. R69 targets the consistent
  intra-row palette stair, with R66 border synchronization preserved.

Hardware acceptance: first P0R0, then other passing timing routes;
Stripes both directions and extended run; LowerPlanes blue SHR sides,
italics and final 3; Synchro Cyclo; cold boot text and snow. Roll back to
R66 P0R0 if regression.

## Local Gowin and automatic launch testing

Automatic qualifier-driven beam replay (no forced H26): 704 source rows
and 352 HDMI rows per direction, zero source/display splits and zero
border mismatches, 322560 reads and 322560 writes per direction.
Both HDMI copies checked. Reproduce:
    python research/r69/run.py TRACE.csv 30 40 1 OUT_DOWN --auto
    python research/r69/run.py TRACE.csv 150 170 1 OUT_UP --auto

Local Linux Gowin synthesis, same reconstructed R66/R69 project:
R66 16156 LUT, 11001 registers, 45 BSRAM;
R69 initial candidate 16401 LUT, 11004 registers, 45 BSRAM.
R66 P0R0 passes local timing. Initial R69 local P0R0 and P1R2 fail
placement (64 equivalent LUTs unplaced), so no local timing-passing
R69 bitstream exists from those two attempts. Windows Gowin 1.9.11.03
may map differently; use only timing-passing output. This is not a
release-approved bitstream.

### Optimized candidate (current RTL)

Shared paired-frame predicate and coarse tick decoding; combine the
two delayed-launch selects before selecting the H26 strobe. The same
six actual-RTL qualifier cases pass (two directions and four negative
cases). Full automatic beam replay above is from the initial candidate;
the refined RTL retains the same launch for all traced Stripes events.

Local Gowin synthesis: 16061 LUT (-95 vs R66, -340 vs original R69),
11004 registers (+3), 45 BSRAM (unchanged). No new SDRAM traffic.
The optimized candidate's P0R0 place-and-route is not yet certified;
use only a timing-passing matrix result.
