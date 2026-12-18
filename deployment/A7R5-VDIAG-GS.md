# A7R5-VDIAG-GS (experimental)

Based on A7R5-VDIAG; all VDIAG counters and MCU diagnostics retained.
The IIgs now exposes DOC V1 and the native transport on the selected
Mockingboard/DOC DEVSEL slot. Built-in GS sound-register snooping remains
unchanged until a write to the selected virtual slot (GLU offsets 0-3 or
transport A) claims the FPGA DOC. Reads/probes do not claim it. Native
GS snooping is suspended during the session; the physical IIgs DOC is
unchanged. Apple reset or switching out of Native/Shared releases the
FPGA DOC. The IIe/II+ path is unchanged.

Setup: IIgs slot 2 and 4 Your Card, slot 3 built-in text; disable both
Videx selectors on the FPGA; Media DEVSEL 2, Mockingboard/DOC DEVSEL
and IOSEL 4, Shared, SPI 20 MHz. P8 player media slot 2, DOC slot 4,
MCU copy Y. Start at Normal CPU speed and retest Fast after validation.

Both FPGA and MCU must be rebuilt from this branch (same diagnostics
protocol as VDIAG). ProDOS volume and Debian/Windows programs unchanged.
Use Telnet g (snapshot) and G (clear diagnostic counters), V (publisher
off by default, toggle carefully). Capture screen and counters in idle,
during NTP, then after stopping playback. Original VDIAG is the A/B control.

The decoder/ownership test extracts actual HDL policy statements from
top.sv and sound_glu.sv; it does not replace board synthesis or hardware
tests. No change to SDRAM scheduling, video timing or audio mixer is
included in this branch.
