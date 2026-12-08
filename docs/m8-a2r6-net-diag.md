# M8 A2R6 — low-overhead wired network statistics

Parent: 762f89bc8364aed00fd48f6d12d332c44d916fa2 (A2R5, tested 500-file catalog, FTP/Telnet, Apple II slot-based NTP).
MCU only. No FPGA/6522/VIA registers, timer or interrupt routing changes; no changes to audio/PCM, SSI, USB DMA, scheduler priorities, stack sizes, packet pool size, TCP windows or catalog policy. A2MEDIA retained; concurrent A2MEDIA test deferred per user.

## Evidence
SDK 2.3.27 lwIP lwipopts.h enables LWIP_STATS=1. opt.h enables MEM_STATS for internal mem.c heap and MEMP_STATS for fixed memp pools. memp.c maintains capacity (avail), used, max and err; mem.c maintains internal heap stats including capacity, used, max, err and illegal. A2R5 linker map shows 40304 B wifi_bss entirely accounted for by lwIP heap/pools and alignment. Current PBUF_POOL_SIZE=16 and PBUF_POOL_BUFSIZE=1600 are unchanged.
A2R5 measured loaded OCRAM 8516 B, largest 8468; WRAM 13688 B, largest 13464; catalog 8208 B WRAM, no fallback/failure.

## Manual network snapshot
Main menu > MCU NETWORK SNAPSHOT (separate from existing MCU MEMORY SNAPSHOT).
NET HEAP is the lwIP private heap in bytes, not OCRAM/WRAM TLSF. All pool rows are element counts: U/C (currently used / configured capacity), P (peak since lwIP init), E (allocation failures, not necessarily packet losses).
PBUF=packet pool, PREF=pbuf reference/ROM headers, SEG=TCP segments, TCP=active PCB pool including closing states, LISTEN=listening PCB pool, UDP=UDP PCB pool, CONN=netconn objects, INPKT=TCPIP input messages, API=TCPIP API messages.
NET RX ALLOC counts pbuf_alloc failures on the three MCU lwIP Ethernet receive paths. INPUT counts failed netif input submissions where existing code frees pbuf. TXERR counts existing linkoutput failures, not wire-level drops. These 32-bit counters are cumulative since MCU restart; no success-path increment, packet logging or new task. They do not include frames intentionally diverted to the Apple II MACRAW bridge, frames ignored before network readiness, USB hardware errors that never reach these callbacks, or all causes of loss. The same event can affect more than one counter; do not sum as a unique packet loss total.
GUARD is existing recoverable FreeRTOS mailbox/semaphore allocation failure count. HEAP ILLEGAL is lwIP's illegal heap operation count. LINK/TCP DROP and MEM are existing protocol stats; may include normal protocol discards and retryable memory failures. SDK default STAT_COUNTER is 16-bit (can wrap); not modified. Peaks do not reset when snapshot is requested. NET OCRAM/WRAM F are separate live SDK free-byte queries, not a globally atomic cross-pool reading.
Short IRQ-save region copies counters into a stack-local snapshot; does not walk heaps, block, allocate, format, access SPI or perform socket operations. An interrupted multi-field lwIP update may produce a transient inconsistency; repeat snapshot if needed. Output uses existing osd_log after unlocking; manual reporting can still cost console/Telnet time and existing shared SPI redraw when console view is used. No additional background work. Permanent new counter storage: 12 B, plus possible alignment/toolchain effects. Snapshot stack footprint and actual timing/size need target verification.
No changes to normal memory diagnostics: use existing detailed snapshot if needed; new compact network snapshot gives current OCRAM/WRAM free bytes without TLSF walks.

## Validation
1. Compile via M4.ps1 with A2_CATALOG_WRAM=1, check map, binary manifest and A2R6 CMake marker. Flash Stage 2 only, retain FPGA.
2. Run network snapshot after restart with Ethernet and Telnet connected. Verify PBUF capacity 16, heap capacity 8192, NET END. Record current/peak/error counters.
3. Start 500-entry MOD jukebox, FTP LIST/search and upload/download large file; run NTP6502 player using FPGA VIA timer interrupts. Capture network stats during traffic and immediately after, plus separate memory snapshot. Check MOD UDR/ERR and NTP timing/audio by observation. Snapshot does not measure VIA interrupt jitter directly.
4. Repeat sustained transfer in both directions; verify no new errors or unexpected drops, compare measured throughput to A2R5, inspect PBUF/TCP/heap peaks. Repeat snapshot if Telnet drops lines. No buffer reductions until high-water marks under representative workload justify them, including future Pi traffic.
5. A2MEDIA concurrency deferred. Revert to A2R5 if regression.
Source only; target build and physical regression pending.
