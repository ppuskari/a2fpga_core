# A7R5-VDIAG-GS-MICRO
The full observer and LITE both failed routing; LITE reduced VDIAG
by 238 LUT/ALU and 200 registers, but total logic increased from
20030 to 20134 and CLS fell only 6 to 10304/10368. Hence a micro
passive observer, not another small width tweak.

MCU, players, host tools and IIgs bridge unchanged. FRAME still
16-bit saturating count. All other event/traffic fields are 0 or 1
(no event or event seen since G), including DOC REQ/READY. MAXCLK
is a lower-bound bucket: 0, 1, 8, 32, 128, 512, 2048, 4095 clocks.
4095 means at least 75.8 us; intermediate buckets represent at
least the printed clock count, not exact maximum. Pending/mode
flags and 40-byte V1 address layout retained. Mode bit 7 identifies
MICRO; existing MCU simply ignores it. Clear with uppercase G,
snapshot with lowercase g. No changes to arbitration or rendering.
Hardware PnR/timing and on-card tests still required.
