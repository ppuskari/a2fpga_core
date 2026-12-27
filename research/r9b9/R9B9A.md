# R9B9A • HDMI recording candidate

Gowin V1.9.9 Beta-4 Education, Enhanced framebuffer, P1/R2, automatic CYCLO_SIDES=1. The marker comparison defaults to Y 640–647, outside VIC 2's entire 858 × 525 frame. CYCLO_MARKER=1 restores Y 96–103. Keep this guard in mind if changing the video format. This preserves the mux structure. Constant-folding the overlay out of the first build missed timing. Automatic detection, side selection, SDRAM logic, clocks, constraints and audio are unchanged from R9B9.

Run python research/r9b9/check_marker.py and .\Build-M4-FPGA.ps1 Build -PlaceOption 1 -RouteOption 2 on the correct branch. Recheck each new output independently. The tracked .fs in impl/pnr is historical.

Saved test image SHA-256 29272eeacd905c8be7669344a52baa5b1d99605c216c7ba157c6d86635cfca49. Logic 58.749/54 MHz, SDRAM 133.033/108, pixel 36.284/27, SPI 101.760/20. Zero setup and hold endpoints violated, zero TNS. Generic clock routing warnings remain for clk_d and spi_sclk_d. The timing report does not prove CDC behavior.

SRAM only. Leave the running Stage2 and disk alone. Test ROM 01 2.8 MHz, acceleration off, cold boot text, SHR, FTA Split, Colors by Deluxe, Cyclo side and staircase effects, reset and DOC/MOD. Keep R9B9 as rollback. Hardware acceptance pending.
