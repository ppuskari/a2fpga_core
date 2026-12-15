# M9 External Beta 1 — unified candidate

This branch consolidates the known working December 12 FPGA and December 14 MCU source levels, with the gateway A1.1 additions. It is a source consolidation, NOT a newly hardware-validated binary pair.

| Component | Pinned origin |
|---|---|
| A3R1 FPGA, asset preparation, RTL tests | ppuskari/a2fpga_core@77da7f7d6d709f721b3ba1194a5ca591b2c222a5 |
| Radio A1 MCU and gateway | ppuskari/a2fpga_core@a9504e00453a4a86d2b6b918085f3ac83444db17 |
| Gateway A1.1 control additions | ppuskari/a2fpga_core@7648d71a067602e8cf364bcb87d37e92c94d9f8a |
| NTP player source and five-retry tests | ppuskari/NinjaPlayUniversal@b8d4cfc9fb488e3f7a6743796d1c273138a8b465 |
| Published NTP executable | ppuskari/NinjaPlayUniversal@3f5fbc5c0ae588028ffb6c8d2bc0531689ca649f (dist/a6r4/NTP8.SYSTEM) |
| A2MEDIA current source reference | ppuskari/a2media.system@db8b61d22b2162c294c295c40a55d8540ccbea8c (not established as exact disk executable provenance) |

The A3R1 and M9 branches diverged; do not replace the A3R1 FPGA with the uncorrected M9 tree. The unified tree restores the A3R1 connector, DOC, sound GLU, ROM preparation and regression changes while retaining M9 MCU firmware. Experimental SD burst write excluded. No runtime MCU radio protocol change. Native A2RADIO.SYSTEM not implemented.

## Deployable disk

Expected path: deployment/M7-A6R4-R5.po
Size: 8388608 bytes, 16384 ProDOS blocks.
SHA256: 4b9b37be4357f1f3588c44709176d00deca359e490ff3d243124224eb0a26bae
NTPDIAG.SYSTEM: 19941 bytes, SHA256 0819c148e601fa2bec092e216682240a90e4d3af4f928fbad3aec35917311895
The extracted NTPDIAG.SYSTEM matches the successful five-retry CI artifact byte for byte.
A2MEDIA.SYSTEM (4658 bytes) and the legacy diagnostic players remain on the image. The older diagnostics are intentionally preserved. This release uses the pinned disk rather than rebuilding every historical app.

If the binary is not yet committed, place the exact verified disk in deployment/ or pass -DiskImage to Build-Beta1.ps1. Do not use an older 800 KiB image. The build helper refuses a mismatched disk hash.

## Windows build

Clone the named branch (not main, not detached HEAD). Existing dependencies: Gowin 1.9.9 toolchain, Bouffalo SDK, XuanTie RISC-V toolchain, Python 3 and verified SynthLAB ROM source or cached assets. FPGA must use a2n20v2_enhanced_fb.gprj / top_fb.sv, not legacy top.sv.

From repository root:
```powershell
.\Build-Beta1.ps1 -DevRoot "C:\AppleIIgsDev_02" -GatewayIP "192.168.7.74" -Jobs 4 -Offline
```
Omit -Offline when verified assets are not cached; alternatively supply -SynthLABDisk. Supply -GowinCli if auto-detection fails. Change gateway IP for each network; 0.0.0.0 default disables the configured remote endpoint. The build helper stages FPGA .fs, MCU .bin, build manifest, disk, gateway files, README and SHA256 inventory into a new output directory. No automatic flash. Inspect FPGA timing, resource report and MCU linker/manifest; preserve known good images, test SRAM before flash. The build helper has not been run on Windows yet.

Individual builds: .\Build-M4-FPGA.ps1 Build -Offline ; .\M4.ps1 Build -DevRoot "C:\AppleIIgsDev_02" -Jobs 4 (set A2XBUS_SERVER_IP/PORT and A2XBUS_RADIO_IP/PORT first, 48721 and 48722).
FPGA: boards/a2n20v2-Enhanced/impl/pnr/a2n20v2_enhanced_fb.fs
MCU: boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/build/build_out/a2n20_bl616_host_bl616.bin

## Acceptance

Original A3R1 FPGA + Radio A1 MCU hardware exercised: internet radio, FTP RETR, FTP STOR (one rebuffer), automatic recovery, extended soak. Rebuilt unified binaries require timing closure and hardware acceptance. Gateway A1.1 catalog/control requires separate testing; original A1 PCM script remains included. Use trusted LAN only; radio IP compiled into firmware. No native radio UI yet. External beta should retain original known-good binaries until unified rebuild has passed.
