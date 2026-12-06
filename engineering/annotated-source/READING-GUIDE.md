# Reader's guide — design reasoning and invariants

## 1. Think in two machines and several clock domains

The Apple runs its original CPU and motherboard peripherals. The card's FPGA observes selected bus cycles, implements compatible virtual peripheral registers/ROMs, maintains a video shadow, and emits HDMI. The BL616 runs a FreeRTOS host application, services FAT storage and USB/networking, renders tracker audio and speech, and controls the FPGA over SPI. An Apple bus cycle is not a blocking C function call. The FPGA needs bounded response timing; long work is requested asynchronously and acknowledged later.

The FPGA logic domain is 54 MHz, SDRAM 108 MHz, pixel 27 MHz. At 44.1 kHz one output audio frame is approximately 22.68 microseconds apart. A fractional sample-enable preserves the average rate without rounding to a wrong integer divisor. Clock-domain crossings require data/valid coherence. A two-flop synchronizer does not magically make a changing multi-bit bus coherent. Use the actual clock relationship, request/acknowledge or FIFO implementation.

## 2. Sound: follow ownership before following samples

| Personality | FPGA DOC owner | AY | SSI | MCU MOD |
| --- | --- | --- | --- | --- |
| Enhanced | MB translator | Selected effects | Yes | Independent PCM |
| Original | None | Original | Yes | Independent PCM |
| Native DOC | CPU | Disabled | Disabled | Independent PCM |
| Shared | CPU | Original | Yes | Independent PCM |

The physical IIgs Ensoniq remains independent. Native/Shared are needed to reproduce CPU-programmed native DOC audio over the card's HDMI; Original/Enhanced do not do that in this edition. On II+/IIe direct DOC uses the virtual MB DEVSEL window. Do not assign Uthernet to that same window while requesting Native/Shared.

Read the DOC accumulator and oscillator register pipeline first. A time-shared datapath avoids replicating an entire oscillator's arithmetic and memory port 32 times. Waveform table lengths are powers of two; shifts and masks replace variable division on the sample path. The SWAP bug was an ordering/address problem: current oscillator HALT and partner RUN must be separate writes. Upper-page support is explicit and unlocked; default 64 KiB semantics are preserved.

Next read mb_doc_bridge. Translating PSG period into a DOC frequency and zone is not the same as replacing the PSG DAC with a recording. Coherent register publication, rest markers, envelopes, de-click ramps, tail ownership, and selective AY effect routing preserve musical intent. The built-in sample set is 5,632 bytes. External banks use larger SDRAM regions with staging and verification; 128 KiB is sample payload capacity, not a new physical oscillator count. The generated release is not separately recorded release PCM.

## 3. Budget memory and deadline separately

A 2,048-frame stereo PCM buffer costs 8 KiB and holds ~46.4 ms at 44.1 kHz; the 512-frame start threshold corresponds to ~11.6 ms. The replayer generates a block at a time. Larger FIFO or cache can absorb scheduling jitter but consumes scarce block SRAM or MCU SRAM. Excessively large blocking cache misses can defeat the benefit. Eight sample voices with four 2 KiB windows each consume 64 KiB for cache payload; a separate 16 KiB pattern cache uses one or two contiguous pages per pattern. Sample access is mostly spatially local, so bounded LRU is economical. Store full module payloads in SDRAM, not MCU heap. Validate bounds and stage data before exposing it to the replayer. When changing cache size, measure underruns and worst refill time, not just average throughput.

The speech hybrid follows the same principle: keep host-visible SSI protocol and A/R in hardware, run costly synthesis on the MCU, buffer the PCM. Source-rate reduction lowers compute and SPI demand. Silence suspension avoids wasting real-time budget while retaining timing/event state.

## 4. Storage and network concurrency

Use one filesystem owner and broker requests. This is not merely a convenience: image serving, MOD, directory scans, FTP and updates all touch the active FatFS backend. Avoid holding a shared SPI lock while waiting for a task that itself needs SPI. Keep buffers valid until asynchronous requests complete. Disk II has a track interface; HDD has an asynchronous 512-byte block interface. The 6502 polls rather than blocking until an MCU file operation completes.

SD acceleration uses FPGA-local 512-byte staging and verified bulk read. This is separate from the full-speed SDRAM MOD path which failed sentinel testing. Capability probing and CRC/readback support safe fallback. Mounting a disk image does not prove safe writeback; HDD is explicitly read-only until regression tests pass.

Uthernet's register front end and MCU raw-frame bridge are independent of the MCU's own lwIP services. FTP success doesn't prove Apple-side IP65. FTP and Telnet are plaintext, intended for a trusted LAN only.

## 5. Split virtual slots

For slot s=1..7: device space is C080+16*s through +15; I/O/ROM space is C000+256*s through +255. The high nibble of the packed byte is IOSEL, low nibble DEVSEL. F high means no IOSEL, 00 means neither. Examples: slot 4 packed 25 = Uthernet DEVSEL and MB IOSEL; slot 3 F8 = A2MEDIA only. Physical cards and internal IIgs ROM selections are not disabled by choosing Native/Empty: that means the FPGA does not claim that plane.

Map changes stage all eight bytes, verify, then publish at reconfigure and scan owners. Videx requires both planes in slot 3 and is inhibited by GS DIP. SSC, Disk II and HDD likewise require paired planes. A2MEDIA and Uthernet use DEVSEL only. Expansion ROM ownership is still per-card and must yield correctly at CFFF or other selection. Explicitly check native and physical conflicts. Do not enable Videx on IIe or IIgs in this revision.

## 6. Reliability and update boundaries

MCU and FPGA updates share staging flash, not the destination. MCU self-update must execute the critical code and transitive callees from TCM while XIP flash is unavailable. FPGA updater must stage all data in MCU flash before erasing/reloading gateware; SD is behind the FPGA. Verify stage CRC and target readback; CRC detects corruption, not malicious authenticity. A power loss during install can require PC recovery. Keep stage1 untouched. The current tested recovery path warm-restarts the MCU after FPGA reload rather than adopting upstream in-place service replay.

USB error recovery is SDK-specific. The lwIP allocation guard is scoped to task and recoverable allocation type. Do not blanket-ignore allocation errors. One persistent FTP worker bounds stack and heap use. Optional diagnostic trace RAM must not be confused with required operational underrun/error state.

## 7. FPGA capacity is physical

The failed A2 build used 99% CLS and had 13 unrouted nets after 949 seconds routing. Lean A2R1 eliminated the major passive capture hardware; final placement used 87% logic, 95% CLS, 85% BSRAM and completed routing in 45 seconds. The +0.059 ns worst setup slack is positive but tight. A runtime-disabled trace can still occupy physical fabric; compile-time generate removes it. Retain a diagnostic branch and test each new bitstream. SuperSprite is deliberately not elaborated.

## 8. What is proven, and what is not

December 6 IIe testing confirms concurrent MOD/128 KiB Enhanced MB, MCU FTP and Telnet, Disk II image boot. Earlier M7 and M4 hardware checkpoints cover updates and instrument loading. II+ Videx/relocated A2MEDIA, IIgs native display/mouse/DOC behavior on the new branch, Apple-side W5100, SSC and HDD writes require the appropriate remaining tests. Refer to the engineering history and pinned source docs, not legacy comments alone.

## Exercises for a hobbyist

1. Trace a Mockingboard register write from VIA through AY capture to DOC write scheduling. Identify which path runs in Original and which in Enhanced.
2. Compute FIFO time at different sample rates; explain why larger blocking SPI transfers can increase underruns.
3. Draw a timeline of one SDRAM request, ready pulse, CDC response, and consumer acknowledgement. Identify the bug if ready is sampled at half rate with no buffering.
4. Decode packed slot 25 at slot 4; calculate both ranges and explain why Native DOC conflicts on IIe.
5. Trace a 512-byte SD sector from FE token to buffer/CRC, and distinguish that path from sample cache reads.
6. Read the OTA critical functions. Identify the address range that becomes unavailable and why every called instruction must remain executable.

These are reading exercises, not instructions to modify working gateware.
