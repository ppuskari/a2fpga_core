# M13 integrated release — R70B Standard P1R2

Release line: `petar/m13-integrated-r70b` • frozen R70B source `b07d62ededeef5625ab70b6a1cdadaaf855f4363`.

This closes the M12 integration work using the R69 video architecture and the R70B native DOC master-volume fix. No further RTL tuning is part of this release. FPGA target: a2n20v2-Enhanced Tang Nano 20K, Standard profile, Place 1 Route 2, build stamp 20261228160000. The ROM 01 IIgs at stock 2.8 MHz is the accepted hardware configuration.

## Start here

* [Build, installation and recovery](../../docs/releases/M13-R70B-BUILD.md)
* [User guide and app / routing reference](../../docs/releases/M13-R70B-USER.md)
* [R70B engineering notes](../../research/R70B-native-doc-volume.md)
* [Historical M12 guide](../../docs/M12-INTEGRATION.md), for history only, not the selected FPGA image.
* [AudioFX R6-R1 routing notes](../../tools/a2xbus/audiofx_native/WAVES-R6-R1.md)
* [Host renderer reference](../../tools/a2xbus/audio/README.md)

## Hardware acceptance and limitations

Petar's R70B P1R2 local image passed on the ROM 01 machine. The FTA X-MAS audio is smooth, approximately -14 to -12 dBFS in the tested setup; AirCorgi high approximately -3 to -2 dBFS, medium -20 to -18, low -32 to -30; off works. These are observed program peaks, not a universal transfer-curve specification. The IIgs control-panel level sets the initial DOC master level; applications may override it. The filter is scoped to native DOC output and avoids the rapid gating that made R70A staccato. No music/SFX independence is promised.

R69 video behavior remains intact: Stripes continuous beam colors and mostly aligned borders (one HDMI scanline error is accepted), LowerPlanes SHR side bars and gradient, italic text/backfill and final numeral, Synchro Cyclo, Colors by Deluxe, FTA X-MAS and extended raster effects. These are the tester's checks, not a new cycle-perfect RGB equivalence claim. Do not re-open the video timing changes in this release. Prior P1R2 results from R70A are **not** acceptance of that R70A build.

**Golden FPGA approved January 1, 2027:** the owner confirmed the exact hardware-tested R70B Standard P1R2 binary. Use the [FPGA compatibility pack](https://github.com/ppuskari/a2fpga_core/releases/download/M13-R70B-P1R2-R1/M13-R70B-P1R2-FPGA-compatibility.zip), uploaded by the owner, as the authoritative FPGA artifact. It contains BIN, BINX and FS formats; select one supported by the installed loader. The current loader supports all three. The integrated R1 ZIP and the tracked framebuffer output now use the exact approved compatibility payload. The old release remains historical provenance.

## Integration inventory

| Item | Version / origin |
|---|---|
| FPGA | R70B source above, R69 video; Standard P1R2 is the selected hardware variant |
| Prior integration source | RC2 `9bb0e57d1142cf98e0aeb3c36a7041deb5e3a760`; R70B's MCU, Apple application, host and deployment source trees match |
| BL616 Stage2 | Same RC2 source, freshly compiled from R70B, SDK v2.3.27 `f63a66573fecd4ecbb53f68097b63e50c4631c82`, XuanTie 2.10.2; build profile 192.168.7.74, remote routing enabled. Stage2 address 0x40000 only, no Stage1/efuse/partition images. Compile success, no new hardware flash/runtime acceptance. |
| ProDOS volume | Exact prior M12 A7R7R2 8 MiB image, 16,384 blocks, SHA256 `0fbdf2e8a91d3f5bb668b36a6aecf7f0ba877275f4dc4438b3df2d67f12949c1`. Contains A2MEDIA, MOD/NTP/radio overlays, standalone versions and NTPR5 rollback. |
| PC rack | AudioFX R6-R1, `29301f317791cdba60021b700c273f055d2197f8` rack/CMake code identical; M11-compatible relay retained. Previously exercised on Petar's Windows setup. Build Windows exe locally; no new native Windows rack binary produced. |
| M11-A2 | `fc407a8c9285b0e4c5cf4ceadb960ddf14317f22` engine and vendor code identical, host-side replay/PCM route retained, not a live physical Pico bridge |
| A2XBus | Host console, radio, directory import, receiver/capture, publisher, relay and replay sources integrated |

## Verification

* 66 host Python regression tests passed.
* Five native rack relay Python tests passed.
* Linux C engine test and synthetic demo generation passed; PCM replay loopback verified 16 sequential non-silent 256-frame packets with valid CRC at default port 48727.
* Production native DOC gain RTL simulation passed (16 levels, 544 signed stereo vectors, default divider, short pulse response, owner bypass, mute and reset).
* Standard character ROM and all seven Enhanced audio ROM checks passed.
* Fresh BL616 Stage2 build completed; ROM 476 KiB / 4 MiB, RAM 344,464 B / 415 KiB (81.06%). SDK compiler warnings noted; no compile failure. No flash, signed Stage1 replacement or live LAN programming performed.
* 8 MiB disk catalog and individual app hashes verified against prior kit. The disk was recovered unchanged; the current integration did not claim a full from-source build of the recovered disk.
* Fresh Linux Gowin 1.9.11.03 P1R2 completed: setup 0, hold 0, all reported TNS and violation counts zero. Measured achieved clocks: logic 54.378 / target 54 MHz; SDRAM 116.545 / 108 MHz; pixel 33.591 / 27 MHz; SPI 100.470 / 20 MHz. Logic 20,538 / 20,736; BSRAM 45 / 46; DSP 16.5 / 24. The timing-clean candidate is separately distinguished from the user's exact tested binary.

## Artifacts and acceptance gates

The corrected kit provides the hardware-approved P1R2 in all three formats, the support volume, individually extracted apps (catalog records their ProDOS type and auxiliary value), Stage2 (example endpoint), Windows and Debian/Pi source tools, guides and SHA256 manifest. No private AirCorgi/demos, protected recordings, proprietary plugins, SDK installer or standalone Apple ROM images are included. Treat the earlier full-disk contents as the previously supplied volume; comply with applicable licenses on redistribution.

**Both the corrected integrated R1 ZIP and the compatibility pack provide the same golden FPGA.** All newly built variants require fresh timing and physical validation. For other users, start with SRAM where supported. Keep an existing working MCU with the correct LAN endpoint; the released Stage2 remains compile-verified, not newly hardware-qualified.

The original six-variant Gowin matrix remains intact; the release adds `-Variant P1R2` for one build. See the build guide. `tools/package_r70b_release.py` will package a timing-clean FPGA only when its exact SHA256, original report and Gowin log are supplied, and separately labels a hardware-confirmed SHA256. Do not remove these gates.

## Release freeze

M13-R70B-P1R2-R1 is the consolidated release baseline. The original tag and release remain available for provenance. No active FPGA or MCU source changes are part of consolidation. See [branch accounting](../../docs/releases/audit/README.md). The normal framebuffer output path and the Stage2 build output are the pinned release files; the disk is also tracked in this deployment directory. The fresh independent FPGA timing report in the kit is marked historical and does not certify the golden image.
