# M10 A7 — local core to A2XBus PCM publishing (experimental)

Parent A6 bac961658b1d88e66144a1e7da3b570286051e39. Keep A6 FPGA, MCU,
and disk as rollback. A7 requires both new FPGA and MCU to publish; radio
receiver, FTP, virtual slots, Apple clients and Debian A6 wire service unchanged.

## Data path

FPGA pixel-clock calibrated core stereo samples (DOC / AY / SSI) at 44.1 kHz
-> four CRC-checked 256-frame dual-clock banks -> SPACE6 high 9 aperture ->
BL616 low-priority WRAM-backed task -> A6 TCP port 48725 -> Windows/Linux subscriber.
Tap precedes MCU PCM mix to avoid feedback from incoming network audio. MCU MOD
playback and the separate C030 speaker mix are not included. No source sample
rate conversion. 1,411,200 bit/s PCM plus 20-byte AXB1 header per 1024 bytes.
The 4 KiB capture ring adds no SDRAM port; CDC uses gray bank ownership and
stable completed-bank payload/CRC. Capture is off after reset. Overflow drops
newest frames without blocking local playback. There is no guaranteed real-time
network latency and no adaptive receiver clock correction in this pilot.

MCU publishes OPEN 0x14 with exact FORMAT, checks ACK, and sends 0x13 PCM
with monotonic seq, flags 0, CRC32. Each 1024-byte FPGA bank additionally passes
CRC16 before being queued to TCP. On CRC failure retry the same bank in bytewise
mode, never transmit a known corrupt bank. SPI chunks of 128 bytes release the
shared bus lock between frames. No changes to the original radio path. A7 task
is manual-only; if WRAM task allocation unavailable, publishing is disabled.
No credentials, no WAN exposure; trusted isolated LAN with explicit gateway
source/subscriber allowlist. No recording or boot-time connection.

## Build on Windows

Clone branch petar/m10-a2audio-a7 into a fresh directory under AppleIIgsDev_02.
Build FPGA with .\\Build-M4-FPGA.ps1 Build -Offline (or provide SynthLABDisk).
Read the fresh Gowin timing report: setup/hold endpoints zero, TNS zero, Fmax
meets constraints. Do not flash on timing failure or resource overrun.
Build BL616 with A2XBUS_SERVER_IP=192.168.7.74, A2XBUS_RADIO_IP=192.168.7.74,
A2XBUS_RADIO_PORT=48722, A2XBUS_REMOTE_ROUTE=1,
A2XBUS_PUBLISH_IP=192.168.7.74, A2XBUS_PUBLISH_PORT=48725;
.\\M4.ps1 Build -DevRoot C:\\AppleIIgsDev_02. Inspect actual SDK build, linker
size, manifest and WRAM availability. Stage2-only programming, retain prior
golden bits; never program Stage1. Existing 8 MiB A6 disk is compatible.
CI rebuilds the same disk under A7 name, runs NMOS client and A5R2 simulations,
A7 native host mock and standalone capture RTL simulation. CI does not synthesize
the full board or compile the BL616 SDK binary.

## Lab procedure

1. Debian A6 service: python3 -u a2xbus_publish.py serve --bind 192.168.7.74
   --publish 192.168.7.72 --subscribe 192.168.5.235:192.168.7.72 .
   No A7 gateway source change; retain radio gateway running separately.
2. Install rebuilt FPGA (SRAM first) and matching Stage2. Verify ordinary
   DOC/MOCKINGBOARD, radio, MOD, FTP, keyboard, Apple mailbox before A7.
3. Telnet console to card, lowercase v starts publication; uppercase V stops.
   Expect AXPUB OPEN A7 44100 S16LE LOCAL CORE, then AXPUB RUN every 5 seconds.
   BLK should advance ~861 per 5 seconds (172.2656 blocks/s); DROP and CRC
   should remain zero, ALLOC+0, check SPI max and local audio stability.
4. On Windows (from tools/a2xbus, sounddevice installed):
   py -3 a2xbus_publish.py list --host 192.168.7.74
   py -3 a2xbus_publish.py listen --host 192.168.7.74 --source 192.168.7.72 .
   Play local DOC audio; validate L/R and sample continuity; stop with Ctrl+C.
   The server's prefill and output driver add latency above the FPGA ring.
5. Run 30 minute soak, radio reception and FTP separately and together;
   compare 10/20 MHz SPI and note CRC fallback, drops, local glitches,
   AXPUB/SERVER counters and memory. Stop publication before firmware updates
   or SPI benchmark; do not claim coexistence without physical testing.

Actual Gowin timing, BSRAM inference/resource budget, SDK linker/stack,
SPI throughput and network jitter are all hardware acceptance gates.
