# IIgs perimeter R3

Experimental FPGA-only build derived from R2. Keep the known-working MCU
firmware and Apple disk unchanged, and test the FPGA image in volatile SRAM.

## Routing changes

- Replace the border sampler's saturating tick counter and 96-state phase
  counter with one reloadable countdown.
- Validate the 220 captured display lines while explicitly skipping IIgs blank
  lines 220 through 241.
- Remove the temporary DOC/video diagnostic snapshot instance. Reads from its
  former SPI range return zero while the normal SPI response handshake remains
  intact.
- Keep the R2 four-edge capture map, three-bank handoff, and C022 palette
  behavior unchanged.

## Verified build

Gowin V1.9.11.03 Education for Linux completed the default place-and-route
strategy on 2026-12-21. Because the default strategy routed, the five alternate
place/route combinations were not run.

| Check | Result |
|---|---:|
| Setup violated endpoints | 0 |
| Hold violated endpoints | 0 |
| TNS, every reported domain | 0.000 ns |
| `spi_sclk` Fmax / constraint | 96.783 / 20.000 MHz |
| `clk_sdram` Fmax / constraint | 113.830 / 108.000 MHz |
| `clk_logic` Fmax / constraint | 54.063 / 54.000 MHz |
| `clk_pixel` Fmax / constraint | 46.056 / 27.000 MHz |
| Logic | 19,836 / 20,736 (96%) |
| CLS | 10,287 / 10,368 (100%, 81 free) |
| BSRAM | 44 / 46 (96%) |

Bitstream:

`boards/a2n20v2-Enhanced/impl/pnr/a2n20v2_enhanced_fb.fs`

SHA-256:

`fce2f3540938f3a00d7dacade169c4de2a47a20794f888c46f3f67c15fff6e55`

The logic-clock timing margin is only 0.063 MHz. Do not treat a different
tool version or a rebuilt image as equivalent without rechecking timing.

## Tests

The border-history simulation passes four edges, six sweeps, incomplete-frame
rejection, a stalled HDMI consumer, bank wrap, SHR gating, and reset. The C022
test passes all 256 text register values and confirms C034 isolation.

## Hardware checks

This routed image is not hardware-validated yet. Test it in volatile FPGA SRAM
only, then verify:

1. 3200-color SHR remains correct (R1 was confirmed working).
2. Cold-boot text is white on medium blue with a medium-blue border.
3. X-MAS menu top/side fragments and Split Demo side bands track the beam
   without vertical drift; lower-border animation remains active.
4. NTP at 20 MHz, Native DOC publication, CoGS, and console entry/exit still
   work before promoting the branch.
