# M10 A7R6 catalog candidate

Base: MICRO (2ef710e5888937be10270f9dd6bd9952a13a4e54). No HDL, routing, clock, SPI or Debian/Windows changes. Retain hardware-tested MICRO bitstream.

- Apple MOD picker J borrows immutable filename chunks from the completed identical folder catalog; the independent 4-byte track descriptors preserve sorted order and selected start. Recursive / uncached console scans still use the original scan.
- NTP and MOD browser both retain the 512-entry ceiling (including directories); NTP releases a stopped MOD playlist before scanning, so reselect a MOD to restart that old list. Active MOD playback is never stopped by reclamation.
- NOWPLAY reply retains its bounded protocol, prefixes actual loaded MOD channel count, and keeps the prior title visible across successful next-track loads; explicit stop, failed playback, or playlist end clears it.
- Original NTP 6502 source and Universal MOD overlay source are not present in this branch. NTP fixed-screen Now Playing, channel label and end-to-end 500-entry NTP paging need source recovery and hardware verification. No unaudited binary editing.
- CI exercises 500 shared track references, retention after either owner releases first, capacity failure with no retained refs, and 4/6/8-channel now-playing metadata. Firmware compilation and physical tests remain required.

Hardware acceptance: select a 500-entry MOD folder, J at first track and near last track; check MCU JUKE: SHARED M2 TRACKS=500, JUKE SHARED READY; play next, stop, open NTP folder, check RELEASED IDLE CATALOG FOR NTP and M2 READY. Verify 4/8-channel titles, NTP page through 500 entries, stream publication, 20 MHz and no video snow.
