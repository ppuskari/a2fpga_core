# Instrument Sustain A1 (experimental)

Baseline: Native Gain A1 f633adcb8be4fbf53730f53b6b4e0ecbd054e562.
Original MCS disk and note-aware disk remain unchanged. FPGA and MCU must be updated together.

## Gain
Built-in fixed-volume tonal playback uses its own +9 dB curve at AY levels 8..10, capped at DOC volume 208. External one-shot and half-loop samples use the Native Gain A1 curve. Explicit note tokens, hardware envelope mode and A2I1 banks retain their original conversion. Enhanced hybrid AY FX scaling shifts by 2 rather than 1 (-6.02 dB). Original/Shared/native DOC, speech and MOD mixer paths unchanged. Listen to the intro as well as music: louder built-in tonal voices may contribute to its mix.

## A2I2 extension
Same header, 128-byte metadata, CRC, inactive-bank verify and max 65536 waveform bytes. INS1 capability byte is now 3; new MCU accepts capability 2 and 3. Descriptor byte 7: 0 full-table loop, 1 one-shot, 2 attack then second-half loop (capability 3 only). Legacy descriptor RTS reserved bits remain zero. Old MCU rejects capability 3; use matching Stage2. New MCU will reject flag 2 on capability 2 FPGA. No changes to physical SDRAM map.

Bridge translates flag 2 to private RTS bit 7. DOC core honors it only when enabled, Enhanced owns DOC, an external bank is selected, oscillator index <6 and mode is FREE. At accumulator overflow, preserve fractional overshoot and OR the half-table bit; the attack plays from zero on HALT-to-RUN and never repeats during a held note. Native DOC and other modes preserve original wrap/zero-byte semantics. No extra oscillator count or sample frame-rate change.

The packer --sustain preset derives contiguous attack and sustain from the same original recordings, adjusts nominal sample rate for integer root cycles per half, crossfades the end into the waveform preceding the midpoint and normalizes once per table. This is a first audible experiment, not a perfect multi-partial piano loop. Original one-shot file stays loadable. Half-loop instruments use four times as many scans per software decay step and slower true note-off ramp (2 vs 12 DOC volume units/scan); reattack retains fast declick. Durations vary with pitch and scan cadence. No overlapping release-tail oscillators yet.

## Hardware test
1. Cold boot with both new images. Check built-in piano on original MCS and title/FX, same capture gain.
2. Load existing Salamander-Grand-A2.a2i and compare baseline peak and native repeated notes.
3. Run packer --self-test and create a separately named Salamander-Grand-Sustain-A1.a2i with --salamander <source directory> --sustain. Copy to SD Instruments.
4. Play Sugar Plum, Minute Waltz, long single notes, repeated identical notes and FX. Listen for loop beating, discontinuity or unexpected reattacks; check HDMI clip status.
5. Verify load during Disk II activity, original AY, A2I1, native DOC/GS and MOD. Roll back to Native Gain A1 FPGA plus Native A2 MCU if necessary.

Reference math: 880 accumulator boundary cases (8 resolutions), 4094 AY periods across 12 new zones; max nominal FC error 8.192 cents across full 2..4095 range. Actual samples, synthesis, timing and hardware not validated in this commit. 128 KiB banks and polyphonic release tails deferred until loop behavior and resources are established.
