# M8 A2R2 heap recovery experiment

Parent 83b407a5c2a4d93fc513930e039e699ea4886719. M8 hardware report: 500-file MOD folder loading now fails with heap errors. Exact failure log and link map not supplied; distinguish soft catalog OOM from fatal E1. Do not assume leak, fragmentation or a particular allocator is proven. The SDK uses heap_3 wrapping libc malloc, not configTOTAL_HEAP_SIZE.

## Changes
- Compact 512 M2 browser index entries from 8 to 4 bytes on RV32, using existing filename chunk ID and offset, preserving sorting and separate browser/playlist lifetimes.
- Pattern cache 16 -> 8 1-KiB pages by default. All 1..8 channels and max 128 patterns remain supported; max cache miss remains 2 KiB. 8-KiB per-voice sample caches unchanged (64 KiB total), 2-KiB windows unchanged. No changes to storage, network, speech, slot mapping, instrument loading, FPGA, or source payload capacity.
- Failure-only allocation probe uses same scheduler-serialized libc allocator as existing catalogs. Reports a successful allocation size (16K down to 256), not total free or exact largest block. No persistent allocation or logging in allocator critical section.

Estimated static SRAM payload reduction: 8192+2048 = 10240 bytes, plus 8 fewer pattern slot metadata entries (likely 160 B on RV32). Actual linker heap benefit depends on linker sections; compare map/ELF before and after. 16-page option remains via macro if regressions arise. No claims of fixed heap failure until hardware.

## Acceptance
1. Build MCU only using M4.ps1 Build; retain original M8 FPGA and Stage2 recovery.
2. Test 500 entries with MCU picker, A2MEDIA, both catalogs resident, start-at-file, next/previous, repeated folder changes. Keep network enabled. Test concurrent FTP/Telnet, Enhanced 128K MB, 4/8ch MOD; inspect PCM UDR, PF/B/E/PH/EV and responsiveness. Compare same MODs/conditions to A2R1.
3. If OOM persists capture exact console and HEAP ... PROBE values and linker .map/.elf. If fatal E1 capture screen; direct catalog allocations do not call fatal hook.
4. Do not merge into M10 until M8 validates. If more memory needed, investigate catalog backing in an explicitly reserved SDRAM region, cache sharing, linker and stack high-water marks. Avoid speculative cuts to networking buffers or proven sample cache.
