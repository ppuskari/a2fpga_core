# R9B9 framebuffer write aperture
**Hardware candidate, not hardware-validated.** Start from R9B7 automatic (remote 605dab303b48d3de3832d86b44fd2ec84c284586). R9B8's new perimeter geometry is deliberately excluded. No SDRAM controller, clock/SDC, VGC, border, DOC, or MCU changes.

## Reproduced fault
The 54 MHz FIFO head can change on the same source edge as the write request starts or ends. The 108 MHz CDC registers sample the address, data and request independently. The board explicitly false-paths both logic/SDRAM clock crossings. A passing P&R report therefore does not quantify the relative arrival times. R9B7 fixes consecutive write pulses but does not enforce a stable payload aperture around the remaining pulses.

The new two-bit ARM/SEND/HOLD state holds the FIFO head stable for one complete client cycle before asserting the rising-edge request, then keeps it unchanged for one full client cycle after the pulse. The FIFO pointer advances only at the end of HOLD. This retains the R9B7 low interval, without adding a wide data register or switching any other client to a new CDC protocol. The guard is bounded by the tested skew range and is not an unrestricted asynchronous handshake.

## Measured Verilator results
The bench instantiates unmodified mem_port_cdc, sdram_ports, and sdram (108 MHz parameter), plus the actual framebuffer module. The scoreboard reconstructs physical WRITE addresses and checks all 32 data bits against the expected address-coded pixel pair. Periods are scaled to 20/10/40 ns; phase 5 aligns the fast and client rising edges, phase 6 offsets them by 1 ns. Delay injection is experimental, not post-route timing data. Traffic 2 concurrently fetches display lines and issues synthetic auxiliary reads. Pixel input pace of four client cycles matches the board framebuffer writer.

| Case | Words | R9B7 wrong data | R9B7 missing/duplicate | R9B9 wrong/missing |
|---|---:|---:|---:|---:|
| SHR, phase 6, 3 ns data-only skew | 64,000 | 32,082 | 0 / 0 | 0 / 0 |
| SHR, phase 6, 3 ns address-only skew | 64,000 | 32,081 | 13,341 / 13,341 | 0 / 0 |
| SHR, phase 6, 2 ns both | 64,000 | 103 | 13,341 / 13,341 | 0 / 0 |
| 560×192, phase 6, 3 ns data-only skew | 53,760 | 27,355 | 0 / 0 | 0 / 0 |
| 560×192, nominal | 53,760 | 0 | 0 / 0 | 0 / 0 |

All 24 guarded sweep cases (1,515,520 expected words) had zero wrong, duplicate, missing, or FIFO-dropped words and zero observed unready display line starts. Six independent-skew tests additionally checked write completion counts and maximum FIFO occupancy (3 words). The original can corrupt data despite matching pop, accepted, WRITE and completion counts; passive diagnostics need not flag this case.

No vendor SDRAM chip timing, returned RGB data, full DOC workload or complete emulator-driven demo has been modeled in this experiment. The read path is used for traffic and line-fetch availability, not pixel correctness. The injection demonstrates a specific plausible mechanism, not proof of the precise physical failure in the photographed R9B8 build. Gowin synthesis, place/route, timing and hardware testing are still required.

## Reproduce
Use Verilator 5.38 or compatible, C++20 compiler, Bash and the R9B7 ancestor in Git. Run from the checkout:

    bash research/r9b9/run.sh

The runner uses strict assertions on the guarded candidate. The first phase sweep and the independent-address/data experiments are also preserved as measured output in results.txt.

## Hardware acceptance
Compare against the saved R9B7 FPGA image. First check 40/80-column cold boot, then FTA Split, Colors by Deluxe fill mode, DOC playback, and Synchro Cyclo. Since the old perimeter geometry is retained, the localized top/bottom ridges may remain; do not conflate those with shared framebuffer corruption. Only program a newly generated image after the existing timing gate and normal P&R checks pass. Test volatile SRAM first and retain the R9B7 rollback.
