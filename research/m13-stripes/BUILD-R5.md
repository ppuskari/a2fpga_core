# R5 SRAM candidates · December 28, 2026

Gowin Education 1.9.11.03 on Linux, GW2AR-LV18QN88C8/I7, P1R2, fixed version string 20261228160000. All four images passed the repository timing checker with zero setup and hold violations and zero TNS. The FPGA reports carry the existing generic clock routing warnings for clk_d and spi_sclk_d. No constraints were relaxed. The default timing targets are 54, 108, 27 and 20 MHz in table order.

| Image | Logic MHz | SDRAM MHz | Pixel MHz | SPI MHz | Logic used | BSRAM |
|---|---:|---:|---:|---:|---:|---:|
| Standard | 56.069 | 116.660 | 43.815 | 77.000 | 19821/20736 | 45/46 |
| Left1 | 64.260 | 155.122 | 37.161 | 113.811 | 19909/20736 | 45/46 |
| Native320 | 54.149 | 120.644 | 39.896 | 103.533 | 19964/20736 | 45/46 |
| Native640 | 56.385 | 117.966 | 42.786 | 108.531 | 19765/20736 | 45/46 |

Standard, Left1 and Native320 used source 0cb5ae51fb342f37d94c8d96e70db95117eb3a88. Native640 used b025894b26cfaf73de08e905515d51d84d80d580 with overlapped reads. The matrix applies GS_LEFT_DELAY=1 to Left1 and GS_VIEW=320 or 640 to native profiles. All other parameters stay at default. Standard P0R0 was rejected with 84 setup violations. The earlier non-overlapped Native640 image passed timing but is excluded because of its lower modeled memory tolerance.

The full-frame test passed at a constant 18 client clocks to first data for Standard and Native320 and 10 for Native640. The first Native640 experiment missed line deadlines at eight clocks. An early-request version failed at 11 clocks in a shorter stress test. These are synthetic response models. A real board must still verify the clock crossings, frame alignment and audio coexistence.

Run GSLANG.SYSTEM from the separate test disk. The ProDOS file was read back through its sapling index and exercised with py65 and modeled soft switches. Checks covered both text banks, eight selections, bit 3, width, ALTCHAR, ruler movement, independent borders, register restoration and the QUIT call. [Test procedure and limitations](README-R5.md).

## SHA256

```
913b6927027ece4d496d5790f3cf0b962a98767e1204f2518782f408b8d8bf9f  R5-GSLANG.po
438f12026a5c2033d8e79f1c641c84a26262156530e16586effee2afae65c003  R5-Standard-P1R2.fs
f70febcfb5bec66b6800c75634be9e1ff91d94926bc452cc928d199741ec8946  R5-Left1-P1R2.fs
c9a3e85f7a4fd93b7507a32874d2240cc9c50f2e66e66009451500dc36cf6893  R5-Native320-P1R2.fs
e04d359be098a7326b617897f67f62e8f13cf3155009742d475176ca064e1a1a  R5-Native640-P1R2.fs
```
