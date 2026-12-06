# M8 A2 — split virtual slots and relocatable A2MEDIA

Baseline M8 Videx A1 a770e5b9a0197e5de02d1bfd95b36fa8c1fbde28; validated M7 FTP A2 is unchanged.
Paired ProDOS browser: ppuskari/a2media.system, petar/m8-relocatable-mailbox-a1.
No audio engine, FTP, USB, storage transfer, updater, or Apple reset logic changes.

## Address contract

DEVSEL (C080 + 16*slot through +15) and IOSEL (Cn00-CnFF) are independent.
ID 0 means no FPGA response in that space; it does not disable a native or physical peripheral.
IDs 2 MB, 3 SSC, 4 Disk II, 5 Uthernet, 6 HDD, 7 Videx, 8 A2MEDIA.
SuperSprite ID 1 remains disabled pending resource testing.
Packed SPI 0x60..0x67: high nibble IOSEL, low nibble DEVSEL. F high means no IOSEL;
00 both empty. 25 = Uthernet DEVSEL and Mockingboard IOSEL, F8 = mailbox DEVSEL only.
0x77 read B0/B1 identifies split-capable FPGA and IIgs DIP; writes remain FIFO_POP.
Legacy IDs 0..8 accepted by FPGA; MCU sends legacy IDs to old FPGA. Matching images required
for split operation. Keep the v3 settings blob size and CRC unchanged; use 10 reserved bytes
for tag S2 and packed slots, preserve single-card legacy projection for rollback.
If rolling back after editing split assignments, review the single-card slot map again.
The shared slotmaker parameter defaults off for other boards.
Slotmaker stages writes and publishes the full map on the existing 0x6B strobe;
scan DEVSEL and IOSEL owners, clearing peripheral enable latches once at slot zero.
Expansion ROM ownership is still per-card and not a freely assignable third map.
One instance per virtual peripheral; SSC, Disk II, HDD and Videx need paired halves.
A2MEDIA and Uthernet only require DEVSEL. Mockingboard requires IOSEL;
native DOC/Shared on II/IIe requires MB DEVSEL too. IIgs native DOC independent.
Videx slot 3 only, inhibited by IIgs DIP. Do not select Videx on a IIe.
No attempt to automatically detect II+ vs IIe in FPGA, or alter IIgs control panel.

## Presets (draft only, explicit save/apply)

Baseline (preserves IIe/IIgs prior map): 00 00 33 F8 22 44 66 00.
Apple II+: 00 F8 33 77 25 44 66 00.
Apple IIe: 00 F5 33 F8 22 44 66 00.
Apple IIgs: 00 00 25 F8 00 00 00 00.
For IIgs preset, set slot 2 Your Card, slot 3 Built-in Text Display,
slot 4 Mouse Port; leave other native ports as desired. Slot 2 external
MB/Uthernet is a proposed configuration, not hardware-verified.
On II+ choose V at A2MEDIA startup only if Videx is configured and active;
choose 4 for 40-column monitor. Select actual mailbox slot 1..7, Return
defaults to 1 on II/II+ or 3 on IIe/IIgs. No blind probes of all physical
devices; only selected slot signature is read. A2MEDIA M2 protocol unchanged.
Physical printer slot 1 can coexist with mailbox DEVSEL only if printer does
not decode that DEVSEL window; if it does, relocate mailbox.

## Verification order

1. Build FPGA framebuffer and MCU; confirm timing and resource report.
2. Install MCU first, then FPGA, using PC recovery or validated self-update.
3. On IIe/IIgs test baseline A2MEDIA slot 3, audio/FTP/Telnet,
   then test mailbox slot 1 or another genuinely free slot.
4. On IIgs preset verify native 80 columns, ADB mouse and Apple-side network.
5. On II+ test PR#3 and cursor/scrolling/reset, A2MEDIA Videx and 40-col,
   slot 4 MB + Uthernet in Enhanced/Original, and actual printer coexistence.
6. Check legacy mode conflicts and map save/restore; reboot Apple after reconfig.
7. Compare large concurrent MOD/MB/FTP workload with M7.
Source-only FPGA/MCU candidate; no cross-compile, Gowin timing or hardware
validation claimed. A2MEDIA separate repository CI built and validated disk images.
