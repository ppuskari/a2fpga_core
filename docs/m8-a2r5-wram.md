# M8 A2R5 — WRAM-first catalog allocation and linker audit

Parent: A2R4 51bdd25fcbcfdc90f2bd0d1826b3f584ac774eb5.
MCU-only experiment; FPGA, USB DMA, audio caches, stacks, packed picker and existing network driver policy unchanged.

## Evidence and memory map

SDK v2.3.27 bsp/board/bl616dk/bl616_common.ld.in assigns 160 KiB WRAM with CONFIG_WIFI6/WLAN, 64 KiB otherwise; RAM length = 320 KiB + 160 KiB - WRAM length (minus 1 KiB hole). Thus 96 KiB is already reclaimed by the no-WiFi build. WRAM and OCRAM are not two independently expandable regions. The existing 64 KiB WRAM contains wifi_bss inputs SHAREDRAMIPC, SHAREDRAM and .wifi_ram*, followed by the registered WRAM heap. The 39.36 KiB link report alone cannot identify removable input sections. Do not delete or relocate unknown shared sections, alter bank boundaries or disable the WiFi PLL (also feeds USB and CPU). The M4 build prints map paths and selected symbol lines; inspect the entire wifi_bss input section and its object/library names before proposing linker edits. No SDK files edited.

## Policy

Only the two dynamic CPU-accessed catalogs use explicit kmalloc(WRAM, cache alignment), falling back to the ordinary SDK ANY policy (same as libc malloc) on failure. Both free using kfree, retain existing 1 KiB/512/256 chunk fallback, use the existing scheduler serialization, and do not use fatal pvPortMalloc. No changes to global heap order. FAT paths are CPU strings; no DMA buffer relocated. No static picker relocation: its 25 KiB storage cannot fit the observed free WRAM and would crowd out both catalogs. 
A2_CATALOG_WRAM=0 via environment before M4.ps1 Build makes catalog allocation use normal SDK order for an A/B build. Default 1. Fresh build logs the selected policy. Clear environment override for default. Record the build policy separately; the manual snapshot reports it.

## Telemetry

Existing MEM JUKE/M2 current/peak logical bytes remain. Manual snapshot adds CAT JUKE/M2 O/W/X (actual allocator-reported usable live bytes by pool, X=other), peak per OCRAM/WRAM, failed preferred WRAM attempts (W MISS) and failed final allocation attempts (FAIL; chunk fallback can recover). Pool free minima sampled on every catalog alloc/free attempt in addition to previous lifecycle snapshots; not continuous global allocation watermarks. No allocator scans on these events. Manual-only pool walk reports raw largest block, block count and heap address range; MAP reports linker heap boundaries and wifi_bss size. No extra task, no audio loop logging. Report lines may still be dropped by busy remote console; take idle and loaded snapshots, repeat if missing. 
Expected from A2R4 snapshot: relocating the 8,206 B jukebox request should restore roughly 8 KiB OCRAM under the same 500-file load (subject to allocator overhead), leaving around 13 KiB WRAM before M2. 45-file folders use fewer chunks. Combined capacity is not increased by placement.

## Test on card

1. Build via M4.ps1, verify branch, CMake policy, map path, binary manifest. Use supported stage2 updater only. Never SDK make flash.
2. Cold boot and warm restart; manual memory snapshot. Confirm policy 1, both registered pools, MAP ranges, no catalog bytes.
3. Repeat 500-file jukebox with FTP search, Telnet, hybrid Ensoniq; verify CAT JUKE W nonzero, OCRAM retains headroom, UDR/ERR zero. Heavy 8-channel cheer.mod and large 4-channel test.
4. Browse 500-entry A2MEDIA catalog concurrently; CAT M2 W nonzero; observe fallback and sampled lows. FTP upload/download, disk image and instrument picker regression.
5. Clear each catalog separately (single MOD selection clears jukebox; stop alone does not), check CAT live returns to zero and memory recovers; repeat folder switches and soak.
6. If behavior differs, build with A2_CATALOG_WRAM=0 or roll back to A2R4. Do not merge Pi worker until loaded pool measurements are safe.

Source changes only; target compile and card regression are outstanding.
