# M4 — Enhanced Mockingboard production audio baseline

Frozen from hardware-tested A1 commit `16b1e19eccccdc72dc90583c0744a4cd78e4ee82`. This branch freezes the audio feature set, not an assertion that every unrelated board feature has passed a new regression suite. The A2 80-column/progress changes are a separate UI candidate on `petar/m4-instrument-128k-a2-80col` (commit `b48e29d7335beedcc836bc9416ff9ead0a66a11e`); promote those after compilation and hardware verification.

## Hardware results reported December 5, 2026

- Built-in SynthLAB piano, sustain and attack behavior verified by listening.
- Full 128 KiB instrument loaded, bank 1 CRC reported D91AAA60 OK, 131072 waveform bytes and ATK+SUS+REL displayed.
- User reports all music modes sounding good, including the organ-like sustain-only interpretation of the Salamander 128 KiB bank.
- Original audio behavior remains the reference; no additional audio changes are planned for this freeze.

The observed CRC is for the tested file, not a required CRC for every instrument. A2I3's release is synthesized from the sustain waveform, not a separately recorded release sample. See [A1 format and implementation](instrument-128k-a1.md) for details, including volatile instrument selection and SDRAM safety.

## Instrument authoring tools (included in this branch)

| Script | Purpose |
|---|---|
| `tools/pack_a2i1.py` | Pack legacy seven-zone SynthLAB-compatible ROM or raw PCM |
| `tools/pack_a2i2.py` | Build A2I2 (up to 64 KiB) and A2I3 (up to 128 KiB) from WAV/FLAC or Salamander; diagnostic, self-test and audit |
| `tools/extract_synthlab_piano.py` | Extract the seven original piano sustain waves from the specified SynthLAB disk |
| `tools/prepare_enhanced_assets.py` | Prepare and verify the FPGA's built-in audio ROM inventory |

Run these examples from the repository root in PowerShell, using Python 3. The general audio packer needs NumPy, SciPy and SoundFile for WAV/FLAC conversion and audio analysis. The A2I1 packer needs only the standard library.

```powershell
py -3 -m pip install numpy scipy soundfile
py -3 tools/pack_a2i2.py --self-test
py -3 tools/pack_a2i2.py --stable-self-test
```

### Original SynthLAB piano as a loadable legacy instrument

Use a lawfully obtained local ProDOS-order System 6.0.4 SynthLAB disk. This extractor expects the pinned piano source layout; it is not yet a generic SynthLAB instrument browser.

```powershell
py -3 tools/extract_synthlab_piano.py --disk "C:/Samples/synthLAB.po" --out "Instruments/piano_multisustain.mem"
py -3 tools/pack_a2i1.py "Instruments/piano_multisustain.mem" "Instruments/SynthLAB-Piano.a2i"
```

The result is 5,648 bytes including the 16-byte header (5,632 waveform bytes). For another already-prepared seven-zone raw offset-binary bank, use `pack_a2i1.py source.raw output.a2i --raw`. Arbitrary SynthLAB instruments still require extraction and zone preparation; do not assume all native instrument/envelope metadata translates automatically.

For FPGA ROM preparation from the local disk:

```powershell
py -3 tools/prepare_enhanced_assets.py --offline --disk "C:/Samples/synthLAB.po"
```

### Salamander Grand

Supply the original FLAC samples in the specified local directory (or explicitly opt into the packer's `--download` option).

```powershell
py -3 tools/pack_a2i2.py "Instruments/Salamander-64K.a2i" --salamander "C:/Samples/Salamander" --transparent-sustain --bass-root-ratio 0.5 --bank-kib 64
py -3 tools/pack_a2i2.py "Instruments/Salamander-128K.a2i" --salamander "C:/Samples/Salamander" --transparent-sustain --bass-root-ratio 0.5 --bank-kib 128
py -3 tools/pack_a2i2.py --audit-bank "Instruments/Salamander-128K.a2i"
```

The full banks contain 65,536 or 131,072 waveform bytes (65,680 or 131,216 file bytes respectively). Keep the packer-generated license text with any redistributed Salamander bank.

### Your own instruments

Provide appropriately licensed pitched WAV/FLAC files and a JSON manifest. The `file` paths are relative to the manifest. Each zone specifies a MIDI root note (or root_hz), target sample rate and power-of-two table size. `one_shot` selects the encoding:

- 0 / false: a prepared full-table loop (the source must already loop cleanly).
- 1 / true: attack/one-shot with fade.
- 2: recorded attack plus stable half-table sustain and synthesized release.
- 3: attack plus stable half-table sustain without synthesized release (A2I3; use --bank-kib 128 for manifest output).

Example manifest `my-instrument.json`, referencing your own recording:

```json
{
  "zones": [
    {"file":"C4.wav","midi":60,"rate":22050,"size":4096,"one_shot":2}
  ]
}
```

```powershell
py -3 tools/pack_a2i2.py "Instruments/My-Instrument.a2i" --manifest "my-instrument.json" --bank-kib 64
py -3 tools/pack_a2i2.py --audit-bank "Instruments/My-Instrument.a2i"
```

A one-zone bank is an authoring example, not a recommendation for realistic full-keyboard playback. Add appropriately spaced root samples for better fidelity. The manifest determines the actual table sizes; selecting 128 KiB does not automatically enlarge custom zones. All tables must fit and remain within individual 64 KiB pages. Inspect the packer's output and audition each bank.

## Load on hardware

Copy the .a2i file to an SD directory, stop playback, enter Audio Config / Instrument Type + File, and choose the file. Wait for completion. Verify the active filename, waveform count and detected capability. AUTO uses the encoded flags; available manual overrides depend on the bank. Test repeated notes, chords, sustained notes and transitions. The built-in piano can be restored without a reflash.

## Distribution and outstanding validation

Ship the Python source and this guide alongside the matching firmware and gateware. Do not bundle third-party PCM merely because it can be extracted; preserve applicable sample licenses and attribution. The existing SynthLAB extractor is piano-specific: a generic SynthLAB disk/instrument extractor is a separate authoring enhancement. No arbitrary-instrument conversion, Python test execution, new FPGA synthesis, MCU compilation or A2 hardware validation is claimed by this documentation-only freeze.
