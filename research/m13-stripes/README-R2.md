# M13 Stripes R2 - background-linked perimeter alignment

R1 is hardware confirmed to restore foreground/background palette effects and complete up/down traversal on the user's stock IIgs. Both side borders in the downward pass remain one red-band height above the text-area stripe; the upward pass is good. The disassembly places successive color changes two C02E counter units apart, or four native lines (eight HDMI rows).

R2 is a deliberately scoped **empirical alignment test**, not a demonstrated repair of the underlying native/HDMI frame-generation relationship. It adds text foreground/background observation to the existing capture history, qualifies only legacy text frames with at least two matching background/border transitions, no unmatched background transition, and no foreground transition. The decision is attached to the same completed frame bank as its border events. Replay then delays those frames by four native lines, extending the first capture color into the top eight HDMI rows and clipping the bottom; no wrap or changes to native scan counters.

R1 foreground-only and SHR/graphics behavior, static text, independent palette effects, console, framebuffer renderer, SDRAM, audio, MCU and A2XBus remain untouched. On the reversing frame where both text nibbles change, qualification is deliberately disabled. Other background-linked demos could also qualify; test cold boot, LowerPlanes, FTA X-MAS and Synchro Cyclo, but do not attempt to fix LowerPlanes mixed-mode SHR in this branch.

Acceptance: SRAM only, same ROM 01 2.8 MHz reference. Run three complete traversals and compare native RGB to HDMI. Examine both side tracks, top/bottom crossing, reversal and unchanged upward effect. If R2 misaligns the full-width borders, or reveals a dynamic relative frame offset, revert to R1 and investigate frame pairing / per-line palette metadata instead of adding further arbitrary offsets.

Reference model: python research/m13-stripes/reference_check_r2.py
Not RTL simulation. No new physical validation yet.
