# Synchro Cyclo video measurements

This extends the R9B GSplus instrumentation. No FPGA RTL changes are included.

## Observations

A fresh build of the supplied GSplus source ran the supplied S.C.DEMO with
ROM03 for 420 run_16ms calls, using the headless launcher at stock 2.8 MHz.
The launcher loads the SYS directly after ROM initialization. It does not
boot the original disk through ProDOS. Audio is disabled.

* 45,446 C034 writes from $00:A1E over 342 frames with writes.
* 44,763 consecutive intra-frame intervals were exactly 58 native cycles.
* The next $E1:9E00 write followed every C034 write by 7 cycles.
* The next $E1:9E01 write followed 45,445 writes by 11 cycles, within the
  20-cycle matching window. This is an address/time association.
* 457 SCB shadow writes and 96,375 palette shadow writes were logged,
  including initialization. The renderer logged SCB $4A on line 177
  in 342 snapshots. The IRQ log contains 341 IRQ entries on line 177
  and one on line 192.
* 17,298 renderer segment records matched a preceding-frame CPU write by
  integer cycle and color. Another 342 are end-of-frame sentinel records.

sample-frame.csv contains a single measured frame of CPU events, with
palette delays and renderer coordinates where an integer-cycle/color match
exists. Coordinates are the GSplus renderer's coordinates. Empty entries
mean no match under these rules. Repeated same-color writes can make the
coordinate association ambiguous.

## Reproduction

Provide the GSplus source, ROM03 and S.C.DEMO separately. These assets are
not included. Use the pristine GSplus source version from the R9B research
run (archive commit 41e71031debbde98e66ea5c5c67498e9b4726a6d).
Install GCC, make, patch and Python 3. From the repository root, run

    bash research/r9b-cyclo-measurement/build_measurement.sh /path/to/pristine/gsplus/src

The script modifies that source tree. In a separate run directory, place
ROM03 as ROM and the extracted executable as S.C.DEMO, then run

    touch config.kegs
    RASTER_FAST=1 /path/to/gsplus/src/gshead
    python3 /path/to/repo/research/r9b-cyclo-measurement/analyze.py .

Outputs include raster.csv, irq.csv, instructions.csv, palette_lines.csv,
border_segments.csv and palette_snapshots.csv. Timestamps use GSplus
fixed-point native cycles, with 65536 units per cycle. The renderer
snapshots are batched redraw observations. Their render_tick values
cannot establish physical VGC fetch timing. The renderer processes the
preceding frame's border changes at the next VBL. This run provides no
measurement of Mega II bus phase or FPGA capture latency.

The source patch logs GSplus's own border coordinate conversion, including
its integer rounding and wrap behavior. It does not establish whether
those coordinates match physical IIgs hardware.
