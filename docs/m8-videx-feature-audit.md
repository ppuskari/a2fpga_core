# M8 Videx A1 — Enhanced feature parity checkpoint

Baseline: hardware-validated M7 FTP A2, d789bb4661d2b42daf38184f03086df1a9088c51.
No audio engine, updater, FTP, USB, SD transfer or network driver changes.

## Slot ownership

Enhanced board-only power-on slot map (0..7): 00 00 03 08 02 04 06 00.
A2MEDIA mailbox ID 8 exclusively owns slot 3 when selected. Videx ID 7
can only use slot 3; select it only on an Apple ][/][+ with suitable firmware.
Videx is inhibited by the physical IIgs DIP selection, not a speculative
IIe detector. IIe users should use their native 80-column hardware.
Uthernet II ID 5 may be assigned to a free slot instead of slot 3 if
A2MEDIA is needed concurrently. A2MEDIA.SYSTEM still uses $C0B0–$C0BF.
A saved explicit slot-3 Uthernet or EMPTY assignment now really disables
A2MEDIA, unlike the old unconditional mailbox. DEFAULT now means A2MEDIA.
No settings blob layout/version change. Slot 7 DEFAULT is EMPTY while
SuperSprite is disabled; explicit saved SuperSprite resolves to EMPTY.

This branch requires matching MCU and FPGA. Install MCU first, then FPGA.
The old FPGA ignores the mailbox card ID but retains unconditional mailbox
decode; the new FPGA honors the new slot map. Do not select Videx until both
images are installed. Revert to the original FTP A2 pair for recovery.

## Audit

- Videx: existing framebuffer generator, ROMs and mux retained. Enable
  the card and import upstream 6845 retention/initialization fix (upstream
  blob fed5ce3854e832aca86692d8e017f939290d11ae), add IIgs DIP inhibition.
- SuperSprite/F18A: deliberately not elaborated in A1. Needs separate
  resource/timing trial with all working audio features retained. Existing
  disabled GPU-interface tieoffs must be reviewed before enabling F18A.
- Uthernet II: logic enabled previously, but mailbox overrode slot-3
  device I/O; new slot mapping resolves that conflict. MCU Ethernet/Telnet/
  FTP success does not prove Apple-side W5100 operation; test IP65/ADTPro.
- Super Serial Card: logic enabled; ADTPro/modem path needs regression test.
- Disk II: logic enabled, image serving present. Regression test.
- ProDOS HDD: logic enabled and hdl/disk/hdd.sv matches upstream
  blob 4fe934793ff2d26d86b2b426830c513b7d4f0605, including ST_DRAIN_WAIT.
  Our disk.c still has explicit rw=false containment. Upstream removed it.
  Test writable expendable images in a separate branch before lifting it.
- Native II/IIe/IIgs video/framebuffer, Apple speaker, native DOC,
  original/Enhanced/Shared audio, SSI263, MOD, A2MEDIA, USB host, OTA,
  FTP and Telnet remain in the build. Prior hardware validation does not
  replace regression testing this changed gateware.
- Upstream core README explicitly does not implement SuperSprite TMS5220
  or Mockingboard Votrax SC-01 speech; not missing parity features.
- HDMI sleep differs from stock non-Enhanced board, but matches upstream
  Enhanced default. No change requested.
- Upstream live FPGA reload with MCU services retained differs from our
  validated full MCU warm restart after FPGA reload. No change requested.

## Test sequence

1. Build both components. Check actual Gowin utilization and timing;
   do not install a failing build. Confirm local piano ROM integrity.
2. Install MCU first, then matching FPGA, using known-good recovery pair.
3. On IIe/IIgs keep slot 3 DEFAULT/A2MEDIA: verify A2MEDIA directory and
   playback, all normal video modes, audio, FTP and Telnet.
4. Move Uthernet II to a genuinely free slot, save/apply and reset Apple.
   Test Apple-side network access; MCU FTP/Telnet should remain independent.
5. On Apple ][+ only, select Videx in slot 3, save/apply, reset; PR#3
   should enter 80-col, PR#0 should return to native output. Check cursor,
   scrolling, Ctrl-Reset, MCU menu takeover, CP/M if available.
6. Revert slot 3 to DEFAULT/A2MEDIA when switching back to IIe/IIgs.

Source-only candidate: no Gowin synthesis, MCU compilation or hardware
test is represented by this commit.
