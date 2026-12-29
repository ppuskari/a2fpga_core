# R61 Standard on a2n20v2 Enhanced, Tang Nano 20K

Start with **P1R2** for the largest minimum relative clock margin. Use volatile SRAM only. These results cover simulation, synthesis, placement and routing. Physical IIgs validation remains open.

[RTL commit](https://github.com/ppuskari/a2fpga_core/commit/6769ca90ab27ea4a30a9fef9383da0dc5dabb3a6) and [trace methodology](README.md). The Enhanced framebuffer project used Gowin Education 1.9.11.03 on Linux, GW2AR-LV18QN88C8/I7, version stamp 20261228160000. The launcher prepared each option pair in a separate checkout. All four edited HDL sources matched the published tree byte for byte. The six PowerShell preparation runs also generated the expected option pairs.

## Timing and capacity

Four of six passed the unchanged repository timing checker. P0R1 was still routing at the reporting cutoff and has no timing verdict. P0R0 failed four setup endpoints. Passing routes had zero setup and hold violations and zero reported TNS. Clock values are reported Fmax in MHz. Targets are 54 logic, 108 SDRAM, 27 pixel, 20 SPI. The existing PR1014 generic clock routing warnings for clk_d and spi_sclk_d remain. The constraints still exclude asynchronous crossings, so these numbers cannot establish board-level integrity.

| Route | Verdict | Setup | Hold | Logic | SDRAM | Pixel | SPI | CLS |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| P0R0 | FAIL | 4 | 0 | 53.993 | 107.887 | 37.263 | 80.334 | 10284/10368 |
| P0R1 | PENDING | — | — | — | — | — | — | — |
| P0R2 | PASS | 0 | 0 | 57.197 | 120.726 | 36.332 | 81.291 | 10284/10368 |
| P1R0 | PASS | 0 | 0 | 54.125 | 110.243 | 36.028 | 80.243 | 10275/10368 |
| P1R1 | PASS | 0 | 0 | 54.562 | 122.009 | 35.754 | 100.173 | 10275/10368 |
| P1R2 | PASS | 0 | 0 | 58.782 | 128.804 | 38.541 | 91.346 | 10275/10368 |

| Routed resource | R5 Standard P1R2 | R61 Standard P1R2 | Change |
|---|---:|---:|---:|
| Logic | 19,821 / 20,736 | 19,972 / 20,736 | +151 |
| Registers | 10,812 / 15,915 | 10,829 / 15,915 | +17 |
| Logic clusters | 10,252 / 10,368 | 10,275 / 10,368 | +23 |
| BSRAM | 45 / 46 | 45 / 46 | 0 |
| DSP | 16.5 / 24 | 16.5 / 24 | 0 |

## Validation

* 65 KEGS starting offsets times six loops reproduced the recorded event positions. All 390 loops switched into SHR at line 60 and returned at line 132.
* Icarus verified all 56,640 packed addresses and both copies of the side margins and border samples, with ideal scanline timing. Two real memory snapshots from passes 59 and 60 matched the independent SHR decoder on every packed pixel pair. Replaying pass 60 with 42-cycle reads and 3,432 clocks per line also passed.
* The R5 suite passed the localized ROM checks, pair selection, event overflow and recovery, edge and framebuffer read tests. The marker-free smoke test passed the first archived Cyclo and FTA Split cases with lock enabled only in Cyclo. The historical R9B6 check for a removed 8 by 8 marker failed as expected and the new smoke test checks those pixels as normal output.
* No physical board or analog output was available. The replay uses a model of memory responses, synthetic text and emulator-derived SHR memory. It cannot verify the italic appearance, the actual edge phase, clock crossings or coexistence with active audio.

## SRAM file SHA256

```
450ce600f25e17e7083c890ea860a20ac16a8c3a8d09c6ff3a1e59ae1b54a247  R61-Standard-P0R2.fs
bcac95358708070ea10bfab0a22c75e965e6cd82974a38d6b036f6559d654062  R61-Standard-P1R0.fs
04581002f9556a97569ed1d48830e2b3d6b9eed18322257b4ad70bcd304f68c2  R61-Standard-P1R1.fs
a2eafdd59b8b15415948713025e7c9483cce8514cba87c2d4350553000821960  R61-Standard-P1R2.fs

```
