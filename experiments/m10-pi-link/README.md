# M10 A1 — Raspberry Pi coprocessor direct-link experiment

Baseline: M8 A2R1 83b407a5c2a4d93fc513930e039e699ea4886719. FPGA source and project unchanged. Only MCU Stage2 and Pi-side scripts are new/changed. Not an audio streaming implementation yet. Separate branch protects M8.

## Setup (Pi Zero 2 W, Raspberry Pi OS Lite)
1. Configure Wi-Fi/SSH in Raspberry Pi Imager. Use a trusted isolated LAN for SSH. Boot and verify Wi-Fi SSH access before configuring USB.
2. Edit /boot/firmware/config.txt (older OS /boot/config.txt). Under [all], ensure exactly one active DWC2 overlay: `dtoverlay=dwc2,dr_mode=peripheral`. Remove conflicting gadget configurations (e.g. modules-load=dwc2,g_ether or a preexisting automatic gadget service) only if actually present; preserve the single-line cmdline.txt format. Reboot Pi. Check `ls /sys/class/udc`.
3. Clone this branch on Pi or copy this directory. Run `sudo bash setup-ecm.sh up`. Script configures one CDC-ECM function (no RNDIS, no ACM), fixed locally administered MACs and 192.168.77.1/24. It is deliberately temporary; after reboot run again. If partial configuration remains, inspect configfs before retry; `sudo bash setup-ecm.sh down` removes only our gadget.
4. Run `python3 pi_link_server.py` in SSH terminal. Listens only on Pi USB address, TCP 19777. No shell/file operations; no authentication; do not publish to the Internet.
5. Use USB data port on Pi Zero 2 W, not PWR IN. Use a quality externally powered USB hub connected to the A2FPGA host, a data-capable USB cable, and sufficient downstream current. Do not parallel two unisolated 5 V supplies or backfeed the Apple/card. Do not plug a USB-C host-to-host cable into the Pi 4 power port. Pi Zero 2 W is primary target. One network adapter at a time: disconnect any RTL/ASIX dongle before using ECM. USB keyboard can remain on hub; retain local menu access.
6. Flash ONLY matching M10 A1 BL616 Stage2; leave verified M8 FPGA flash installed. In MCU menu NETWORK select PI DIRECT IP (SAVE + APPLY) using local keyboard, sets static 192.168.77.2/24, gateway 0.0.0.0, DHCP off. This intentionally changes persistent network settings; record old settings first. Use one adapter only. For first test, cold power-cycle Apple/card after saving preset and Pi is running. Do not assume ECM hotplug reliable until tested.
7. If the Pi's network manager changes the USB address, mark just that gadget interface unmanaged or configure a static profile and recheck `ip -br addr`. Check MCU console "M10 ECM: DEVICE FOUND", RX ARM, IP and FIRST RX FRAME; Pi `ip -br addr`, `ping -c 4 192.168.77.2`. Try `curl --ftp-pasv -u anonymous: ftp://192.168.77.2/` and `telnet 192.168.77.2 23` if available; FTP/Telnet are plaintext trusted-LAN services.
8. NETWORK > PI LINK TEST (1 MIB EACH WAY), Y to console. Expect PI RTT AVG/MAX/MIN, PI RX ... KIB/S ... OK, PI TX ... KIB/S ... OK, PI A1: ALL TESTS PASS. No fabricated expected speed. Repeat with music, SSI, Disk II and USB keyboard activity; inspect underrun count and responsiveness. Run only one test at a time. A failed result must be diagnosed by stage.

## Build on Windows
`git clone --single-branch --branch petar/m10-pi-link-a1 https://github.com/ppuskari/a2fpga_core.git "C:\AppleIIgsDev_02\a2fpga-m10-pi-link-a1"`
`Set-Location "C:\AppleIIgsDev_02\a2fpga-m10-pi-link-a1"; .\M4.ps1 Build -DevRoot "C:\AppleIIgsDev_02" -Jobs 4`
Use existing tested stage2 updater or PC programming path after review. No new FPGA image needed. Preserve M8 Stage2 recovery. Restore previous network values/DHCP before reconnecting a normal LAN dongle.

## Host-only protocol check
Run `python3 test_pi_link.py` in this directory before using real hardware. This checks fragmentation, 16 echoes, 1 MiB transfers, rejection of corrupt uploads and oversized messages. It does not validate MCU or USB.

## Protocol
TCP 19777, 12-byte header: ASCII A2P1, op uint8, three reserved zero bytes, little-endian uint32 length. Request operations 1 echo (<=1024), 2 download, 3 upload. Reply op OR 0x80 with same length; echo/download then payload; upload ACK only after server validates entire payload. Pattern byte at offset i = ((i*31) XOR (i>>8) XOR (i>>16)) & 255. Exact stream read/write loops, one connection, 16 x 32-byte RTT then 1 MiB each direction. Receiver verifies every byte. Nonblocking MCU socket/select deadline; 5 s connect, 5 s per echo, 30 s per bulk. One low-priority static 4 KiB task stack, 1 KiB payload; task created only on request, then sleeps. Static SRAM reserved even before use. Socket allocations still depend on lwIP heap. No background network traffic from the new worker.

## Engineering decisions and limitations
- Use CDC-ECM class already in CherryUSB instead of new custom USB class. Pi configfs makes exactly one ECM configuration. Existing ECM path was experimental, not known to work with Pi.
- Correct lwIP static setup context: raw netif_set_addr in tcpip callback, netifapi from menu task. ECM stop removes interface on tcpip thread. Reporter ends on disconnect epoch; RX arm falls back after 1 second rather than waiting forever for a carrier notification; no speculative toggle sweep. Physical hotplug, USB endpoint behavior, reconnect races and memory headroom require tests.
- Existing W5100 raw frame bridge is RTL-specific. Pi direct link is MCU networking only; Apple-side IP65 through Pi is a later milestone. No Wi-Fi routing/NAT, audio decode, streaming, new mailbox, dual-interface support or FPGA changes.
- 44.1 kHz stereo PCM needs 176400 B/s (172.27 KiB/s) sustained before protocol overhead; both directions measured separately, not simultaneous/full-duplex. Target useful margin >=350 KiB/s RX with audio active, but throughput alone does not establish bounded audio latency. A2 separate buffers/backpressure/PCM ownership.
- Source-only until BL616 cross-compile and physical tests. Verify SDK lwIP nonblocking/select support and static SRAM/heap map. M8 rollback is MCU-only plus restoring network settings. USB gadget power and descriptor compatibility are hardware risks.

References: Raspberry Pi OTG guide (https://pip-assets.raspberrypi.com/categories/685-app-notes-guides-whitepapers/documents/RP-009276-WP-1-Using%20OTG%20mode%20on%20Raspberry%20Pi%20SBCs.pdf), Linux configfs (https://www.kernel.org/doc/html/latest/usb/gadget_configfs.html).
