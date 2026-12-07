# M8 A2R4 packed picker + heap telemetry

Parent c805b73f3410444b831321e062e09ccf617b7ea5 (A2R3), incorporates console picker from ff9e1fab0b504013d74a7944a3e6fe0506de3fdd. Preserve the validated 8 KiB MOD pattern cache and 64 KiB sample cache, packed M2 index, independent jukebox and FTP state, and all A2R3 heap/stack instrumentation. No FPGA changes.

Old disk snapshot: 512 x 81 = 41472 B. New static name arena 24576 B + 1024 B indexes + 4 B counters (replacing old 4 B count): nominal BSS reduction 15872 B (15.5 KiB), subject to linker alignment. No dynamic filename allocations or added SPI traffic. 512 entries and up to 79 chars per name unchanged; new aggregate 24576-byte name budget including NULs. Overflow returns explicit 101, not a truncated list. Directory-first sorting and 48-entry page fetch retained. Picker completion still emits A2R3 heap snapshot. The separate M2 browser and jukebox catalogs are unchanged.

Source-only integration. Verify native test (tests/test_picker_catalog.c), cross-compile Stage2 with M4.ps1 Build, compare linker .map and BSS against A2R2/A2R3, test root /PROTRACKER/14 and /15, paging, long-name overflow, start selected, disk image and instrument picker, simultaneous A2MEDIA/8CH/hybrid/FTP. Capture PICK PACKED and MEM lines; verify UDR=0. Keep A2R2 rollback. M10 remains isolated until hardware qualifies A2R4.
