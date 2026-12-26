# M12 integration candidate for a2n20v2-Enhanced

This branch combines three Git histories. Keep the original checkouts as rollback points.

| Component | Revision | Behavior |
| --- | --- | --- |
| R9B6 automatic | `82c85ddd1cfc19fc6962b8221bb120b64c848666` | Enhanced framebuffer with CYCLO_SIDES=1 and the small diagnostic marker |
| AudioFX R6-R1 | `29301f317791cdba60021b700c273f055d2197f8` | Persistent rack, Waves handling, Auto, Left and Right per slot, mono adaptation, preset recall |
| M11-A2 | `fc407a8c9285b0e4c5cf4ceadb960ddf14317f22` | a2picoMb-derived renderer, two AY chips or four-chip Phasor, optional SSI-263, register replay and A7R7R2 clients |

The FPGA sound implementation and native rack C++ are unchanged. M11 runs on a host such as a Debian PC or Raspberry Pi. It reads a stopped two-chip MBT2 capture or timestamped text events. Four-chip replay needs text events. Live IIe/IIgs register forwarding, physical Phasor address decoding and a Pico firmware image are outside M11-A2. The FPGA's existing SSI-263 remains available.

## Start with the current card

Test the desktop path independently before updating board firmware. Keep the existing A2XBus gateway running. Allow the Windows machine to publish and allow the receiver to subscribe to the Windows publisher. Only one publisher can use that IP. Keep these services on the trusted LAN.

From the repository root, or from the extracted M12 kit root, build the native rack in PowerShell 7 with Visual Studio 2022 C++ tools, CMake and Git. Configuration fetches JUCE 8.0.6. Installed plug-ins and presets stay on your machine. VST3 is enabled by default. You can also point the relay at your accepted R6-R1 rack executable.

```powershell
cmake -S tools/a2xbus/audiofx_native -B build/m12-rack -G "Visual Studio 17 2022" -A x64 && cmake --build build/m12-rack --config Release && Push-Location tools/a2xbus/audiofx_native && python -m unittest discover -v && Pop-Location
```

On Debian or a Pi with Python 3.10+, GCC, make and FFmpeg, start in the same package layout. Substitute the actual server and Windows IPv4 addresses. The demo target writes files in the audio directory.

```bash
cd tools/a2xbus && make -C audio test demo && python3 a2xbus_audio_replay.py audio/phasor.txt --chips 4 --bind DEBIAN_IP --allow WINDOWS_IP
```

For Mockingboard substitute `audio/mockingboard.txt --chips 2` or a local MBT2 capture. For the separate voice demonstration use `audio/phonemes.txt --chips 2`. Allow time for the server to render and resample before it starts listening. No ALSA device is required.

Choose one of the following single-line PowerShell 7 commands from the same root. For M11, the relay reads from the replay host and publishes to the existing gateway. The two hosts may share an address.

```powershell
python tools/a2xbus/audiofx_native/relay.py --host GATEWAY_IP --m11-host DEBIAN_IP --engine .\build\m12-rack\audiofx_rack_artefacts\Release\audiofx_rack.exe --skip-midi-mapping
```

For the usual live DOC or MOD source, use the card's publisher IPv4 address and the original subscription path.

```powershell
python tools/a2xbus/audiofx_native/relay.py --host GATEWAY_IP --source CARD_IP --engine .\build\m12-rack\audiofx_rack_artefacts\Release\audiofx_rack.exe --skip-midi-mapping
```

The optional MIDI mapping workaround above applies to all hosted VST3s. Omit it when testing standard mapping. Close the previous relay before starting another. Open the desktop in a second window and select the Windows publisher in **Receivers** to hear processed output. For a direct listening check, stop the relay and use **M11 Audio** with the replay host in the Gateway field. Each replay server streams to one client at a time.

```powershell
python tools/a2xbus/a2radio_desktop.py --host GATEWAY_IP
```

M12 uses TCP 48727 for M11 so capture retains 48724. Radio, control, publish and AudioFX control keep 48722, 48723, 48725 and 48726 respectively. To connect to an older M11 server on a separate endpoint use `--m11-port 48724` on the relay or desktop. The server accepts `--port`. The stream is 44.1 kHz, stereo signed 16-bit little-endian, 256 frames per block.

## Board and disk

Use the saved R9B6 automatic P0/R2 image in the companion kit for a volatile SRAM test. Its .fs SHA-256 is `ccc46c2625207a04e071285d4a2d1e987dece95e91b0769f5f783cd598b692ca`. The old tracked framebuffer .fs under impl/pnr comes from R3. The tracked Stage2 binary also predates this merge. **Do not program those historical outputs.** The kit has no Stage2 or Windows executables.

For new builds use a Git checkout on this branch. These commands only build. Run each from the checkout root. The Stage2 example assumes one gateway, prompts for its IPv4 address and retains the A7R6 build checks. Use the existing BL616 SDK and toolchain.

```powershell
.\Build-M4-FPGA.ps1 Build -PlaceOption 0 -RouteOption 2
```

```powershell
$env:A2XBUS_SERVER_IP=Read-Host 'Gateway IPv4'; $env:A2XBUS_RADIO_IP=$env:A2XBUS_SERVER_IP; $env:A2XBUS_PUBLISH_IP=$env:A2XBUS_SERVER_IP; $env:A2XBUS_REMOTE_ROUTE='1'; .\M4.ps1 Build
```

Check every fresh route separately. Require zero setup and hold violations, zero TNS and all clock targets met before use. The earlier R9B6 timing result applies only to its saved image. Mount the A7R7R2 .po on a spare volume for MOD, NTP and radio tests. The disk does not control the host synthesizer.

## Acceptance checks

1. Confirm cold-boot white on blue, FTA Split and normal SHR. The R9B6 marker should be magenta during normal fallback and green on recognized Cyclo frames. Check both edges and the lower scroller. Retain the proven flash image.
2. Load the existing stereo preset. Test mono and mono-to-stereo slots, Left, Right, bypass, save/load and closure. Restart the replay server during playback and verify the rack retains the chain.
3. Switch back to the original publisher. Check MOD, NTP, DOC and radio in turn, including the existing 20 MHz SPI configuration. Compare drop counters and listen for interruptions.
4. For software regression run `python3 -m unittest discover` separately from tools/a2xbus and tools/a2xbus/audiofx_native. Run `make test` in tools/a2xbus/audio. The R9B6 replay harness needs Icarus and both fixture commits from the full remote history.
