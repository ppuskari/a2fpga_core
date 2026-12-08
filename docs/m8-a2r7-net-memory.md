# M8 A2R7 — network memory redistribution and FTP timing

Parent bfeb9a681f5c46c90a69b9a4e806c897c7940956 (A2R6).
MCU only. Preserve A2R5 WRAM-first catalogs, A2R6 counters, FPGA HDL/6522 VIA timers, audio caches, stack sizes, TCP windows, SD burst read/legacy write, FTP 4 KiB buffer and broker scheduling. A2MEDIA concurrent testing deferred.

## Measured baseline
A2R6 startup PBUF peak 1/16, wildcard search TCP PCB peak 10/10, lwIP heap peak 8000/8192; TCP used 2/10 after search. RETR 208–210 KB/s, PBUF peak 2, heap/TCP MEM errors 5. STOR 47–51 KB/s, PBUF peak 5, no PBUF errors, cumulative heap/TCP MEM errors 7. RX allocation/input failures 0, TXERR remained 2, no reported TCP drops. FTP LIST FAILED observed; cause not established. Legacy SD writes issue 512 byte transactions per sector; measure contribution.

## A/B profiles
Set A2_NET_PROFILE before M4.ps1 Build (fresh configure); default TUNED.
- BASELINE: PBUF 16, MEM_SIZE 8192, TCP PCB 10. A2R6 memory sizing with new timing.
- HEAP_ONLY: PBUF 16, MEM_SIZE 16384, TCP PCB 10. Isolate heap increase; costs 8 KiB WRAM.
- TUNED: PBUF 10, MEM_SIZE 16384, TCP PCB 12.
All PBUF size 1600, TCP_SEG 32. SDK MEMP_NUM_NETCONN derives from TCP PCB count (21 -> 23), ALTCP/socket-dependent allocations may grow. Raw PBUF savings ~9696 B minus 8192 B heap growth and ~352 B PCB growth = ~1152 B before dependent pools/alignment/allocator overhead. Verify map/runtime, not guaranteed net gain. HEAP_ONLY leaves ~13 KiB WRAM before catalog; avoid stress if headroom insufficient. No SDK edits. SDK opt.h checks __has_include("lwipopts_user.h"); local wrapper includes stock config and overrides unguarded definitions before defaults derived. App compile-time check and runtime NET PROFILE MISMATCH check actual linked heap/PBUF/PCB. M4 records profile in manifest; same commit can yield different binaries.

## FTP timing
Existing FTP data loops use new timed broker opcodes appended to enum. No new allocation, task, buffer, SPI, scheduling change or per-packet output. Adds 4 B to fs_req_t and stack-local totals. Only timed FTP disk ops bracket FatFS; MOD/media paths use original ops. Four lines after data close and final control reply:
- FTP PERF RETR/STOR OK/FAIL KIB=... MS=... (completed chunks, time from data-loop entry through final control reply; excludes open/accept).
- FTP PERF B/S=... CHUNKS=... (bytes/sec, not KiB/sec; incomplete failed chunks excluded).
- FTP PERF MS FAT=... WAIT=... NET=... (FatFS wall time including preemption; request total minus FatFS = broker/handoff/scheduling wait; NET = send_all or recv wall time, not physical wire time).
- FTP PERF CLOSE MS=... (file close, lock release, data socket close).
64-bit timer/accumulators, integer ms; no per-chunk output or division. Existing mounted-file protection, broker ownership and error semantics unchanged. Manual console output still has cost. Target compile and physical testing pending.

## Validation
1. Build TUNED, check CMake/manifest, flash Stage2 only. NET HEAP capacity 16384, PBUF 10, TCP 12, CONN 23; no PROFILE MISMATCH. Check map and MCU MEMORY SNAPSHOT.
2. Same unmounted 20–50 MB file in both directions; compare hashes after round trip, client speed, FTP PERF lines and NET snapshots. Do not overwrite mounted images.
3. Repeat with 500-file jukebox, Telnet, Apple II NTP VIA playback. Check PCM UDR/ERR, catalog placement, memory minima, audio/timing.
4. If needed BASELINE or HEAP_ONLY same commit for isolation. Identical file/client/SD/workload, reboot between runs; compare errors, throughput, PBUF peaks.
5. M9 SD write acceleration and A2R8 RAM-only benchmark remain separate. No claim of performance gain until measured.
