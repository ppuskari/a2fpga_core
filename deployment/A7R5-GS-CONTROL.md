# A7R5-GS-CONTROL
Independent fallback for routing: restore all four FPGA files modified
by the original VDIAG change to their exact A7R4-KEYS versions, except
retain the GS slot select change in top.sv. Retain the sound_glu.sv
IIgs DOC ownership bridge. VDIAG module is not included in the Gowin
project and there are no diagnostic event taps or logic in the design.
The MCU, players and host tools are unchanged from VDIAG-GS-LITE;
do not use Telnet g/G on this FPGA, as the VDIAG endpoint is absent.
This isolates IIgs playback and provides an A/B test for the diagnostic
build without making any audio, renderer or SDRAM scheduling changes.
CI checks GS decode/ownership, but hardware timing is not guaranteed.
