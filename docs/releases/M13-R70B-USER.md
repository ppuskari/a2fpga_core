# M13 integrated R70B | User and operating guide

**Tang Nano 20K a2n20v2-Enhanced.** The selected FPGA is R70B Standard P1R2, with R69 video and filtered native DOC master volume. Keep a known-good FPGA and BL616 installed until the replacement pair has been tested. See [build and installation guide](M13-R70B-BUILD.md) and [release status](../../deployment/M13-R70B/README.md).

## Start here: which application should I use?

| Application | Runs on | Purpose |
|---|---|---|
| MCU menu (TAB), Telnet console (m/c) | Card BL616 | Configure video/audio, slots, disks, SD/USB, MOD jukebox, networking, maintenance and update |
| A2MEDIA.SYSTEM | Apple II / IIgs ProDOS 8 | Unified launch menu for board MOD, NTP and Internet radio; set the actual media/DOC slots |
| A2MOD.BIN / A2MOD.SYSTEM | Apple II / IIgs | Integrated overlay / standalone MCU MOD playlist frontend; SD/USB is on the card; no Windows required |
| A2NTP.BIN / NTPDIAG.SYSTEM | Apple II / IIgs | Unified player / standalone NTP diagnostic. Streaming, Native DOC/Shared and mailbox configuration must match. NTPR5.SYSTEM is the previous fallback, not the preferred player. |
| A2RADIO.BIN / A2RADIO.SYSTEM | Apple II / IIgs | Integrated radio selector / standalone client. Requires gateway, route and decoder. |
| a2xbus_host_console.py | Debian/Raspberry Pi Linux | Control center to start/manage radio gateway and audio publication services |
| a2xbus_radio_gateway.py / a2xbus_publish.py | Linux service host | Radio decode and route; per-IP audio stream publication/subscription |
| a2radio_desktop.py | Windows (Python) | Radio catalog/route control, network receiver, capture/monitoring and M11 listening |
| a2xbus_receiver.py / a2xbus_capture.py | Host command line | Troubleshoot/record a network audio stream; inspect --help for arguments |
| a2xbus_audiofx.py / a2xbus_audiofx_control.py | Host | Earlier Python/control tools; native R6-R1 rack is preferred for interactive VST3 |
| audiofx_native/relay.py and audiofx_rack.exe | Windows | Route incoming PCM through the native VST3 rack and republish processed PCM |
| a2xbus_audio_replay.py and audio/engine | Linux/Pi; optional Windows engine | M11-A2 register-event replay (2 AY chips = 6 voices, 4 = 12); stream rendered PCM to desktop or rack |
| import_internet_radio.py / import_radio_browser.py | Gateway | Build an optional station catalog from user-selected public streams; never turn a station URL into unrestricted internal-network access |

For local games, no network service or rack is necessary. Native IIgs DOC audio follows the system master-volume nibble in R70B, including exact mute at stable level 0. A short-pulse filter reduces choppy gating in demos; remember that an application can change the control-panel level, and that this is one master control, not independent music/FX controls. Original AY/SSI paths and MCU MOD/other non-native audio are not attenuated by the native DOC master-level filter. The HDMI signal remains the local source. The rack is a separate processed publication; this release does not return processed PCM into the HDMI encoder.

## Follow the signal

The Apple bus reaches the FPGA first. The FPGA handles the time-sensitive slot accesses, video capture and HDMI, Mockingboard and DOC. The BL616 runs the menu, storage and network services and talks to the FPGA over SPI. A2MEDIA.SYSTEM on the Apple requests work via the mailbox. It can browse files on the board even when the Apple boot volume is on another controller.

| Goal | Source and path | What to listen to |
|---|---|---|
| Local game or demo | Apple → FPGA sound → HDMI | Monitor or HDMI recorder |
| Process a DOC or NTP performance | Core tap (v) → gateway → Windows rack → gateway | Windows publication in Receivers |
| Process a MOD | BL616 MOD player (w) → gateway → same rack | Windows publication |
| Internet radio | Desktop or Apple selects station → gateway decodes → card receives PCM | Local output. Received network PCM is excluded from the card publisher |
| Replay registers | MBT2 or text on Linux → M11 renderer → Windows relay → gateway | Windows publication, or listen directly via M11 Audio |

The Windows rack publishes another stream. It does not replace the FPGA HDMI samples. For a processed recording capture the receiver's audio separately, align with a visible cue, and mute duplicate monitoring. Keep a clean HDMI take.

## Recording and rollback

1. Retain the known working R70B P1R2 .fs and dated settings. Match the board and inspect the build report. Use Gowin Programmer's SRAM download operation only. Do not use external flash or the MCU updater for this test. Power cycling restores the previously flashed core. Reload the known-good R70B P1R2 into SRAM if that was also a volatile test.
2. Use the ROM 01 IIgs at normal Fast (2.8 MHz), accelerator bypassed. Record board model, speed, bitstream hash, demo and capture settings. The earlier 14.75 MHz run lost effects on composite too.
3. Check white-on-blue text, 40/80 columns, SHR and return to text. Run FTA Split, Colors by Deluxe and Synchro Cyclo through a complete loop. Watch each side, both staircases and bottom scroller. Look for an intermittent colored rectangle, snow, torn rows or a shift after transitions. Compare Apple RGB and HDMI simultaneously on stock ROM 01 with 4 MiB. A matching artifact is source behavior. Log HDMI-only half-frame drops separately.
4. Repeat after reset. Listen for dropouts during DOC, then MOD. If an effect fails on both outputs, check accelerator and source first. For HDMI-only errors save a timecode and the matching known-good R70B run. A passing timing report alone does not validate the clock crossings.

## Moving from the FPGA-only design

**First identify the hardware.** The legacy soft CPU is inside the FPGA. This conversion requires the Enhanced board wiring, the Tang Nano 20K BL616, working Debug USB and a compatible signed Sipeed Stage1 that chains to Stage2 at 0x40000. A generic non-MCU board cannot gain missing wiring from an image. Stop if the bootloader history is unknown, Debug USB is missing, or the board is a different variant. Obtain a verified board-specific recovery image and instructions before writing.

1. Back up storage, slot assignments, the original core and the matching factory MCU recovery files. Keep an independent USB recovery path. Power down before moving the card. Use a data cable, stable power and the board's supported programming configuration. Avoid supplying the board from two sources.
2. Prepare a spare FAT32 card. Copy media in short folders and keep free space for uploads. Keep the ProDOS image intact. Mount a copy as a block device on your existing Apple storage controller for the first test. Never write the .po over the FAT volume.
3. Work from the integrated Git checkout. Install Python 3, the BL616 tools and SDK, XuanTie compiler, make, CMake and Gowin 1.9.11.03 Education x64. Use a verified SynthLAB disk or cached instrument. If the prior FPGA/Stage2 pair already works, do not reflash Stage2 merely because of this release. The supplied Stage2 profile is configured for example gateway 192.168.7.74; build for your own endpoint if different. Run the following lines separately from the repository root in PowerShell 7. Substitute your gateway when prompted. Keep the build manifest with its .bin. The R1 selected framebuffer and Stage2 outputs are now tracked and hash-pinned; do not use other historical outputs.

~~~powershell
py -3 -m pip install bflb-iot-tool pyserial
.\M4.ps1 Detect
$env:A2XBUS_SERVER_IP=Read-Host 'Gateway IPv4'; $env:A2XBUS_RADIO_IP=$env:A2XBUS_SERVER_IP; $env:A2XBUS_PUBLISH_IP=$env:A2XBUS_SERVER_IP; $env:A2XBUS_REMOTE_ROUTE='1'; .\M4.ps1 Build
$GowinCli='C:\Gowin\Gowin_V1.9.11.03_Education_x64\IDE\bin\gw_sh.exe'; .\Build-FPGA-Matrix-R70B.ps1 -Profile Standard -Variant P1R2 -Parallel 1 -GowinCli $GowinCli
~~~

4. Check the BL616 manifest, target and gateway. Require fresh FPGA reports with all clocks met, no unrouted nets, zero setup/hold violations and zero TNS. Treat every rebuild as a new candidate. The accepted hardware variant is P1R2; a repeat compile is not automatically the same bitstream. Discard any build that fails timing. The M4 Flash and BuildFlash actions are disabled. For a **reviewed release pair only**, the board programmer's explicit Stage2 operation is shown below. Never use auto mode, Stage1, address zero or full erase for this procedure. With the board disconnected and unpowered, hold UPDATE, connect Debug USB-C and release UPDATE. Verify the BootROM port belongs to this board. Cancel on a target or address mismatch.

~~~powershell
$b='.\boards\a2n20v2-Enhanced\src\a2n20_bl616'; py -3 "$b\tools\a2n20-mcu-program" --stage2 "$b\firmware_host\build\build_out\a2n20_bl616_host_bl616.bin" --verify-flash
~~~

5. Retain the programmer log. A partial USB enumeration is inconclusive. If verification fails stop and resolve it before proceeding. Use .\M4.ps1 VerifyReadback in BootROM mode with the original manifest. Reconnect normally without UPDATE. Run .\M4.ps1 CheckRuntime. Confirm the actual Stage2 menu and SPI response with the matching FPGA in SRAM. USB identification by itself is insufficient.
6. After SRAM acceptance and only with release approval, use the board-specific external flash operation with verify. Cold boot without the programmer and repeat the slot, storage, video and audio checks. On failure revert to the saved compatible pair. A power cycle only undoes SRAM programming. For later updates the running MCU offers Firmware Update → MCU Update (BL616 Stage2) or FPGA Update (Gowin Core). Check file and target before Install. Never interrupt a write. The menu cannot bootstrap a board that lacks working Stage2.

## Configure the board

Open the MCU overlay with Tab on the attached keyboard. Over Telnet use m. Move with arrows, Enter/Right to open, Left/Esc to back out. In menu mode use y to view, s to select and brackets to jump 16. Press c for the console.

| Screen | Setup and checks |
|---|---|
| Slot Assignments | DEVSEL covers the 16-byte peripheral window. IOSEL covers the slot page. Assign separately. A working starting map is A2MEDIA DEVSEL 2 and Mockingboard DEVSEL + IOSEL 4 if free. Match IIgs slot control to the external card where required. Avoid a second responder. Leave Videx off slot 3 on an IIe with native 80 columns. Use Videx only with the matching II Plus setup. |
| Disk Images and Storage | Choose SD or attached USB storage, then select images for the configured controller. Disk II handles floppy images. Use a block controller for the 8 MiB volume. Eject before changing a mounted file. Keep serial, Uthernet, Videx, disk and HDD assignments clear of physical devices. |
| Audio Config | Original selects AY and SSI-263. Enhanced uses the DOC instrument path. Native DOC and Shared are for DOC-aware programs. Use Shared with the slot bridge for NTP. Save + Apply Audio. Select an .A2I bank or restore the built-in piano. If a DOC mirror is missing, recheck IOSEL and mode before changing the disk. |
| Network and USB Devices | Apply the address settings and check the active card IP, gateway and device list. Refresh after hotplug. Keep fixed endpoints or DHCP reservations. FTP on TCP 21 accepts USER/PASS without authentication. Telnet on TCP 23 gives control. Isolate both on a trusted LAN. Never expose them to the Internet. |
| Diagnostics | Memory and network snapshots help isolate heap exhaustion and disconnections. Use retrigger counters or arm, freeze and save an AY trace before replay. Restart MCU disrupts active streams. Record settings before resetting defaults. |

## Apple volume and jukebox

The inspected file layout is an 8,388,608-byte image with 16,384 ProDOS blocks. Start A2MEDIA.SYSTEM and keep A2MOD.BIN, A2NTP.BIN and A2RADIO.BIN alongside it. Use NTPDIAG.SYSTEM for standalone diagnosis and NTPR5.SYSTEM for comparison. A2MOD.SYSTEM and A2RADIO.SYSTEM provide separate entry points.

Choose a folder, move the highlight and follow the displayed key legend. In the MOD picker F pages back, G forward and J starts at the selection. Keep directories under the 512-entry catalog limit, counting subdirectories. The MCU offers single play, start at a selected MOD, resume, last folder or recursive tree. Check Now Playing for title and channel count. Start with a four-channel MOD, then try eight. An unsupported module or instrument can still fail. For NTP, wait for staging to finish before FTP transfers. A stopped MOD playlist may be reclaimed for the NTP browser. Reselect the MOD folder to rebuild it.

## Telnet console • TCP 23

Commands are case sensitive and act immediately in console mode. Use c to leave the menu first. A request message confirms queuing. Check the host and counters for actual delivery.

| Keys | Action |
|---|---|
| v / w / V | Publish core including DOC / publish MCU MOD / stop publication. Stop with V before changing sources. V leaves local playback alone. |
| j / J | Last MOD folder / folder plus subdirectories |
| n / N • 1 / 0 • k | Next / previous • single once / repeat • stop MOD |
| r / R | Start / stop radio. Stop MOD first. |
| Z / z • u / U | Enable / disable remote polling • UDP / TCP route control. PCM transport stays unchanged. |
| x / X | 4 / 1,000 echo probes. Stop radio before testing. |
| 9 / 8 • p / P | Request 20 / 10 MHz SPI • media probe / FIFO self-test. Check the reported result. |
| g / G • b | Snapshot / clear video counters • boot timeline |
| d / D • s • t • o | Bus snapshot / full dump • scope • cycle trigger • one-shot or rolling. A dump consumes captured data. |
| m / c / q | Menu / console / disconnect |

Leave SDRAM lab flags alone during playback. For an unavailable publisher, stop the recursive jukebox, free memory, start publication first and retry a smaller catalog. Check SD free space before diagnosing FTP disconnects.

## Debian or Raspberry Pi gateway

Use Python 3.10+, FFmpeg, make and GCC. The gateway, publisher and replay server may share one machine. No ALSA device is needed. Start from the kit or checkout root. Copy tools/a2xbus/rack-example.json to a working file host.json inside tools/a2xbus. Replace every example IP before starting. The example assigns .74 to Debian, .72 to the card and .61 to Windows on 192.168.7.0/24. Use the Windows interface that actually reaches the host.

| Setting | Meaning |
|---|---|
| bind and allow | Specific local server address and permitted peers |
| route | Controller IP followed by sink IP, separated by a colon |
| publish | Both card and rack machine may publish. One stream per IP |
| subscribe | Listener IP followed by source IP. Windows needs Windows:card for dry audio and Windows:Windows for processed monitoring |

~~~bash
sudo apt install python3 ffmpeg build-essential
cd tools/a2xbus && python3 -u a2xbus_host_console.py --config host.json --show-commands
python3 -u a2xbus_host_console.py --config host.json --start
~~~

Stop old gateway and publish processes first. Confirm both listeners. Tab selects a service, Enter toggles it, A starts both, X stops both, E edits, S saves and Q exits. B browses stations, R queues a station ID for a sink (0 stops), I requests status. Keep live directories off unless decoder network isolation has been configured. For a simple radio test stop MOD, enable polling with Z, select a catalog station and confirm the sink actually plays it.

| Port | Role |
|---|---|
| 48721 | Optional echo probe service for x/X |
| 48722 | Radio PCM |
| 48723 | TCP/UDP control and discovery |
| 48724 | Capture |
| 48725 | Publication and subscriptions |
| 48726 | AudioFX control when separately enabled |
| 48727 TCP | M11 replay. The relay and desktop default to this port. Leave 48724 to capture |

## Windows listening and rack

Run these PowerShell 7 lines individually from the root. The native build needs VS 2022 C++ tools, Git and CMake. Configuration downloads JUCE. Use installed, licensed VST3 plug-ins. Legacy VST2 is optional and requires a compatible licensed SDK supplied to CMake via VST2_SDK. Start at low monitor volume.

~~~powershell
py -3 -m pip install sounddevice numpy soxr pyaudiowpatch
py -3 tools/a2xbus/a2radio_desktop.py --host 192.168.7.74
~~~

First press v on the card while playing DOC or w while playing MOD. In Receivers select the card IP and a stereo device. Confirm advancing block counters. Stop dry monitoring. In another shell build or reuse the R6-R1 rack.

~~~powershell
cmake -S tools/a2xbus/audiofx_native -B build/m13-rack -G "Visual Studio 17 2022" -A x64 && cmake --build build/m13-rack --config Release
py -3 tools/a2xbus/audiofx_native/relay.py --host 192.168.7.74 --source 192.168.7.72 --engine .\build\m13-rack\audiofx_rack_artefacts\Release\audiofx_rack.exe --skip-midi-mapping
~~~

In Receivers switch to the Windows IP. Never point the relay back to its own publication. Stop desktop capture before using the same IP to publish rack output. The optional MIDI workaround applies to all slots. Scan VST3s, load a known stereo preset and compare master bypass at matched levels. Add one effect at a time. Watch input and output peaks, enable each slot and save a copy of the preset.

Auto passes stereo to stereo, averages L/R for a mono input and duplicates a mono output. A mono-to-stereo effect retains its stereo output. Left or Right processes only that channel and preserves the opposite side at that slot. Older presets default to Auto. Try a mono bass effect, then an exciter, then a stereo limiter. Compare bypass before raising output. Skip any older WaveShell that hangs during initialization. If the source drops, allow reconnection before rebuilding the chain. Close the relay before switching sources.

## M11-A2 host synthesizer

This port of a2picoMb runs on Debian or Pi Linux. Two AY chips give six voices, four give twelve. The FPGA SSI-263 remains available independently. The host speech demo is optional. No physical Pico firmware, live Apple register bridge or live four-chip Phasor decoding is included. A stopped MBT2 capture supplies two chips. Four chips require timestamped text.

From the root in a second Debian shell run the following. The demo target regenerates its example files. Keep personal captures under other names.

~~~bash
cd tools/a2xbus && make -C audio test demo && python3 a2xbus_audio_replay.py audio/phasor.txt --chips 4 --bind 192.168.7.74 --allow 192.168.7.61 --port 48727
~~~

Try audio/mockingboard.txt or audio/phonemes.txt with --chips 2. For MBT2, freeze and export the raw AY trace on the card, copy the file to the host and supply its filename instead of the example. Wait for rendering to finish. One client can listen at a time. Test M11 Audio directly in the desktop, disconnect it, then run this alternate relay and monitor the Windows publication.

~~~powershell
py -3 tools/a2xbus/audiofx_native/relay.py --host 192.168.7.74 --m11-host 192.168.7.74 --m11-port 48727 --engine .\build\m13-rack\audiofx_rack_artefacts\Release\audiofx_rack.exe --skip-midi-mapping
~~~

The replay stream is 44.1 kHz stereo signed 16-bit little-endian in 256-frame blocks. If it stalls, check the allowed Windows address, other connected clients and the 48727 listener before touching the card. For other faults, check the dry publication, rack input, rack output and receiver counters in that order. A silent Windows publication with a working dry source often means the Windows publisher permission or self-subscription is missing.

## Version record

Branch **petar/m13-integrated-r70b** is based on R70B commit `b07d62ededeef5625ab70b6a1cdadaaf855f4363` and retains AudioFX R6-R1, M11-A2 and A7R7R2. The host console reserves the default echo, AudioFX and replay ports. Check existing host.json overrides before starting. Petar validated the P1R2 FPGA on ROM 01 stock 2.8 MHz; other boards and a freshly built Stage2/FPGA pair need their own acceptance. No new video RTL or sound datapath changes were made in the release integration.

### Local replay self-test

With FFmpeg on PATH and no other replay server on 48727, run the following from tools/a2xbus after make -C audio test. It checks the format, sequence, CRC and presence of signal for 16 packets on loopback. It does not check LAN access.

~~~bash
python3 check_m11_loopback.py
~~~

On Windows, use an x64 Visual Studio developer shell. From tools/a2xbus/audio build the renderer and run the tests. The forced header maps the vendor's 32-bit GCC atomic operations to Windows interlocked operations. It does not change the Linux build.

~~~powershell
cl /nologo /O2 /std:c11 /D_USE_MATH_DEFINES /I. /FImsvc_atomic.h /Ivendor engine.c vendor/ayumi.c vendor/ssi263.c vendor/ssi263_synth.c /Fe:engine.exe && py -3 test.py && py -3 ../check_m11_loopback.py
~~~
