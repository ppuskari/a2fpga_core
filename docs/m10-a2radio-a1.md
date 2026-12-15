# M10 A2RADIO A1 — resource control
Base: Beta1 unified 18e3f230e3b856ddcc7e7f517791ffb3484f14f5. No HDL changes. Reuse timing-closed Beta1 FPGA. MCU-only rebuild; use existing M4.ps1 and configured radio gateway IPv4. The Beta1 ProDOS disk remains unchanged; CI produces a separate M10-A2RADIO-A1.po with A2RADIO.SYSTEM added.

## AXB1 v1 resource contract (LAN beta)
20-byte header !4sBBHIII: AXB1, version 1, opcode, flags, sequence, payload bytes, CRC32. Network byte order for integers; requests flags=0, reply flags=1, error flags=3. Max 1024 bytes. TCP one RPC per connection, control port 48723. PCM OPEN and data unchanged at TCP 48722.

- DESCRIBE 24: empty request; 40-byte !BBBBHH32s: descriptor version 1, resource kind 1 (radio), capabilities bits 0=catalog, 1=select, 2=status, compact page size 3, PCM/control ports, ASCII name.
- SEARCH 21 and SEARCH_SMALL 25: 2-byte BE offset + ASCII query 0..64; reply !HHB (offset,total,count) and count records !IH40s20s (id, bitrate kbps, name, genre). 8 or 3 records respectively. Stable catalog during process lifetime. IDs unique within a gateway, not globally unique.
- SELECT 22: BE uint32 station ID, reply same ID. Selection is per requesting source IPv4 and applies to its next PCM OPEN. STATUS 23: empty, reply !II selected, active/opening (0 none).
- Discovery: UDP 48723 request exactly AXB1 DESCRIBE with seq=0 and empty payload. Reply same descriptor. Allowlisted IPv4 only. Bind wildcard explicitly using --discovery-bind 0.0.0.0 for subnet broadcasts. No WAN discovery, authentication, persistent endpoint UUID, or remote-target routing yet. Separate control and data sessions; one PCM listener/session per gateway. Add nodes for more capacity.

## MCU bridge
Apple selects a ROMless media mailbox slot; signature MB v1 + A5 at +F. Use ARM 21 (M2 CAPS is 20 and returns 02), write opcode and request body to +5, then command 51 (submit); 52 poll (F0 pending, 00 completed with length-prefixed reply, E7 error). 50 returns 5B capability. 53 requests local PCM restart using selected station; 54 requests local stop; 55 returns local active/pending byte. Respect existing mailbox command admission and ACK sequencing. 224-byte static control buffer, nonblocking socket operations in media task, absolute 3s deadline, no new task/FPGA/SDRAM allocation. Completion means command accepted or gateway reply, not guaranteed audio playback. Local MOD retains priority. SPI rate switching disallowed during radio. No arbitrary URL submission or untrusted external directory.

## A1R1 correction
The first A1 client and its mock incorrectly used M2 CAPS (20) for ARM. A1R1 corrects the host only; the emulator reads command values from the real MCU header and tests slots 2 and 3. No MCU or FPGA rebuild is needed.

## Test
1. Preserve known-good Beta1 flash and MCU; build M10 MCU with M4.ps1. No FPGA rebuild required.
2. Run gateway on Debian with --bind 192.168.7.74 --allow 192.168.7.72 --allow 192.168.7.74 --catalog radio_catalog.json --default 1 --discovery-bind 0.0.0.0. Stop prior A1 gateway first. Adjust allowlist and IPs for lab.
3. From a second Debian shell: python3 a2xbus_resource.py --host 192.168.7.74 describe ; python3 a2xbus_resource.py discover --address 192.168.7.74 ; python3 a2xbus_resource.py --host 192.168.7.74 search ambient. CLI selects its own source IP, not the card.
4. Mount M10-A2RADIO-A1.po; run -A2RADIO.SYSTEM; choose mailbox slot (normally 3). Use native IIe/IIgs or configured Videx in slot 3. S searches, C catalog, F/G page, 1-3 select/play, I IDs, K stop, Q leaves radio playing.
5. Test bad gateway, no network, no results, station switch, local MOD arbitration, FTP during playback/search, NTP coexistence, and OCRAM/WRAM/stack/alloc counters. No native automatic UDP discovery yet: MCU uses compiled gateway address; desktop CLI can discover. Default catalog has one real station; operator may add more trusted entries. No new full desktop GUI or local playback sink in this increment.

CI builds the NMOS SYS, exercises mock mailbox and gateway, and writes a separate 8 MiB image. Real BL616 build and hardware validation still required. Do not flash untested binaries as golden release.
