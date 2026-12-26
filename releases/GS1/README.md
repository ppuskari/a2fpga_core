# GS1 • Apple IIgs on a2n20v2-Enhanced

This is a hardware test candidate for the Tang Nano 20K Enhanced board, GW2AR-LV18QN88C8/I7. The build passed static timing and software tests. Physical ROM 03 acceptance is open. Keep a working flash configuration and a separate copy of your current MCU firmware and settings.

[Source snapshot](https://github.com/ppuskari/a2fpga_core/commit/6dd718e7812068535a9b070a90bb3211cbf00ba6) · [M12 host services and AudioFX](https://github.com/ppuskari/a2fpga_core/blob/6dd718e7812068535a9b070a90bb3211cbf00ba6/docs/M12-INTEGRATION.md)

From the extracted GS1 directory run `python tools/verify_gs1.py` to check the files before use.

## First test

1. Use only the files in this release. Old files in the project's impl/pnr and firmware_host/build directories predate GS1. Record your working slot map. If you use Super Serial or its Hayes bridge, keep the universal FPGA and firmware together.
2. Test **fpga/GS1-P2R2.fs** in volatile SRAM first with your current compatible M12-era MCU. Preserve the known-good flash. Select the Enhanced board and the usual JTAG SRAM operation. The .binx is the matching FPGA updater image. The raw FPGA .bin is supplied for comparison. Never select either FPGA file in the MCU updater.
3. Cold boot with the native IIgs display. Check white text on medium blue, 80 columns, mouse, SHR, 3200 colors, FTA Split, Cyclo side borders and the lower scroller. The automatic R9B6 diagnostic marker should change from magenta to green on recognized Cyclo frames. Power cycling restores the previously flashed FPGA after an SRAM test.
4. For the GS1 MCU, put **A2XBUS.TXT** at the root of the first FAT volume mounted by the board, SD or USB according to boot settings. Write one private, dotted-decimal IPv4 address for your trusted A2XBus gateway, in ASCII, with no port or spaces. The script below prompts for the mounted FAT root and address from the unpacked GS1 directory in PowerShell 7. It refuses to overwrite an existing file unless you append -Replace.

```powershell
.\Set-Gateway.ps1 -Root (Read-Host 'Mounted FAT root, for example E:\') -Gateway (Read-Host 'A2XBus gateway IPv4')
```

5. If updating Stage2, use **mcu/GS1-bl616-stage2.bin** with the board's supported Stage2 updater and readback verification. Preserve the signed Stage1 at zero. The fused two-stage layout uses Stage2 at 0x40000. Never use the SDK's generic flash target. After any reset, verify which FPGA is running and reload the SRAM image as needed. Look for **GS1 NO VIDEX / SSC** and **GS1 A2XBUS** followed by the selected IP. If an update fails, use the known working Stage2 and follow the Enhanced board recovery instructions.
6. The gateway is read once per MCU boot. Reboot after changing the file. A missing or invalid file leaves automatic route polling and PCM publication without a destination. Local playback remains usable. The existing manual radio discovery path remains available. This build uses the same gateway for probe, radio, control and publication with ports 48721, 48722, 48723 and 48725. For separate destinations, use a fixed-address build as described below.
7. Mount **disk/M10-A2AUDIO-A7R7R2-UNIFIED-UI.po** as a spare ProDOS volume. Run A2MEDIA.SYSTEM. Keep the known working A2MEDIA DEVSEL 2 and Mockingboard DEVSEL/IOSEL 4 assignments if already configured and free of conflicts. The default mailbox may be in slot 3. Confirm native text and mouse before saving changes. The standalone copies in disk/ match the volume. If importing manually, use ProDOS SYS ($FF) for .SYSTEM and BIN ($06) for .BIN, all with auxiliary type $2000.
8. Exercise MOD, NTP, Internet radio and the live DOC and MOD publishers at 20 MHz SPI. Check PCM return, AudioFX bypass and left/right routing, then source interruption and recovery. Watch for white lines during sustained NTP playback and any increase in underruns or retries. Check storage reads before testing writes on expendable media. Repeat after a full power cycle only when the intended image is loaded.

## Resource decision

Videx and the 6551 Super Serial hardware are excluded at elaboration. The GS1 MCU omits the serial bridge task, hides unavailable slot choices and masks old assignments without rewriting flash on startup. Explicitly saving a new slot map replaces the old map. Native IIgs serial hardware remains available independently. The Apple II Plus Videx display and SSC-to-TCP bridge still require the universal build.

| Enhanced configuration | Logic | CLS | BSRAM | Logic Fmax | Setup failures |
|---|---:|---:|---:|---:|---:|
| Saved R9B6 automatic P0/R2 | 19,681 | 10,212 | 45 | 54.019 MHz | 0 |
| Fresh universal P0/R2 | 19,594 | 10,217 | 45 | 57.694 MHz | 0 |
| Videx removed P0/R2 | 19,212 | 10,110 | 42 | 54.760 MHz | 0 |
| SSC removed P0/R2 | 19,325 | 10,229 | 44 | 49.199 MHz | 408 |
| Both removed P0/R2 | 18,970 | 10,074 | 41 | 52.015 MHz | 46 |
| **Both removed P2/R2, shipped** | **18,970** | **10,055** | **41** | **57.827 MHz** | **0** |

All four P0/R2 experiments used the same sources and constraints except for the card enables. The XML files in verification/ show the synthesis hierarchy. The P2/R2 route reused the combined netlist with placement option 2 and route option 2. Placement changes CLS packing and timing. Against the saved R9B6 image, free CLS rose from 156 to 313 out of 10,368. Free BSRAM rose from one to five out of 46. GS1 remains at 97.0% CLS and 89.1% BSRAM. This leaves little margin for another video plane.

| Retained block | Synthesized BSRAM | Reason to keep it |
|---|---:|---|
| Uthernet II | 9 | W5100 registers and packet buffers are directly visible to Apple software. Remote A2XBus publishers do not replace this interface. |
| BL616 SPI connector and media mailbox | 4 + 2 | Local control, storage and Apple command/reply path |
| Stereo PCM bridge and capture | 4 + 2 | HDMI return and local stream publication |
| Native sound GLU, Mockingboard-to-DOC bridge, hybrid speech | 3 + 4 + 4 | DOC, enhanced playback and SSI-263 timing. The AY/VIA block also consumes 1,456 synthesis LUTs. M11-A2 supports host replay only. |
| Disk II and HDD | 1 + 1 | Retain existing disk images and storage services |

MOD and radio use BL616 software. NTP uses the Apple client, MCU staging and local DOC. Removing these players would cost offline capability without automatically freeing their shared FPGA hardware. Leave them available while adding host publishers. The largest remaining memory trade is a future optional profile without W5100 emulation for users who can give up Apple-side Uthernet. It would do little for the CLS limit. No new video plane, live Phasor bus bridge or network MOD/NTP server is part of GS1.

## Verification and rebuild

The shipped route meets all four reported clocks with zero setup and hold violations and zero TNS. As in M12, Gowin reports PR1014 for generic clock routing on clk_d and spi_sclk_d. Existing false paths across clock domains are unchanged. Static timing does not validate asynchronous transfers or physical picture and sound. The .fs, .binx and .bin contain the same 907,418-byte FPGA payload. The BL616 image was built with Bouffalo SDK v2.3.27 and Xuantie 2.10.2 GCC 10.4.0. The ProDOS image was rebuilt with cc65 and tested with py65. Its hash matches the M12 kit.

Run these single-line commands individually from the Git checkout. The first checks the shipped package. The other commands rebuild without programming. Use Gowin Education 1.9.11.03, the verified local Enhanced ROM assets and the existing SDK/toolchain layout. Build timestamps can change hashes and placement. Check every new route independently.

```powershell
python tools/verify_gs1.py
```

```powershell
.\Build-M4-FPGA.ps1 Build -PlaceOption 2 -RouteOption 2
```

```powershell
$env:A2XBUS_SERVER_IP=$null; $env:A2XBUS_RADIO_IP=$null; $env:A2XBUS_PUBLISH_IP=$null; .\M4.ps1 Build
```

For a private fixed-gateway Stage2 build use the following instead. It bypasses the FAT configuration file.

```powershell
$env:A2XBUS_SERVER_IP=Read-Host 'Probe IP'; $env:A2XBUS_RADIO_IP=Read-Host 'Radio and control IP'; $env:A2XBUS_PUBLISH_IP=Read-Host 'Publisher gateway IP'; .\M4.ps1 Build
```

For the portable Linux Stage2 build use a clean firmware_host build directory with BL_SDK_BASE and the Xuantie compiler on PATH and the A2XBUS IP variables unset. Run `A2FPGA_GS_PROFILE=1 make -j4 CHIP=bl616 BOARD=bl616dk`. Leave A2FPGA_GS_PROFILE unset for the universal firmware. The universal FPGA project remains a2n20v2_enhanced_fb.gprj. The new project is a2n20v2_enhanced_gs_fb.gprj.
