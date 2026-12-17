# M10 A2AUDIO A7R1 — SDRAM isolation and reconnect diagnostic
Parent e96e053f505ef0a87b2e4627ea86867a63269888 (A7). No FPGA RTL, mapper, slot,
wire protocol or Apple-client ABI changes. Continue using the hardware-validated
A7 FPGA; A5R2/A6 FPGA do not support local PCM publishing. Keep previous MCU and
disk for rollback. This is diagnostic software, not a proven hardware repair.

## Windows PowerShell (one line each)
```powershell
Set-Location C:\AppleIIgsDev_02; git clone --branch petar/m10-a2audio-a7r1 https://github.com/ppuskari/a2fpga_core.git a2fpga-m10-a2audio-a7r1
Set-Location C:\AppleIIgsDev_02\a2fpga-m10-a2audio-a7r1; $env:A2XBUS_SERVER_IP='192.168.7.74'; $env:A2XBUS_RADIO_IP='192.168.7.74'; $env:A2XBUS_RADIO_PORT='48722'; $env:A2XBUS_REMOTE_ROUTE='1'; $env:A2XBUS_PUBLISH_IP='192.168.7.74'; $env:A2XBUS_PUBLISH_PORT='48725'; .\M4.ps1 Build -DevRoot C:\AppleIIgsDev_02
Set-Location C:\AppleIIgsDev_02\a2fpga-m10-a2audio-a7r1; .\Build-M4-FPGA.ps1 Build -Offline
Set-Location C:\AppleIIgsDev_02\a2fpga-m10-a2audio-a7r1\tools\a2xbus; py -3 a2xbus_publish.py listen --host 192.168.7.74 --source 192.168.7.72
```
FPGA build is optional; no new bitstream is required. If building, verify fresh
Gowin timing report: setup and hold violated endpoints zero, TNS zero and Fmax
meets constraints. MCU build marker checks and source+binary manifest apply;
do not program absent a successful SDK compile or if heap/stack are inadequate.
Stage2 only. Retain Stage1 and the known working A7 bitstream.

## Debian
The existing A6 publication service and radio gateway remain wire-compatible.
Run one instance of each in separate terminals. The new Windows listener
retries transient transport errors with 1–5 second capped exponential backoff
(use --once for previous one-shot behavior). The MCU reconnects only after
manual lowercase v enable; uppercase V cancels retries and disables capture.
FPGA capability/CRC or malformed format/ACK faults still stop deliberately.

## Hardware isolation test
Stop Apple jukebox, MOD, radio receiver, FTP transfers and publication (V).
Enable FTP guard (7 toggles; confirm ON). Use 8 (10MHz), wait for confirmation.
Lowercase e in the MCU telnet console starts the 256KiB private SDRAM lab,
uppercase E requests stop. The OSD media-mailbox menu has equivalent controls.
Wait for SMM R1 LAB PASS or FAIL; the test can take several minutes.
It allocates an exclusive SMM_MEDIA region; it never writes the DOC bank,
staged NTP, SD storage or another allocation. Six cases: BYTE/BURST writing
then SINGLE/BYTE/BURST reads of the full allocation. A non-burst MCU build
runs two read cases. Each case reports tested bytes, mismatches, exact XOR20
high/low errors and other mismatches, with the first address/expected/actual.
Repeat at 20MHz (9) only after the previous run ends. Repeat at 10MHz with
publisher on (v) and Windows listener, compare AXPUB drops, then stop lab.
Only one variable per run. No FTP uploads during the lab. Do not load another
song during the lab. Real NTP staging: failure E=10 is the independently
scanned CRC mismatch; snapshot captured BEFORE abort clears the allocation.
SMM R1 SCAN PREFIX is first failed CRC checkpoint (prefix length), SMM R1 FULL
PREFIX is first failed full-bytewise-pass checkpoint, not an exact byte offset.
SMM R1 BIT5HI/LO/OTHER count observed initial write/readback mismatches before
fallback. Scan mismatch CRCs cannot identify a bit unless actual expected
bytes are available; the synthetic lab supplies those bytes independently.
1KiB direct stage and scan budgets reduce monopolization of the SPI bus;
measure staging latency and publication drop counters rather than assuming a
throughput improvement.

## Disk / tests
CI compiles A2RADIO.SYSTEM with ca65/ld65, runs the existing NMOS client and
publisher tests and repacks the same 8MiB M7-A6R4-R5 base under A7R1 name.
The Apple NTPDIAG binary is carried unchanged; its precise retry limit is not
changed or verified by this branch. The existing client recovery behavior is
retained, not replaced by the MCU. The MCU lab needs no Apple disk change.
Native mocked SMM tests inject bit-5-high faults, verify all counts and
allocator cleanup; A7 tests cover network failure, reconnect, explicit stop,
CRC fail-closed, and Windows subscriber backoff. CI does not compile the
BL616 SDK binary or synthesize/place-route the full FPGA.
