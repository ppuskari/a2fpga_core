# M4 — Enhanced Mockingboard production audio baseline (A3 Turbo2K)

Frozen December 6, 2026 from the hardware-tested A3 source commit `597e88000ad21fb465f1c8ded76b3d4a0dfbf994` on `petar/m4-instrument-128k-a3-turbo2k`. A3 and the earlier A1/A2 branches are retained unchanged. The production branch carries the identical A3 menu and loader source, build-helper branch allowances, and this guide. No new HDL or audio-engine changes were made during promotion.

## Hardware results reported by Petar

- Built-in SynthLAB piano, sustain and attack behavior and all music modes reported working.
- Full 128 KiB bank loaded with verified CRC on A1; all 80-column screens and live block progress confirmed on A2.
- A3 Turbo2K: 128 KiB load in 8.3 seconds, matching wall-clock and on-screen timing; user reports all working and requests freeze.
- 2 KiB filesystem reads, independently checked <=512-byte SDRAM segments, full bytewise readback, CRC, retry and active-bank protection retained.
- Original A3 build remains the hardware-tested reference. Production branch has not been independently rebuilt or flashed after promotion.

See [A1 format and implementation](instrument-128k-a1.md) for format details, synthesized release and SDRAM safety. The production designation applies to this fork's audio feature set, not an official upstream release or a comprehensive regression of all unrelated peripherals.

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

Ship the Python source and this guide alongside the matching firmware and gateware. Do not bundle third-party PCM merely because it can be extracted; preserve applicable sample licenses and attribution. The existing SynthLAB extractor is piano-specific: a generic SynthLAB disk/instrument extractor is a separate authoring enhancement. No arbitrary-instrument conversion or new Python test execution is claimed. No fresh production-branch build or hardware run was performed during promotion; use the validated A3 binaries.
