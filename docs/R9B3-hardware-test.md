# R9B3 border timing hardware test

R9B3 is an experimental candidate based on R9B2
`a185f4cff99604e05a3b89bab424222af6b11759`.

Only the border history HDL and the build branch whitelist are changed.
The side borders advance at 10 pixels per 53 logic ticks, while the main
window advances at 16 per 53. Capture starts at ticks 100 (right) and 1156
(left) relative to the assumed hsync origin. This is a fitted simulation
schedule. Physical bus-to-hsync phase has not been measured.

## Replay

Six Synchro Cyclo and eight FTA Split frames were replayed in Icarus.
The effective GSplus reference improved for both. The nominal reference
got worse for several regions. See the research branch
`petar/m10-raster-border-schedule-research` for the complete results.
These simulations do not establish actual 50 Hz timing or SHR pixel integrity.

## Hardware

Build the Enhanced framebuffer target with the existing Gowin installation.
Check zero unrouted nets, zero violated endpoints, TNS zero and Fmax at least
54 MHz before loading the fresh bitstream. Keep R9B2 available for rollback.
Use volatile SRAM first if available.

1. Check cold boot text colors, text glyphs and scrolling SHR.
2. Run FTA Split and check both side borders and the bottom border.
3. Run Synchro Cyclo and inspect the top, bottom and both side transitions
   throughout the animated bars.
4. Check Colors by Deluxe fill, full border, text, and audio.
5. Revert to R9B2 if corruption or worse alignment appears.

Record the compiler version and timing report with any hardware observation.
