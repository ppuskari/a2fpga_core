# M13 integrated R70B: build, install and recover

Read [the release record](../../deployment/M13-R70B/README.md) before programming; read [the operating guide](M13-R70B-USER.md) for applications, menus and routing. This is for the **a2n20v2-Enhanced** Tang Nano 20K with BL616 host firmware, not a universal bitstream for all original A2FPGA cards.

## 1. Source and prerequisites

Frozen FPGA source: `b07d62ededeef5625ab70b6a1cdadaaf855f4363` (R70B). Integrated branch: `petar/m13-integrated-r70b`. The release changes guides, packaging and approved build branches, not FPGA RTL or MCU application C. For exact identity use the published release commit, not the moving branch after future work. Do not use tracked historical FPGA/MCU output files.

* Windows: PowerShell 7, Git, Python 3, Gowin 1.9.11.03 Education x64, XuanTie RISC-V v2.10.2, Bouffalo SDK v2.3.27 (`f63a66573fecd4ecbb53f68097b63e50c4631c82`), make/CMake and the board programmer dependency `py -3 -m pip install bflb-iot-tool pyserial`. Use the correct Gowin device/project, GW2AR-LV18QN88C8/I7, `a2n20v2_enhanced_fb.gprj`.
* Linux gateway: Python 3.10+, FFmpeg, GCC, make; no ALSA required for network-only operation. Windows desktop: Python, sounddevice, numpy, soxr and optional pyaudiowpatch. Native rack: VS 2022 Desktop development with C++, CMake, JUCE 8.0.6 (fetched by CMake), licensed VST3s. See the operating guide.
* FPGA asset preparation requires a locally supplied verified SynthLAB piano ROM; do not substitute an empty/modified ROM. Use `Build-M4-FPGA.ps1 Prepare -Offline -SynthLABDisk <path>` to extract from your own authorized disk, or copy your previously verified `piano_multisustain.mem` into the board's HDL directory. The generated SSI263 tables are validated automatically. The default character ROM is verified; do not substitute Mega II unless deliberately testing a different locally supplied ROM. No private game/demo disks or Apple ROM images are included in the release kit.

Run each PowerShell 7 example as a **single line**. Fresh clone to a new directory:

~~~powershell
Set-Location C:\AppleIIgsDev_02 && git clone --single-branch --branch petar/m13-integrated-r70b https://github.com/ppuskari/a2fpga_core.git a2fpga-m13-integrated-r70b && Set-Location .\a2fpga-m13-integrated-r70b
~~~

For the frozen release, build from the release commit and a clean approved branch. If a later commit has been made, create the approved branch at the release commit in a separate clone rather than building detached HEAD.

## 2. FPGA: recommended P1R2

The report from the user's local build accepted P1R2, Standard: GS_VIEW=0, GS_LEFT_DELAY=0; default character ROM; build stamp 20261228160000. In your existing release checkout, point at verified piano data if it is not already in the expected HDL path. The script clones source into the matrix output directory, removes stale synthesis/routing outputs, checks ROMs, runs the official piped Gowin Tcl flow, checks every reported clock, zero TNS and setup/hold violations, and copies only a passing image.

~~~powershell
pwsh -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\Build-FPGA-Matrix-R70B.ps1 -Profile Standard -Variant P1R2 -Parallel 1
~~~

Full six-route experiment, not a requirement for an already validated image:

~~~powershell
pwsh -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\Build-FPGA-Matrix-R70B.ps1 -Profile Standard -Parallel 6
~~~

Optional flags: `-PianoRom 'D:\Piano\piano_multisustain.mem'`, `-GowinCli 'C:\Gowin\Gowin_V1.9.11.03_Education_x64\IDE\bin\gw_sh.exe'`, `-OutputRoot 'C:\AppleIIgsDev_02\BuildMatrices'`. Do not change timing constraints or route options to call another build P1R2. Record the directory, manifest.json, summary.csv, SHA256 of .fs, timing HTML and Gowin log. A timing-clean recompilation is a **candidate**, not hardware acceptance or proof of byte identity with the accepted image. Use the exact previously accepted .fs where available. A failed report must not be programmed or included as a release FPGA.

The independent Linux build uses the same fixed stamp, Standard parameters and P1R2; the official project is converted to Tcl by Build-M4-FPGA.ps1 Script. Use the Gowin pipe technique in [setup-gowin-cli](../setup-gowin-cli.md). Do not modify SDRAM RTL.

## 3. Stage2: choose an endpoint before building

Stage2 is a different processor and firmware, **not** the FPGA bitstream. The gateway IPs are compiled into this version. The bundled Stage2 is the laboratory profile for gateway 192.168.7.74, echo 48721, radio 48722, publish 48725 and remote routing enabled. Rebuild for a different gateway; do not attempt to substitute a DNS name for the IPv4. A local-only configuration can set all three addresses to 0.0.0.0 with A2XBUS_REMOTE_ROUTE=0. Keep the installed, working MCU if its sources and settings already match; do not reflash unnecessarily.

~~~powershell
.\M4.ps1 Detect
~~~
~~~powershell
$env:A2XBUS_SERVER_IP=Read-Host 'Gateway IPv4'; $env:A2XBUS_RADIO_IP=$env:A2XBUS_SERVER_IP; $env:A2XBUS_PUBLISH_IP=$env:A2XBUS_SERVER_IP; $env:A2XBUS_REMOTE_ROUTE='1'; .\M4.ps1 Build
~~~

If the automatic layout cannot find your SDK/tools, specify absolute paths using `-SdkRoot` and `-ToolchainBin` (see `M4.ps1 Help`). Fresh output is `boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/build/build_out/a2n20_bl616_host_bl616.bin`; preserve `m4-stage2-build.json`. With Linux, set BL_SDK_BASE, add XuanTie and CMake to PATH, set the same endpoint variables, archive the old firmware_host/build directory, then from firmware_host `make -j4 CHIP=bl616 BOARD=bl616dk`. The SDK flash target is explicitly disabled.

## 4. Prepare the support disk and host

The known 8 MiB support volume is `M10-A2AUDIO-A7R7R2-UNIFIED-UI.po` (16,384 blocks, SHA256 listed in release manifest). Mount a **copy** with a compatible block controller/emulator. Do not write it over the FAT32 card. Boot ProDOS or launch A2MEDIA.SYSTEM from a compatible program launcher. For a non-boot use only copy the individual programs to an existing ProDOS volume and keep overlays beside A2MEDIA.SYSTEM; copy with a ProDOS-aware tool so file types and auxiliary addresses are preserved. The release volume is the prior recovered disk, not a newly assembled replacement: the original launcher/MOD/radio recovery tooling and the NTP source reconstruction are in clients/. See [player recovery](../../clients/player-recovery/README.md). A byte-identical full-disk rebuild requires the original pinned A7R6 input; it is not claimed from the current tree alone. The package script verifies the disk and app catalog independently.

Set the gateway JSON endpoints first, start both services, then the card. Follow the [user guide](M13-R70B-USER.md) to start the Windows receiver or rack. No VST plugins or proprietary SDK archives are bundled. Use your existing installed rack executable if it matches R6-R1, otherwise build on Windows as documented.

## 5. Safe upgrade / rollback

1. Identify Enhanced wiring, BL616 signed Sipeed Stage1 and current firmware. Back up FPGA .fs, MCU Stage2, settings and media; retain original recovery images. A generic legacy board lacking hardware cannot be converted into Enhanced by software. Power off before card handling. Avoid two power sources.
2. First test the known accepted P1R2 FPGA in **volatile SRAM** via Gowin Programmer. Do not erase/program external flash. Verify the machine's cold/reset screens, text (40/80), SHR, video snow, LowerPlanes, Stripes (multiple complete traversals), FTA X-MAS, Colors by Deluxe, Synchro Cyclo and DOC/Mockingboard. Compare with RGB. Confirm control-panel volume, off and independent modes. Roll back with power cycle or reload saved .fs.
3. If Stage2 really requires update, use the verified Stage2-only tool and the matching variant. Signed Stage1 must remain at zero, Stage2 starts **0x40000**. Never use whole flash, auto mode, SDK flash or Stage1 options. For a locally built image and known board, the explicitly reviewed operation is (first enter BootROM per board guide; verify target and address):
~~~powershell
$b='.\boards\a2n20v2-Enhanced\src\a2n20_bl616'; py -3 "$b\tools\a2n20-mcu-program" --stage2 "$b\firmware_host\build\build_out\a2n20_bl616_host_bl616.bin" --verify-flash
~~~
4. Keep logs; `M4.ps1 VerifyReadback` uses the local build manifest and BootROM. Reboot normally and `M4.ps1 CheckRuntime`; check actual menu and SPI link, not merely USB enumeration. A failed readback is not acceptance. Run A2MEDIA storage, MOD jukebox, network echo, radio, v/w/V publications and rack signal path.
5. Only after the matching pair passes SRAM and MCU runtime tests, consider persistent FPGA external-flash update using the correct board-specific verified method. Existing working Stage2 also supports Firmware Update → FPGA Update / MCU Update from trusted media. Do not interrupt writes. Preserve the previous firmware pair for rollback; power cycling undoes SRAM but not a persistent write.

## 6. Verification checklist

* Hashes match release manifest; Stage2 endpoint and firmware target match deployment.
* FPGA report from the same .fs build: zero setup/hold, TNS zero, no unrouted nets, all clocks met. Do not use an image from a different P/R just because it has a timing PASS.
* ROM 01 stock Fast 2.8 MHz is the tested hardware reference. Other ROMs, accelerators, Apple IIe/II Plus, network adapters and distinct boards need their own acceptance.
* Run `bash tests/run_native_doc_master_gain_test.sh` (Icarus), `python3 -m unittest discover -s tools/a2xbus -p 'test*.py'`, `python3 -m unittest discover -s tools/a2xbus/audiofx_native -p 'test*.py'`, `make -C tools/a2xbus/audio test demo`, and `(cd tools/a2xbus && python3 check_m11_loopback.py)`. No physical hardware or remote station playback is implied by these tests.
* Verify monitor gain, rack input/output peaks, clean bypass, plugin preset reload, channel routing, source interruption/reconnect, and absence of duplicate monitoring. Run radio/MOD/DOC separately before concurrent workflows.

See [release record](../../deployment/M13-R70B/README.md) for actual test outcomes and limitations.

## Integrated R1 output paths

The exact approved FPGA is tracked at `boards/a2n20v2-Enhanced/impl/pnr/a2n20v2_enhanced_fb.{bin,binx,fs}`. The compile-verified Stage2 (example gateway 192.168.7.74) is at `boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/build/build_out/a2n20_bl616_host_bl616.bin`. The exact support volume and deployment ZIP are under `deployment/M13-R70B`. Verify the root-relative entries in `release-files.sha256` before using them. Do not flash the example Stage2 over a working local profile merely to align filenames. See [branch accounting](audit/README.md).
