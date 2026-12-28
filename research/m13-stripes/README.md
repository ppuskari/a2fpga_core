# M13 Stripes R1 — experimental IIgs text raster support

Base: published M12 RC2 (9bb0e57d1142cf98e0aeb3c36a7041deb5e3a760). All three changed HDL blobs and the clean framebuffer blob were verified against that commit before editing.

## Observations and scope

Native RGB shows moving red/white/blue stripes crossing text and perimeter in one direction and recoloring text glyphs in the other. HDMI lacks the text effect and can appear to reverse early. The supplied ProDOS executable uses exact C02E reads followed by C034 border color and C022 text palette writes; its two passes change different C022 nibbles. It is not evidence of true SHR XOR blending. The foreground/background paths in the text generator previously latched their palette at VSYNC only; border history was disabled in legacy text.

R1 enables C022 live palette sampling in the existing IIgs Enhanced framebuffer text generator, and permits the existing event history to record and replay C034 during IIgs legacy text. The centered text viewport has 80-pixel side borders and 24 native rows (48 HDMI rows) above and below its 192-line active area. The capture frame begins at native line 238 rather than 242. SHR retains its existing geometry, palette path, Cyclo and foreground gating. Legacy graphics, Videx, non-GS and MCU console are excluded from the new history path. No changes to scan_timer, timing constraints, SDRAM controller, framebuffer DMA, DOC, MCU or A2XBus. No new memory block or scanline capture protocol.

R1 is not a claim of exact native horizontal phase: the text framebuffer is rendered at the existing accelerated pixel cadence, and a palette write may land at a different horizontal position from the physical beam. The active image and replayed borders can also have a frame of relative latency because the active framebuffer and history have different handoffs. This build is intended to identify the size of that remaining error. If early reversal persists or a whole stripe is missing, record native RGB and HDMI together; investigate C02E lock continuity / capture rejection and frame pairing before changing offsets or the scan counter.

## Reference test

python research/m13-stripes/reference_check.py

This checks the viewport geometry, both color nibbles, and the counter sweep in a reference model. It is not RTL simulation, post-route hardware validation, or a complete CPU replay.

## Acceptance

SRAM download only on the Enhanced Tang Nano 20K. Do not reflash MCU or permanent FPGA flash. Power-cycle to return to your existing flash image.

1. Stock ROM 01 at 2.8 MHz (no TWGS); note cold boot and 80-column text.
2. Run Stripes for at least 3 full up/down traversals with simultaneous native RGB and HDMI; verify both text palette passes, both borders, full top/bottom traversal and reversals only where native reverses. Check whether left/right/active stripe aligns within one native scanline and whether stripes jump, freeze or tear.
3. Exit Stripes; text colors should recover. Check MCU console/menu and Videx if available.
4. Run FTA X-MAS Split, Colors by Deluxe, Synchro Cyclo; verify previous SHR rendering. Check MOD, DOC, and Internet radio audio.
5. Only if those pass, try ROM 03 stock, then accelerator configurations separately.
