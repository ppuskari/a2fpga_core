# M8 A2R2 heap recovery — 2026-12-06

Parent: 83b407a5c2a4d93fc513930e039e699ea4886719 (M8 A2R1 Lean). No FPGA, audio engine, M2 protocol, flash settings or network configuration changes.

## Hardware evidence
IIe /PROTRACKER/14 picker succeeds: RAW=500 MODS=499. Two jukebox scans fail identically at TRACK 288, CHUNKS=5, NEED=11, FAIL MEM=4352B NAMES=4316B DIRBYTES=14B FALLBACK=1. That is a reproducible recoverable malloc failure in the jukebox's filename chunk allocation; the firmware cleans up. It is not evidence of an SD error or proven leak. Mean name storage 4316/288=14.99 bytes including NUL.

## Decision
The console picker in disk.c used a permanent 512 x 81-byte array = 41,472 bytes. Even when closed this competes for SRAM with the linker-managed libc heap. The SDK uses FreeRTOS heap_3; raising configTOTAL_HEAP_SIZE does not resize this heap.

Replace only the fixed-width console snapshot with 24,576 bytes of packed NUL-terminated names and 512 uint16 indexes (1,024 bytes), high bit directory flag, lower 15 bits offset. Two uint16 counters add 4 bytes; old int count was 4 bytes. Nominal static storage reduction 15,872 bytes (15.5 KiB), subject to linker alignment and whether the reclaimed section feeds the malloc arena. No heap allocation and no SPI traffic added by this data structure. The 512-entry cap and existing 80-byte external page ABI stay. Sort only indexes; page copy reconstructs exact original strings. The 24 KiB aggregate name budget is a new limit: 512 names average <=48 bytes including NUL; 79-character per-name max stays. Aggregate overflow returns explicit error 101, no partial success. Unusually long-name folders might need future SDRAM spill, but normal 499-track catalog estimated ~7.3 KiB. Keep separate Apple browser and jukebox catalogs for concurrent operation. Do not shrink the proven MOD caches or network buffers.

## Build and validation
MCU-only: `git clone --single-branch --branch petar/m8-split-slots-a2r2-picker-heap https://github.com/ppuskari/a2fpga_core.git "C:\AppleIIgsDev_02\a2fpga-m8-split-slots-a2r2-picker-heap"`
`Set-Location "C:\AppleIIgsDev_02\a2fpga-m8-split-slots-a2r2-picker-heap"; .\M4.ps1 Build -DevRoot "C:\AppleIIgsDev_02" -Jobs 4`
Keep M8 A2R1 FPGA and MCU rollback. After successful compile compare linker memory map/BSS and heap region with A2R1. Confirm PICK PACKED log then test /PROTRACKER/14 twice, next/previous/start selected, A2MEDIA while playing, FTP upload/download during MOD+MB, repeated folders, Disk II boot. Record playlist count, PCM UDR, USB responsiveness. Target 499 tracks and zero allocation failures. Host-side test in tests/test_picker_catalog.c; cross compile and hardware remain required. If still low heap, inspect exact MCU .map and allocator arena, then move catalog payload to SDRAM or share safely; do not reduce caches blindly. M10 stays isolated until this regression is understood.
