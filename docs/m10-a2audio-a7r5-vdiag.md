# A7R5-VDIAG – passive DOC/80-column video investigation

Parent: A7R4-KEYS, 5fc7f4c6ce70cadee728f7134a5679cc2e14a47c.
No functional audio, SDRAM arbitration, video timing, ProDOS, gateway or
Windows changes. The only new SPI space is SPACE6:A00000; PCM receive high 8,
capture high 9 and existing data streaming remain independent. This build
necessarily changes placement/routing; it is a diagnostic experiment only.
If symptoms disappear, don't consider the root cause fixed.

## Readout

Telnet to a2fpga, console mode (not menu). G clears cumulative observer
counters without resetting audio or cancelling any outstanding request;
g reads a 40-byte immutable snapshot. Clearing during a pending transaction
retains its ownership and age. Do not run the invasive bus/SMM benchmark.
No periodic polling, no logs to OSD, no new SDRAM port. Counters saturate
(16-bit faults, 32-bit DOC request/response); FRAME saturates after around
18 minutes of 60Hz video. Clear for each interval.

VDIAG V1: SPI (configured), FRAME, LEASE, VIDEX, VGC, OSD, COL80 (effective Apple
plane soft-switch; VIDEX is independent). FB: WRDROP, RDDROP (read-word FIFO
full on ready; data not pushed), LATE, NOTREADY, UNEXPECTED response.
DOC: REQ/READY, MAXCLK (oldest outstanding age in 54MHz logic cycles),
OVERLAP, ORPHAN, BUSY (request while available low), PEND. If OVERLAP nonzero,
the response identity and exact latency are ambiguous. APPLE: CHUNKMISS
(next 28-pixel chunk consumed with fe_done false; selected Apple plane only),
MAXCLK (oldest outstanding shadow read age), OVERLAP/ORPHAN/PEND. Neither
MAXCLK is a precise physical SDRAM timing measurement; divide by 54 for us.

## Controlled test

Use 20MHz SPI initially, A2XBus publishing off (V), FTP disconnected.
In native IIe 80 columns with Videx slot disabled, clear G; wait 15s idle,
g. Clear G again; start known 4-channel NTP. Once settled, G; observe 15s,
g as soon as snow is visible. Repeat 8-channel, 40-column if supported,
MOD and radio. Record exact song, flags, whether stopping immediately clears
the snow. Separate runs with fan/10MHz only after baseline.
If CHUNKMISS rises ONLY in failing mode, prioritize shadow fetch/expand
deadlines. If RDDROP/UNEXPECTED increase, inspect framebuffer FIFO/CDC.
If LATE/NOTREADY increase, inspect scanline timing. Zero counters with snow
suggest wrong data/arbitration response routing, electrical or P&R margin.
The observers cannot detect all data corruption. Use the previous matched
bitstream/MCU as rollback.

## Build (PowerShell)
Fresh clone branch petar/m10-a2audio-a7r5-vdiag; Build-M4-FPGA.ps1 Build -Offline
selects the framebuffer project. Inspect full Gowin setup AND hold timing,
unconstrained paths and utilization; never flash a failing candidate.
M4.ps1 Build -DevRoot C:\AppleIIgsDev_02 with existing fixed LAN env vars.
Use SRAM FPGA load first; flash Stage2 only with established updater. No
Debian or Windows deployment changes, existing A7R4-KEYS PO compatible.
CI checks observer RTL, existing simulations and ProDOS package; it does not
run Gowin full P&R or Bouffalo SDK build.
