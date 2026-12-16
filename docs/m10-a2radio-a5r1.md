# M10 A5R1 — diagnose rebuffering during remote route polling

Parent A5 f6ebb527d50cee6a79d74eca4de9fde6ebd15781. No changes to FPGA, PCM protocol, ProDOS client or Windows client. MCU diagnostic source changes plus optional gateway timing.

The A3 control RPC poll is owned by media_mailbox_task (10 ms loop), whereas PCM is owned by mod_audio_task (~1 ms loop). They share CPU scheduling and lwIP resources; FPGA SPI and other services also contend. The observation that rebuffering increased with route polling is a hypothesis, not yet a demonstrated cause. FIFO reset erases the old instantaneous underrun value and sampling only occurs at READY. The PC v1 status bytes may not be atomically latched. A5R1 keeps original buffering and recovery behavior and adds no extra SPI reads, heap allocations, tasks or on-wire messages.

## A/B toggle
Build with A2XBUS_REMOTE_ROUTE=1 and the fixed radio IP. M4.ps1 enforces this on A5R1 and records it in the manifest. In Telnet console mode (not menu), lowercase z suspends background polling; uppercase Z resumes it. Existing PCM playback and local Apple commands are unaffected. Remote Windows play/stop requests are not serviced while paused and may expire; use local R/Apple K if needed. Default on after reboot. A pause cancels in-flight background control on its owner task; a command already delivered before the pause cannot be undone.

## Diagnostic fields
All timing fields in microseconds (us) unless explicitly stated. Original AXR BLK/LOW/UDR/RB/ALLOC every 10 s unchanged, except LOW retained across prefill. AXT and AXP at most every ~30 s of uninterrupted playback or on rebuffer/stop. Maxima cover the interval since previous diagnostic report. At recovery snapshot raw values before the existing reset:
- AXRB N, SEQ, FREE, UDR, D, SUM: recovery number, pending PCM sequence, raw free stereo frames, raw observed underrun counter, modulo-16-bit change, cumulative observed change for this stream. These are observations, not guaranteed lost sample counts; status is not atomically latched. No extra sampling added.
- AXRB RXAGE, WRAGE, POLLAGE: age of last successful socket receive, last completed SPI PCM write, latest route poll start.
- AXRB PEND, BUSY, EN, STEP, SAGE: age of latest poll termination, approximate background RPC in-flight flag, enabled flag, elapsed service time of last route step, age of that step. UINT32_MAX denotes no observation; timestamps are unsigned low 32-bit microseconds, modulo about 71.6 min. Cross-task snapshots are approximate.
- AXT T, RX, FR, WR, SPI, RECV: max interval between audio task poll entries, successful recv calls (includes normal FIFO backpressure), elapsed frame assembly time, interval between PCM writes, elapsed SPI read/write call time (including mutex wait), elapsed recv call time. These are observed service intervals, not packet arrival timestamps on wire.
- AXP EN, BUSY, N, OK, ERR, CAN: enabled, busy, polls attempted/completed since last diagnostic line, lifetime failed/cancelled totals. AXP RTT/MAX and STEP/MAX: last and lifetime max route RPC RTT and actual elapsed time of one mailbox control service step (includes scheduling).
- AXR UDRSUM: cumulative observed underrun change since stream opened, retained across FIFO resets.

Start gateway with prior flags plus --timing for AXGW. AXGW GAP tagged with sequence at >=35ms send-completion gaps, at most one per 2s per stream. AXGW 30s summaries count gaps and max decoder/relay read vs send waits. Gateway timings measure socket send completion, not arrival on MCU; TCP backpressure can create large gaps that are not starvation. Relay supports same metrics. Compare MCU AXRB SEQ with gateway AXGW SEQ, allowing for socket/FIFO backlog.

## Test method
Use the same known stable station, no station changes, no FTP transfer, no directory browsing, same SPI rate, same metadata setting. 5–10 min ON; lowercase z, verify AXP EN=0 and N=0 over settled window, 5–10 min OFF; uppercase Z, 5–10 min ON. No restarts needed, use differences in RB over equal elapsed periods. Then repeat with active browser and FTP individually if needed. Record both Telnet and gateway logs. Don't change prefill or polling cadence until evidence identifies whether network, task scheduling, SPI or FPGA status caused the events. Diagnostics have small but nonzero overhead, especially OSD logging; keep logging conditions the same throughout.

CI compiles actual MCU radio and control sources with native mock lwIP/FPGA/timer APIs and injects underruns and route cancellation. This is not a BL616 SDK build or hardware validation. Use local M4.ps1 Build with existing SDK and toolchain paths; flash only the stage2 MCU binary. Existing A5 disk and Windows client remain valid.
