# M13 R70B integration accounting — 2027-01-01

Base tree: fa096f0cfc4bb4fa318174a22e027edfcdc6e80c (default branch before this audit).
All 297 fetched remote branch tips were compared by Git tree, not just commit ancestry.
[Branch tips](branch-tips.tsv) gives each SHA and count of paths added/modified/removed
**relative to this base**, and [branch-only paths](branch-only-paths.tsv) lists all
529 unique paths absent from the base with incidence and an example containing ref.
These are point-in-time inventories, not evidence that every branch change is suitable
for release. Original refs are retained; no history rewriting or blanket merges.

| Release component | Disposition |
|---|---|
| R70B DOC + R69 video | Exact active HDL/project tree matches R70B branch. No RTL changes. |
| M12 RC2 | Active client, host and BL616 source identical to RC2. |
| A7R7R2 | Active client source matches A7R7R2 NTP compatibility branch. Exact released disk retained. |
| AudioFX R6-R1 | Rack code and CMake match R6; newer relay and replay tests preserved. |
| M11 A2 | Engine/vendor source matches, newer MSVC compatibility retained. |
| Pi phase 1, M10 Pi link A1 | Restore lab scripts and historical MCU reference patch under experiments; no active MCU changes. |
| Raster trace | Restore tools/raster_trace from its dedicated branch; historical diagnostics only. |
| A2MEDIA separate repository | Vendor the source and build tools at 40e8d03d3dca422b91bc21c61bc4e9c1ec095523, cited by recovery notes; not a claim that these alone regenerate every recovered payload. |
| Remaining branches | Preserve their refs and inventory; alternative GS-only profile, historical hardware revisions, abandoned timing/palette/speech strategies, experiments and diagnostics are not automatically merged into the validated build. |

The only selected FPGA is the owner's golden P1R2 (BIN/BINX/FS verified);
old independent build output and timing report belong to the earlier release,
not to that golden FPGA. Stage2 output is the previously compile-verified
integrated firmware, not the user's unspecified newer locally built binary.
The original Stage1 and non-framebuffer project outputs are untouched.

Reproducibility limits: the BL616 SDK/toolchain and JUCE are external build
dependencies; Windows rack needs local compilation. The recovered A7R7R2 image
is retained exactly: some historical Apple application payloads and baseline
disk are binary-derived, not proven from clean assembly source. The separate
A2MEDIA snapshot does not erase that gap. The Pi experiment is not a production
USB/PCM bridge. No new timing closure or hardware validation is claimed.
