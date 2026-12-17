# A7R2 candidate: native display discipline and MOD publication

- FPGA HDL unchanged from A7R1. Use existing A7R1 bitstream; 20 MHz SPI remains the lab target.
- MCU: telnet console v = publish native DOC/AY/SSI, w = publish post-limiter local HxCMOD PCM, V = stop either. Start w during playback; a five-second absence of PCM triggers standard reconnect/backoff. The publisher uses the existing A6 protocol, Debian endpoint and Windows listen command.
- Four 1024-byte WRAM banks on demand; no SPI reads or socket calls from the MOD producer. Overflow drops newest network block, not HDMI. Stop/source change frees WRAM after producer quiesces. No audio arriving from a network receiver enters this path.
- Native IIe/IIgs: explicit Ctrl-Y home + Ctrl-J row placement, bounded rows and no native automatic scroll. A full page starts fresh; earlier scrollback is not retained onscreen. II/II+ Videx/40-column COUT stays in the previous path. The MOD overlay is untouched.
- Universal launcher, NTPDIAG, NTP and radio overlays are hash-pinned binary compatibility patches because original source is not in the repo. Exact known COUT/PRBYTE operands only, appended ca65 shims with fixed memory limits. Radio standalone is rebuilt from source. R5 NTP and M8 MOD standalone remain available as controls.
- This is an experimental hardware candidate: real IIe and IIgs firmware, Videx, screen behavior, BL616 SDK/linker stack/heap and physical network stress remain to be validated. CI exercises native mocks, 6502 shim behavior and source-build clients, not full hardware.
- During FTP STOR and NTP song loading, retain existing FTP guard for the comparison; no storage scheduler or guard change is bundled here.
