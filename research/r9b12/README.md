# R9B12 stability isolation

Both Enhanced builds use the 58e3aa4 (R9B9) scan timer, automatic Cyclo marker, frame writer pacing, DOC and SDRAM scheduling. Only use SRAM. Do not replace flash or MCU firmware.

* R9B12 registers the Gray write pointer on the same 108 MHz edge as the FIFO write. The binary pointer and Gray register both use the incremented value. There are still two destination synchronizer stages. An XOR tree driven by a changing binary pointer could previously glitch on carries. Physical skew still needs verification. The clock-domain false paths are unchanged.
* R9B12L also limits the framebuffer to 131072 packed words. A 17-bit offset covers all three geometries. The saturating line base and bit 17 check stop further writes on a long loss of frame sync. Read and write addresses are zero extended to the 21-bit interface. This is containment, not a correction for vertical displacement.

Run python research/r9b12/check.py -v for the model. The Verilator bench drives the production memory crossing with 1536 single and paired beats per phase. Digital tests do not simulate analog skew. For hardware compare text, DOC playback, Colors by Deluxe, GS/OS 6.1 startup, FTA Split and Synchro Cyclo against the flashed R9B9 on the same machine. Record filename and scene. Stop on snow, text corruption or audio faults.

See https://www.verilogpro.com/asynchronous-fifo-design/ for Gray bus skew requirements.
