# A7R4-KEYS — isolated UI-only arrow candidate

Retains A7R4 FPGA, BL616 and host tools. In both NTP pickers and both
MOD pickers, left ($08 / Ctrl-H) selects previous and right ($15 /
Ctrl-U) selects next. These aliases apply on each Apple II model;
Ctrl-J/K, native down/up, U/D, B parent, Return, Esc and Q remain.
Only the file-picker dispatch is modified: text entry/backspace,
radio search and playback controls are unaffected. R5 rollback
is byte-identical. The numbered radio catalog does not use a cursor.

The ProDOS disk packager validates the original hashes, checks opcode
signatures, then executes picker dispatch tests in a 6502 emulator for
all keys listed above, with actual linked navigation target addresses.
The patches are length-preserving. Existing A7R4 tests run unchanged.
No hardware validation or fixes to video, NTP parser or jukebox pause
are implied; keep this branch separate from current hardware testing.
