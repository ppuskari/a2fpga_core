# A7R5-VDIAG-GS-LITE

Original GS build synthesized but Gowin 1.9.9 Beta-4 Education failed
routing with 463 unrouted nets; 10,310 of 10,368 CLS occupied, 20,030 of
20,736 logic, 94% BSRAM. VDIAG alone mapped to 627 registers, 525 LUTs,
242 ALUs. Compact only the passive VDIAG observer:
- fault counts independently saturate at 255 instead of 65535; clear
  with uppercase G before each brief test.
- outstanding-age maxima saturate at 4095 client clocks (~76 us at
  54 MHz); 4095 means at least that amount.
- frame counter and 32-bit DOC request/ready totals unchanged.
- atomic snapshot remains, no stopping of live event counting.
- same 40-byte V1 protocol, same MCU, no player or host changes.
- explicit read mux and no per-snapshot reset; validity gates reads
  until first capture.
IIgs slot decode and audio/video/SDRAM datapaths unchanged. Rebuild
FPGA only if MCU from A7R5-VDIAG-GS is already installed. Real Gowin
routing and hardware testing are still required.
