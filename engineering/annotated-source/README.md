# A2FPGA Enhanced — annotated engineering source library

**Edition:** M8 A2R1 Lean Production, 2026-12-06  
**Production source:** [`83b407a5c2a4d93fc513930e039e699ea4886719`](https://github.com/ppuskari/a2fpga_core/commit/83b407a5c2a4d93fc513930e039e699ea4886719)  
**Audience:** hobbyists with undergraduate electrical engineering / computer science experience.

This is the companion to the engineering history. It is a source-reading library, NOT an alternative build tree. The working FPGA and MCU sources remain in their original locations. All original source text and notices are retained. New teaching commentary is prefixed with `// EDU: `; the comments distinguish implementation, motivation, and limitations. Historic original comments may refer to older milestone names or fixed slots.

## Coverage

The manifest contains 219 source/reference files from the framebuffer Gowin project, BL616 host/shared/device source, SSI263 reference, and license. 66 core files have manually authored educational overviews and 458 in-place explanations of selected functions, hardware states, and expressions; the remaining source files are exact reference copies, not yet individually annotated. A few notes with ambiguous source anchors are at the top of their files. This is a substantial first edition, not an exhaustive explanation of every line, helper, or imported algorithm. The five annotation indexes explicitly enumerate reviewed files.

- [FPGA annotation index](fpga-annotations.json)
- [MCU annotation index](mcu-annotations.json)
- [Integration annotation index](integration-annotations.json)
- [Bus, video, memory and support annotations](support-annotations.json)
- [Audio timing and output annotations](audio-support-annotations.json)
- [Complete source inventory and original Git blobs](manifest.json)
- [Reading guide and design invariants](READING-GUIDE.md)

## Where to begin

| Subject | Start here (relative to source/) |
| --- | --- |
| FPGA integration | [Enhanced top.sv](source/boards/a2n20v2-Enhanced/hdl/top.sv) |
| Ensoniq synthesizer | [DOC5503](source/hdl/sound/doc5503.sv), [Sound GLU](source/hdl/sound/sound_glu.sv) |
| Sampled Mockingboard | [MB-to-DOC bridge](source/boards/a2n20v2-Enhanced/hdl/mb_doc_bridge.sv) |
| Speech | [FPGA hybrid transport](source/boards/a2n20v2-Enhanced/hdl/ssi263_hybrid_bridge.sv), [BL616 renderer](source/boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/ssi263_hybrid.c) |
| MOD | [PCM task](source/boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/mcu_mod_audio.c), [sample store](source/boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/mcu_mod_sample_store.c), [pattern store](source/boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/mcu_mod_pattern_store.c) |
| Slots | [slotmaker](source/hdl/slots/slotmaker.sv), [settings](source/boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/settings.c), [menu](source/boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/menu.c) |
| Storage | [disk broker](source/boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/disk.c), [SD staging](source/boards/a2n20v2-Enhanced/hdl/bl616/fpga_sd_burst.sv), [SD firmware](source/boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware/sdmm.c) |
| Networking | [FTP](source/boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/ftpd.c), [Telnet](source/boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/telnetd.c), [W5100 MCU](source/boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/w5100.c), [SSC bridge](source/boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/sscbridge.c) |
| Maintenance | [MCU updater](source/boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/fwupdate.c), [FPGA updater](source/boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/fpgaupdate.c) |
| Video | [Videx bus](source/hdl/videx/videx_card.sv), [Videx generator](source/hdl/video/videx_gen.sv), [framebuffer](source/hdl/video/sdram_framebuffer.sv) |

## Integrity and maintenance

From repository root: `py -3 engineering/annotated-source/verify.py` (or `python3` on Unix). This validates each original blob SHA after removing only the added EDU lines. It does not synthesize or compile this reading copy. The authoritative build still uses the original Gowin project and firmware CMakeLists.

The mirror includes sources of some inactive or alternate components for context, not a claim of elaboration. ROM/hex/mem payloads, external SDK, generated build outputs, disk images and the separate A2MEDIA application repository are not duplicated. The original repository's LICENSE and LICENSES/ remain authoritative; retained copyright and licensing notices apply to each file, including third-party code. Do not distribute this subdirectory as a standalone package without its applicable licenses. Preserve all notices when adding explanations.

For a new production version, create a new edition from its pinned commit, revalidate commentary against actual source, and check the manifest. Do not edit executable code in this tree or add it to recursive synthesis/compiler globs.
