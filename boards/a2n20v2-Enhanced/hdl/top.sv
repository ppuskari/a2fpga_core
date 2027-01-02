//
// Top module for Tang Nano 20K and A2N20v2 Apple II card
//
// This version uses the Tang Nano 20K SDRAM for extended functionality
//
// (c) 2023,2024 Ed Anuff <ed@a2fpga.com> 
//
// Permission to use, copy, modify, and/or distribute this software for any
// purpose with or without fee is hereby granted, provided that the above
// copyright notice and this permission notice appear in all copies.
//
// THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
// WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
// MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
// ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
// WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
// ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
// OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
//

// Feature selection via defines. The on-FPGA PicoSoC soft core and its Disk II
// RAMDISK have been removed; the coprocessor is the external BL616 MCU.

`define ENSONIQ
`define BL616_SPI

// DUAL_RATE_SDRAM: run the SDRAM controller at 108 MHz (GS-style split clock,
// PLL 27->108 + CLKDIV2 for the 54 MHz logic clock, mem_port_cdc on every
// port). Prerequisite for the beam-accurate framebuffer. Leave undefined for
// the shipping single 54 MHz domain; the a2n20v2_enhanced_dualrate.gprj
// project defines it via top_dualrate.sv and uses the matching .sdc.
//`define DUAL_RATE_SDRAM

// VIDEO_FRAMEBUFFER: render Apple/SHR video in Apple II native timing
// (scan_timer) into an SDRAM framebuffer read out at HDMI rate — the GS
// board's beam-accurate architecture. Fetch jitter lands in the buffer,
// never on glass, and beam-racing software displays correctly. Requires
// DUAL_RATE_SDRAM; used by a2n20v2_enhanced_fb.gprj via top_fb.sv (whose
// file list also selects the f18a `_fb` VHDL variants).
//`define VIDEO_FRAMEBUFFER

`include "datetime.svh"

module top #(
    // R5 build profiles. 0 retains normal mixed-resolution 480p scaling.
    parameter int GS_VIEW = 0, // 320 or 640 for fixed one-to-one SHR tests
    parameter bit GS_LEFT_DELAY = 0, // shift only the SHR left edge down one row
    parameter int CLOCK_SPEED_HZ = 54_000_000,
    parameter int MEM_MHZ = CLOCK_SPEED_HZ / 1_000_000,

    // Development observers are optional; production leaves them out.
    parameter bit DEV_DIAGNOSTICS_ENABLE = 1'b0,
    // M11-A3.1: passive slot export using one small trace RAM.
    parameter bit PHASOR_SLOT_TRACE_ENABLE = 1'b0,
    parameter bit SCANLINES_ENABLE = 0,
    parameter bit APPLE_SPEAKER_ENABLE = 1,

    parameter bit SUPERSPRITE_ENABLE = 0,
    parameter bit [7:0] SUPERSPRITE_ID = 1,
    parameter bit SUPERSPRITE_FORCE_VDP_OVERLAY = 0,

    // P3 HARDWARE DIAGNOSTIC BUILD: MB-DOC mode defaults ON deliberately.
    // This branch MUST NOT be used as the native Apple IIgs sound baseline.
    // The original P3 branch is preserved separately with MB-DOC default OFF.
    // Verify synthesis properties; an explicit Gowin top override to 0
    // would still disable this parameter (remove such an override).
    parameter bit AUDIO_MODE_MB_DOC = 1'b1,
    // SynthLAB C3 sustain pitch experiment: 2=original, 1=+1 octave,
    // 0=+2 octaves. Defaults to 0 after the asdfghjk A440 sweep.
    parameter logic [2:0] MB_DOC_SUSTAIN_RES = 3'd0,
    // P4: seven real SynthLAB sustain zones and AY-specific articulation.
    parameter bit MB_DOC_MULTISAMPLE_ENABLE = 1'b1,
    // Gain calibration A1: attenuate only Enhanced DOC music ahead of
    // speech summation and the legacy 8x HDMI gain. 0 restores prior gain.
    parameter integer MB_DOC_MUSIC_ATTENUATION_SHIFT = 2,
    parameter bit MB_HYBRID_VOICE_ENABLE = 1'b1,
    parameter logic [5:0] MB_HYBRID_FORCE_AY_MASK = 6'b0,
    // Independent AY effects gain before the existing 8x HDMI stage.
    parameter integer MB_HYBRID_FX_ATTENUATION_SHIFT = 2,
    parameter bit MB_DOC_PIANO_ARTICULATION_ENABLE = 1'b1,
    parameter bit MB_DOC_REST_MUTE_ENABLE = 1'b1,
    // M6.3 physical stable baseline: no whole-chip native AY FX mux.
    parameter bit MB_DOC_FX_AY_BYPASS_ENABLE = 1'b0,
    // M6.4 switchable per-voice piano volume ramp and quiet retrigger.
    parameter bit MB_DOC_DECLICK_ENABLE = 1'b1,
    // M6.4.1: publish coherent musical snapshots to the DOC scanner.
    // Native AY/FM writes, SSI263 and the HDL video path stay unchanged.
    parameter bit MB_DOC_COHERENT_PUBLISH_ENABLE = 1'b1,
    parameter bit MOCKINGBOARD_ENABLE = 0,
    // SSI speech can coexist with exclusive AY-to-DOC music ownership.
    parameter bit MOCKINGBOARD_SSI263_ENABLE = 1'b1,
    parameter integer MOCKINGBOARD_SSI263_VOICE_PROFILE = 1,
    // P8 independent chip is experimental and OFF by default.
    parameter bit MOCKINGBOARD_SSI263_FULL_CHIP_ENABLE = 1'b0,
    // P10 hybrid: compile out all P9 acoustic DSP and FIR. FPGA retains
    // the SSI CPU register, XCK and VIA A/R path; BL616 produces PCM.
    parameter bit MOCKINGBOARD_SSI263_HYBRID_ENABLE = 1'b1,
    // P6: speech-only output gain. 3/1 ~= +9.54dB in normal MB-DOC mode.
    // Music's existing HDMI gain/limiter remains unchanged.
    // P9 hardware-listening experiment: SSI263 full chip uses a separately
    // bounded signed path into the existing stereo mixer, no changes to
    // DOC piano or AY effects. Lowest nonzero gain = 1 (not P6's 3).
    // Set to 0 for exact music-isolation fallback without changing cores.
    parameter integer MB_SPEECH_GAIN_NUM = 1,
    parameter bit [7:0] MOCKINGBOARD_ID = 2,

    parameter bit SUPERSERIAL_ENABLE = 1,
    parameter bit SUPERSERIAL_IRQ_ENABLE = 1,
    parameter bit [7:0] SUPERSERIAL_ID = 3,

    parameter bit DISK_II_ENABLE = 1,
    parameter bit [7:0] DISK_II_ID = 4,

    parameter bit UTHERNET2_ENABLE = 1,
    parameter bit [7:0] UTHERNET2_ID = 5,

    parameter bit HDD_ENABLE = 1,
    parameter bit [7:0] HDD_ID = 6,

    // Videx VideoTerm 80-column card: framebuffer (_fb) builds only, and
    // only ever in slot 3 of an Apple ][+ (enforced in videx_card).
    parameter bit VIDEX_ENABLE = 1, // M8: exclusive slot-3 selection
    parameter bit [7:0] VIDEX_ID = 7,
    parameter bit [7:0] MEDIA_MAILBOX_ID = 8,

    parameter bit ENSONIQ_ENABLE = 1,
    parameter bit ENSONIQ_MONO_MIX = 0, // If true, mono mix is used instead of stereo

    parameter bit CLEAR_APPLE_VIDEO_RAM = 1,    // Clear video ram on startup
    parameter bit SHADOW_ALL_MEMORY = 0,        // Shadoow all memory in SDRAM, not just video ram
    parameter bit HDMI_SLEEP_ENABLE = 0,        // Sleep HDMI output on CPU stop
    parameter bit FORCE_DEBUG_OVERLAY = 0,      // Always show the debug overlay on the HDMI output
    parameter bit IRQ_OUT_ENABLE = 1,           // Allow driving IRQ to Apple bus
    parameter bit BUS_DATA_OUT_ENABLE = 1,      // Allow driving data to Apple bus

    // Video generation path:
    //   0 = legacy raster-locked apple_video + vgc (combinational on hdmi_x/y)
    //   1 = pixel_stream_if generators (apple_video_gen + vgc_gen) feeding
    //       direct_display, HDMI-locked but using the new interface
    parameter bit USE_PIXEL_STREAM = 1,
    // P9M Apple IIe speech build: drop unused IIgs Super Hi-Res VGC
    // generator and its extra auxiliary video RAM. Preserve the Apple IIe
    // text/lores/hires/80-column pixel generator and HDMI output.
    // Set to 0 to restore original Enhanced IIgs/SHR video capability.
    // P10 restores complete IIgs Super Hi-Res/VGC compatibility.
    parameter bit IIE_SPEECH_VIDEO_TRIM = 1'b0,

    // direct_display hsync cx offsets used to center each window in the 720px
    // visible area (apple = 560 wide, SHR = 640 wide). The apple value differs
    // from the plain a2n20v2 board because the main video read goes through
    // SDRAM (longer priming latency) here. Tune on hardware against a test
    // pattern until each image is centered.
    parameter [9:0] DD_APPLE_H_START = 58,  // was 66; recentered for PIXEL_START_TICK=20 fixed start
    parameter [9:0] DD_VGC_H_START   = 14

) (
    // fpga clocks
    input clk,

    // fpga buttons
    input s1,
    input s2,

    // A2 signals
    input a2_reset_n,
    input a2_phi1,
    input a2_7M,

    // A2Bridge signals
    output [2:0] a2_bridge_sel,
    output a2_bridge_bus_a_oe_n,
    output a2_bridge_bus_d_oe_n,
    output a2_bridge_rd_n,
    output a2_bridge_wr_n,
    inout [7:0] a2_bridge_d,

    // hdmi ports
    output tmds_clk_p,
    output tmds_clk_n,
    output [2:0] tmds_d_p,
    output [2:0] tmds_d_n,

    // leds
    output reg [4:0] led,

    output ws2812,

    // uart
    output uart_tx,
    input  uart_rx,

    // MicroSD
    output sd_clk,
    output sd_cmd,      // MOSI
    input  sd_dat0,     // MISO
    //output sd_dat1,   // 1
    //output sd_dat2,   // 1
    output sd_dat3,     // CS

    // BL616 SPI
    input  spi_cs_n,
    input  spi_sclk,
    input  spi_mosi,
    output spi_miso,

    // "Magic" port names that the gowin compiler connects to the on-chip SDRAM
    output        O_sdram_clk,
    output        O_sdram_cke,
    output        O_sdram_cs_n,   // chip select
    output        O_sdram_cas_n,  // columns address select
    output        O_sdram_ras_n,  // row address select
    output        O_sdram_wen_n,  // write enable
    inout  [31:0] IO_sdram_dq,    // 32 bit bidirectional data bus
    output [10:0] O_sdram_addr,   // 11 bit multiplexed address bus
    output [ 1:0] O_sdram_ba,     // two banks
    output [ 3:0] O_sdram_dqm     // 32/4

);

    wire rst_n = ~s1;

    // Clocks

    wire clk_logic_w;
    wire clk_logic_lock_w;
    wire clk_pixel_w;
    wire clk_hdmi_w;
    wire clk_hdmi_lock_w;
    wire hdmi_rst_n_w;
    wire a2_2M;

    wire clk_sdram_w;      // SDRAM controller clock (== clk_logic_w single-rate)
    wire clk_sdram_p_w;    // phase-shifted SDRAM output clock
    wire clk_pixel_pll_w;  // raw clkoutd from PLL

`ifdef DUAL_RATE_SDRAM
    // PLL - 108 MHz from 27 (split clock: SDRAM at 108, logic at 54)
    clk_logic_108 clk_logic_inst (
        .clkout(clk_sdram_w),  //output clkout (108 MHz)
        .lock(clk_logic_lock_w),  //output lock
        .clkoutp(clk_sdram_p_w),  //output clkoutp (108 MHz phase-shifted)
        .clkoutd(clk_pixel_pll_w),  //output clkoutd (27 MHz)
        .reset(~rst_n),  //input reset
        .clkin(clk)  //input clkin
    );

    // 108 MHz -> 54 MHz logic clock
    CLKDIV clkdiv2_inst(
        .CLKOUT(clk_logic_w),
        .HCLKIN(clk_sdram_w),
        .RESETN(rst_n),
        .CALIB(1'b0)
    );
    defparam clkdiv2_inst.DIV_MODE = "2";
    defparam clkdiv2_inst.GSREN = "false";
`else
    // PLL - 54hz from 27
    wire clk_logic_p_w;
    clk_logic clk_logic_inst (
        .clkout(clk_logic_w),  //output clkout
        .lock(clk_logic_lock_w),  //output lock
        .clkoutp(clk_logic_p_w),  //output clkoutp
        .clkoutd(clk_pixel_pll_w),  //output clkoutd
        .reset(~rst_n),  //input reset
        .clkin(clk)  //input clkin
    );

    assign clk_sdram_w = clk_logic_w;
    assign clk_sdram_p_w = clk_logic_p_w;
`endif

    // Force pixel clock onto global clock network via BUFG.
    // Pin 13 (spi_sclk) is a clock-capable pin whose routing conflicts with
    // clkoutd (PR1014), pushing it to generic routing. BUFG ensures the pixel
    // clock reaches the clk_hdmi PLL and all clock sinks reliably.
    BUFG pixel_bufg (
        .O(clk_pixel_w),
        .I(clk_pixel_pll_w)
    );

    // PLL - 135Mhz from 27
    clk_hdmi clk_hdmi_inst (
        .clkout(clk_hdmi_w),  //output clkout
        .lock(clk_hdmi_lock_w),  //output lock
        .reset(~clk_logic_lock_w),  //input reset
        .clkin(clk_pixel_w)  //input clkin
    );

    // Reset

    wire device_reset_n_w = rst_n & clk_logic_lock_w & clk_hdmi_lock_w;

    /*
    wire a2_reset_n_w;
    cdc cdc_a2reset (
        .clk(clk_logic_w),
        .i(a2_reset_n),
        .o(a2_reset_n_w),
        .o_n(),
        .o_posedge(),
        .o_negedge()
    );
    */

    wire a2_reset_cdc_w;
    cdc_fifo #(
        .WIDTH(1)
    ) cdc_a2reset (
        .clk(clk_logic_w),
        .i(a2_reset_n),
        .o(a2_reset_cdc_w)
    );

    wire system_reset_n_w = device_reset_n_w & a2_reset_cdc_w;

    // SDRAM Controller signals
    wire sdram_init_complete;

`ifdef DUAL_RATE_SDRAM
    localparam int MEM_CLOCK_MHZ = 108;
`else
    localparam int MEM_CLOCK_MHZ = MEM_MHZ;
`endif

    // SDRAM ports, lower number is higher priority
`ifdef VIDEO_FRAMEBUFFER
    // Framebuffer config (requires ENSONIQ + BL616_SPI). sdram_ports'
    // arbitration cone fails 108 MHz above 7 ports, so the three storage
    // clients (MCU XFER, Disk II window, HDD window) share one port through
    // mem_port_arb.
    // The DOC has the hardest real-time deadline in the system (missed
    // oscillator fetches are audible pops), so it sits directly behind the
    // framebuffer ports. Video reads and CPU writes are latency-tolerant
    // here: the framebuffer absorbs late line priming (active-keyed writer)
    // and the shadow write path queues through a FIFO.
    localparam FB_READ_PORT      = 0;   // framebuffer line reads (display)
    localparam FB_WRITE_PORT     = 1;   // framebuffer pixel writes
    localparam DOC_MEM_PORT      = 2;
    localparam GLU_MEM_PORT      = 3;
    localparam VIDEO_MEM_PORT    = 4;   // shadow reads (apple_video_gen + VGC via arbiter)
    localparam MAIN_MEM_PORT     = 5;   // CPU shadow/aux writes
    localparam STORAGE_MEM_PORT  = 6;   // MCU + Disk II + HDD via mem_port_arb
    localparam NUM_PORTS         = 7;
`else
    localparam VIDEO_MEM_PORT = 0;
    localparam MAIN_MEM_PORT = 1;
    `ifdef ENSONIQ
    localparam GLU_MEM_PORT = 3;
    localparam DOC_MEM_PORT = 2;
        `ifdef BL616_SPI
    localparam MCU_MEM_PORT = 4;
    localparam DISK_MEM_PORT = 5;   // Disk II track-on-demand window (read)
    localparam HDD_MEM_PORT = 6;    // ProDOS HDD block window (read/write)
    localparam NUM_PORTS = 7;
        `else
    localparam NUM_PORTS = 4;
        `endif
    `else
        `ifdef BL616_SPI
    localparam MCU_MEM_PORT = 2;
    localparam NUM_PORTS = 3;
        `else
    localparam NUM_PORTS = 2;
        `endif
    `endif
`endif

    localparam PORT_ADDR_WIDTH = 21;
    localparam DATA_WIDTH = 32;
    localparam DQM_WIDTH = 4;
    localparam PORT_OUTPUT_WIDTH = 32;

    // SDRAM memory map — word address offsets (32-bit word addressing)
    // Applied per-port inside sdram_ports via PORT_BASE_ADDR parameter.
    // NOTE: the video/main shadow port address is {bank, a2_addr[15:1]}.
    // Bank 0 = Apple shadow (words 0x0000-0x7FFF); bank 1 = the MCU's
    // private display space (words 0x8000-0xFFFF; OSD text page at word
    // 0x8200 = byte 0x20800, see firmware fpga_screen.c). Do NOT allocate
    // SDRAM regions in words 0x8000-0xFFFF.
    localparam [PORT_ADDR_WIDTH-1:0] SHADOW_WORD_BASE  = 21'h000000;  // 0MB
`ifdef ENSONIQ
    localparam [PORT_ADDR_WIDTH-1:0] ENSONIQ_WORD_BASE = 21'h010000;  // byte $040000
`endif
    // Native DOC $040000-$05FFFF; external instrument A/B at
    // $080000-$09FFFF / $0A0000-$0BFFFF (byte addresses).
    // Disk II track windows: 2 drives x 8KB, one resident track each. Lives in
    // free SDRAM at byte 0x200000 (word 0x080000). The MCU streams a track here
    // via XFER SPACE 1; drive d's window is byte 0x200000 + d*0x2000.
    localparam [PORT_ADDR_WIDTH-1:0] DISK_WORD_BASE    = 21'h080000;  // byte 0x200000
    // ProDOS HDD block windows: 2 units x 512 bytes, one block each, right
    // after the Disk II track windows. The MCU streams a block here via XFER
    // SPACE 1; unit u's window is byte 0x204000 + u*0x200.
    localparam [PORT_ADDR_WIDTH-1:0] HDD_WORD_BASE     = 21'h081000;  // byte 0x204000
    // Framebuffer pixel storage (VIDEO_FRAMEBUFFER config): 1.5MB in, well
    // above every other region.
    localparam [PORT_ADDR_WIDTH-1:0] FB_WORD_BASE      = 21'h1C0000;  // byte 0x700000

    // Signals for the multiple ports (client side, 54 MHz logic domain)
    mem_port_if #(
        .PORT_ADDR_WIDTH(PORT_ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .DQM_WIDTH(DQM_WIDTH),
        .PORT_OUTPUT_WIDTH(PORT_OUTPUT_WIDTH)
    ) mem_ports[NUM_PORTS-1:0]();

`ifdef DUAL_RATE_SDRAM
    // SDRAM-side port interfaces (108 MHz domain)
    mem_port_if #(
        .PORT_ADDR_WIDTH(PORT_ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .DQM_WIDTH(DQM_WIDTH),
        .PORT_OUTPUT_WIDTH(PORT_OUTPUT_WIDTH)
    ) mem_ports_sdram[NUM_PORTS-1:0]();

    wire sdram_init_complete_raw;  // from sdram_ports (108 MHz domain)
`endif

    sdram_ports #(
        .CLOCK_SPEED_MHZ(MEM_CLOCK_MHZ),
        .NUM_PORTS(NUM_PORTS),
        .PORT_ADDR_WIDTH(PORT_ADDR_WIDTH),
        .PORT_OUTPUT_WIDTH(PORT_OUTPUT_WIDTH),
`ifdef VIDEO_FRAMEBUFFER
        .PORT_BASE_ADDR('{FB_WORD_BASE, FB_WORD_BASE,
                          ENSONIQ_WORD_BASE, ENSONIQ_WORD_BASE,
                          SHADOW_WORD_BASE, SHADOW_WORD_BASE,
                          SHADOW_WORD_BASE}),
`elsif ENSONIQ
    `ifdef BL616_SPI
        .PORT_BASE_ADDR('{SHADOW_WORD_BASE, SHADOW_WORD_BASE,
                          ENSONIQ_WORD_BASE, ENSONIQ_WORD_BASE,
                          SHADOW_WORD_BASE, DISK_WORD_BASE,
                          HDD_WORD_BASE}),
    `else
        .PORT_BASE_ADDR('{SHADOW_WORD_BASE, SHADOW_WORD_BASE,
                          ENSONIQ_WORD_BASE, ENSONIQ_WORD_BASE}),
    `endif
`else
    `ifdef BL616_SPI
        .PORT_BASE_ADDR('{SHADOW_WORD_BASE, SHADOW_WORD_BASE,
                          SHADOW_WORD_BASE}),
    `else
        .PORT_BASE_ADDR('{SHADOW_WORD_BASE, SHADOW_WORD_BASE}),
    `endif
`endif
        .CAS_LATENCY(2),
        .SETTING_REFRESH_TIMER_NANO_SEC(15000),
        .SETTING_T_WR_MIN_WRITE_AUTO_PRECHARGE_RECOVERY_NANO_SEC(16),
`ifdef DUAL_RATE_SDRAM
        .SETTING_USE_FAST_INPUT_REGISTER(1),
        .BURST_LENGTH(2),
        .READ_BURST_LENGTH(8),
`else
        .BURST_LENGTH(1),
`endif
        .PORT_BURST_LENGTH(1),
        .DATA_WIDTH(DATA_WIDTH),
        .ROW_WIDTH(11),
        .COL_WIDTH(8),
        .PRECHARGE_BIT(10),
        .DQM_WIDTH(DQM_WIDTH)
    ) sdram_ports (
        .clk(clk_sdram_w),
        .sdram_clk(clk_sdram_p_w),
        .reset(!device_reset_n_w),
`ifdef DUAL_RATE_SDRAM
        .init_complete(sdram_init_complete_raw),

        .ports(mem_ports_sdram),
`else
        .init_complete(sdram_init_complete),

        .ports(mem_ports),
`endif

        .SDRAM_DQ(IO_sdram_dq),
        .SDRAM_A(O_sdram_addr),
        .SDRAM_DQM(O_sdram_dqm),
        .SDRAM_BA(O_sdram_ba),
        .SDRAM_nCS(O_sdram_cs_n),
        .SDRAM_nWE(O_sdram_wen_n),
        .SDRAM_nRAS(O_sdram_ras_n),
        .SDRAM_nCAS(O_sdram_cas_n),
        .SDRAM_CKE(O_sdram_cke),
        .SDRAM_CLK(O_sdram_clk)
    );

`ifdef DUAL_RATE_SDRAM
    // CDC wrappers: 54 MHz clients <-> 108 MHz SDRAM
    generate
        for (genvar mem_cdc_i = 0; mem_cdc_i < NUM_PORTS; mem_cdc_i++) begin : mem_cdc
            mem_port_cdc #(
                .PORT_ADDR_WIDTH(PORT_ADDR_WIDTH),
                .DATA_WIDTH(DATA_WIDTH),
                .DQM_WIDTH(DQM_WIDTH),
                .PORT_OUTPUT_WIDTH(PORT_OUTPUT_WIDTH)
            ) cdc_inst (
                .clk_client(clk_logic_w),   // 54 MHz
                .clk_sdram(clk_sdram_w),    // 108 MHz
                .rst_n(device_reset_n_w),
                .client(mem_ports[mem_cdc_i]),
                .sdram(mem_ports_sdram[mem_cdc_i])
            );
        end
    endgenerate

    // Sync sdram_init_complete from 108 MHz -> 54 MHz (2FF synchronizer)
    reg sdram_init_sync1, sdram_init_sync2;
    always @(posedge clk_logic_w or negedge device_reset_n_w) begin
        if (!device_reset_n_w) begin
            {sdram_init_sync1, sdram_init_sync2} <= 2'b0;
        end else begin
            sdram_init_sync1 <= sdram_init_complete_raw;
            sdram_init_sync2 <= sdram_init_sync1;
        end
    end
    assign sdram_init_complete = sdram_init_sync2;
`endif

    // Interface to Apple II

    // data and address latches on input

    a2bus_if a2bus_if ();

    a2bus_control_if a2bus_control_if();

    wire sleep_w;
    wire data_in_strobe_w;

    wire irq_n_w;

    wire inh_n_w;

    wire data_out_en_w;
    wire [7:0] data_out_w;

    wire [7:0] a2_bridge_d_buf_w;
    wire [7:0] a2_bridge_d_o_w;
    wire a2_bridge_d_oe_w;

    wire [3:0] dip_switches_n_w;
    wire sw_scanlines_w = !dip_switches_n_w[0];
    wire sw_apple_speaker_w = !dip_switches_n_w[1];
    wire sw_slot_7_w = !dip_switches_n_w[2];
    wire sw_gs_w = !dip_switches_n_w[3];

    IOBUF a2_bridge_d_iobuf[7:0] (
        .O  (a2_bridge_d_buf_w),
        .IO (a2_bridge_d),
        .I  (a2_bridge_d_o_w),
        .OEN(!a2_bridge_d_oe_w)
    );

    apple_bus #(
        .CLOCK_SPEED_HZ(CLOCK_SPEED_HZ),
        .BUS_DATA_OUT_ENABLE(BUS_DATA_OUT_ENABLE),
        .PREQUALIFY_GS_ADDR(1),
        .IRQ_OUT_ENABLE(IRQ_OUT_ENABLE)
    ) apple_bus (
        .clk_logic_i(clk_logic_w),
        .clk_pixel_i(clk_pixel_w),
        .system_reset_n_i(system_reset_n_w),
        .device_reset_n_i(device_reset_n_w),
        .a2_phi1_i(a2_phi1),
        .a2_q3_i(1'b0),
        .a2_7M_i(a2_7M),

        .a2bus_if(a2bus_if),
        .a2bus_control_if(a2bus_control_if),

        .a2_bridge_sel_o(a2_bridge_sel),
        .a2_bridge_bus_a_oe_n_o(a2_bridge_bus_a_oe_n),
        .a2_bridge_bus_d_oe_n_o(a2_bridge_bus_d_oe_n),
        .a2_bridge_rd_n_o(a2_bridge_rd_n),
        .a2_bridge_wr_n_o(a2_bridge_wr_n),
        .a2_bridge_d_i(a2_bridge_d_buf_w),
        .a2_bridge_d_o(a2_bridge_d_o_w),
        .a2_bridge_d_oe_o(a2_bridge_d_oe_w),

        .data_out_en_i(data_out_en_w),
        .data_out_i(data_out_w),

        .irq_n_i(irq_n_w),
        .inh_n_i(inh_n_w),

        .dip_switches_n_o(dip_switches_n_w),

        .sleep_o(sleep_w)
    );

    // Memory

    a2mem_if a2mem_if();

    wire [15:0] video_address_w;
    wire video_bank_w;
    wire video_rd_w;
    wire [31:0] video_data_w;
    wire video_ready_w;

    wire vgc_active_w;
    wire [12:0] vgc_address_w;
    wire vgc_rd_w;
    wire [31:0] vgc_data_w;
    wire vgc_ready_w;
    wire [7:0] wq_drops_w;      // shadow write-queue drops (diagnostics)
    wire [7:0] aux_wr_cnt_w;    // captured aux/SHR writes (diagnostics)
    wire [7:0] m2b0_wr_cnt_w;   // captured m2b0 writes (diagnostics)

    apple_memory_sdram #(
        .VGC_MEMORY(IIE_SPEECH_VIDEO_TRIM ? 0 : 1),
        .SHADOW_ALL_MEMORY(SHADOW_ALL_MEMORY),
`ifdef DUAL_RATE_SDRAM
        .VGC_IN_SDRAM(1)
`else
        .VGC_IN_SDRAM(0)
`endif
    ) apple_memory (
        .a2bus_if(a2bus_if),
        .a2mem_if(a2mem_if),

        .main_mem_if(mem_ports[MAIN_MEM_PORT]),
        .video_mem_if(mem_ports[VIDEO_MEM_PORT]),

        .video_address_i(video_address_w),
        .video_bank_i(video_bank_w),
        .video_rd_i(video_rd_w),
        .video_data_o(video_data_w),
        .video_ready_o(video_ready_w),

        .vgc_active_i(vgc_active_w),
        .vgc_address_i(vgc_address_w),
        .vgc_rd_i(vgc_rd_w),
        .vgc_data_o(vgc_data_w),
        .vgc_ready_o(vgc_ready_w),
        .wq_drops_o(wq_drops_w),
        .aux_wr_cnt_o(aux_wr_cnt_w),
        .m2b0_wr_cnt_o(m2b0_wr_cnt_w)
    );

    // Slots

    slot_if slot_if();
    slotmaker_config_if slotmaker_config_if();

    // Place mode bus outside the BL616 conditional so its width remains
    // defined even in a no-MCU diagnostic build.
    wire [1:0] mcu_audio_mode_w;
    wire [1:0] mcu_instrument_bank_w;
    wire mcu_instrument_a2_w;
    wire [1:0] mcu_instrument_profile_w;
    wire [3:0] instrument_zone_w;
    wire [63:0] instrument_desc_w;
    wire [159:0] mb_retrigger_counts_w;
    wire [1:0] mb_retrigger_status_w;
    wire mb_retrigger_clear_w;
    wire mb_trace_valid_w, mb_trace_collision_w;
    wire [47:0] mb_trace_data_w;
    wire [1:0] mb_trace_mode_w;
    wire [1:0] audio_active_route_w;

    // MCU software MOD renderer: stereo PCM, SPI SPACE 6 -> HDMI ONLY.
    // Native IIgs and MB Ensoniq DOC paths are untouched by this stream.
    wire pcm_spi_wr_w, pcm_spi_rd_w, pcm_spi_rd_valid_w;
    wire [23:0] pcm_spi_wr_addr_w, pcm_spi_rd_addr_w;
    wire [7:0] pcm_spi_wr_data_w, pcm_spi_rd_data_w;
    // A7 capture owns only high nibble 9 of SPACE6; receiver remains unchanged.
    wire capture_pcm_wr_w, capture_pcm_rd_w, capture_pcm_valid_w, playback_pcm_valid_w;
    wire [7:0] capture_pcm_data_w, playback_pcm_data_w;
    assign capture_pcm_wr_w = pcm_spi_wr_w && pcm_spi_wr_addr_w[23:20]==4'h9;
    assign capture_pcm_rd_w = pcm_spi_rd_w && pcm_spi_rd_addr_w[23:20]==4'h9;
    // A7R5-VDIAG owns SPACE6 high nibble A only on framebuffer builds.
    wire video_diag_wr_w, video_diag_rd_w, video_diag_valid_w;
    wire [7:0] video_diag_data_w;
`ifdef VIDEO_FRAMEBUFFER
    assign video_diag_wr_w = pcm_spi_wr_w && pcm_spi_wr_addr_w[23:20]==4'ha;
    assign video_diag_rd_w = pcm_spi_rd_w && pcm_spi_rd_addr_w[23:20]==4'ha;
`else
    assign video_diag_wr_w = 1'b0;
    assign video_diag_rd_w = 1'b0;
    assign video_diag_valid_w = 1'b0;
    assign video_diag_data_w = 8'd0;
`endif
    assign pcm_spi_rd_valid_w = video_diag_valid_w | capture_pcm_valid_w | playback_pcm_valid_w;
    assign pcm_spi_rd_data_w = video_diag_valid_w ? video_diag_data_w :
        capture_pcm_valid_w ? capture_pcm_data_w : playback_pcm_data_w;
    wire signed [15:0] pcm_audio_l_w, pcm_audio_r_w;
    wire [15:0] pcm_audio_l_pixel_w, pcm_audio_r_pixel_w;
    wire [15:0] hdmi_meter_peak_l_w, hdmi_meter_peak_r_w;
    wire [7:0] hdmi_meter_clip_history_w;
    wire hdmi_meter_valid_w;

    // ROMless relocatable Media Mailbox, selected explicitly in slotmaker.
    // It is independent of the current audio personality.
    wire media_spi_wr_w,media_spi_rd_w,media_spi_rd_valid_w;
    wire [23:0] media_spi_wr_addr_w,media_spi_rd_addr_w;
    wire [7:0] media_spi_wr_data_w,media_spi_rd_data_w;
    wire media_apple_rd_w;
    wire [7:0] media_apple_data_w;

    slotmaker #(.SPLIT_MAP(1'b1)) slotmaker (
        .a2bus_if(a2bus_if),
        .a2mem_if(a2mem_if),

        .cfg_if(slotmaker_config_if),

        .slot_if(slot_if)
    );


`ifdef BL616_SPI

    // -------------------------------------------------------
    // BL616 SPI Controller (replaces PicoSOC)
    // -------------------------------------------------------

    wire standalone_w;   // from bl616_spi_connector: no BL616 detected

    // CardROM excised: when active it overlaid the Apple $F8xx monitor ROM
    // region (driving the data bus and asserting /INH). That collided with an
    // Apple Language Card's own F8 ROM — both drove $F800-$FFFF at the reset
    // vector / DOS cold-start, corrupting the fetch and hanging the machine
    // (deterministic; a pure-RAM language card had no F8 ROM so was immune).
    // The mechanism also never worked on the IIgs. Removed entirely rather
    // than parameter-disabled so no stale/optimized-away logic can linger.
    // /INH is left permanently released (open-drain high via the bridge).
    assign inh_n_w = 1'b1;

    video_control_if video_control_if();
    f18a_gpu_if f18a_gpu_if();
    assign f18a_gpu_if.running = 1'b0;
    assign f18a_gpu_if.pause_ack = 1'b1;
    assign f18a_gpu_if.vwe = 1'b0;
    assign f18a_gpu_if.vaddr = 14'b0;
    assign f18a_gpu_if.vdout = 8'b0;
    assign f18a_gpu_if.pwe = 1'b0;
    assign f18a_gpu_if.paddr = 6'b0;
    assign f18a_gpu_if.pdout = 12'b0;
    assign f18a_gpu_if.rwe = 1'b0;
    assign f18a_gpu_if.raddr = 13'b0;
    assign f18a_gpu_if.gstatus = 7'b0;

`ifdef VIDEO_FRAMEBUFFER
    // Storage clients (MCU XFER, Disk II window, HDD window) share one
    // controller port — see the port map note. MCU first (it streams whole
    // tracks/blocks and the others wait on its acks anyway).
    mem_port_if #(
        .PORT_ADDR_WIDTH(PORT_ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .DQM_WIDTH(DQM_WIDTH),
        .PORT_OUTPUT_WIDTH(PORT_OUTPUT_WIDTH)
    ) storage_ports[2:0] ();

    mem_port_arb #(
        .NUM_CLIENTS(3),
        .PORT_ADDR_WIDTH(PORT_ADDR_WIDTH),
        .DATA_WIDTH(DATA_WIDTH),
        .DQM_WIDTH(DQM_WIDTH),
        .PORT_OUTPUT_WIDTH(PORT_OUTPUT_WIDTH),
        // Replaces the PORT_BASE_ADDR each client's dedicated port had
        .CLIENT_BASE_ADDR('{SHADOW_WORD_BASE, DISK_WORD_BASE, HDD_WORD_BASE})
    ) storage_arb (
        .clk_i(clk_logic_w),
        .rst_n_i(device_reset_n_w),
        .clients(storage_ports),
        .controller(mem_ports[STORAGE_MEM_PORT])
    );
`endif

    drive_volume_if volumes[2]();

    // Declare cross-module signals before their first use; avoid implicit scalar nets.
    wire [7:0] ssc_ctl_w;
    wire clk_audio_w;
    wire pcm_sample_tick_w;

    wire [7:0] diskii_d_w;
    wire diskii_rd;

    // Disk II controller (track-on-demand). drive_ii drives the drive side of
    // volumes[] (lba/blk_cnt/rd) on a seek; the BL616 (bl616_spi_connector
    // volume regs 0x40-0x5F) streams the requested track into the
    // DISK_MEM_PORT SDRAM window via XFER SPACE 1, then pulses ack.
    DiskII #(
        .ENABLE(DISK_II_ENABLE),
        .ID(DISK_II_ID)
    ) diskii (
        .a2bus_if(a2bus_if),
        .slot_if(slot_if),
        .data_o(diskii_d_w),
        .rd_en_o(diskii_rd),
`ifdef VIDEO_FRAMEBUFFER
        .ram_disk_if(storage_ports[1]),
`else
        .ram_disk_if(mem_ports[DISK_MEM_PORT]),
`endif
        .volumes(volumes)
    );

    drive_volume_if hdd_volumes[2]();

    wire [7:0] hdd_d_w;
    wire hdd_rd;

    // ProDOS hard disk (block device). The card requests one 512-byte block
    // at a time over hdd_volumes[] (compact BL616 regs 0x26-0x2D); the BL616
    // serves it from a .hdv/.po image into the HDD_MEM_PORT SDRAM window via
    // XFER SPACE 1, then pulses ack and the card streams it to the 6502
    // through its sector buffer.
    HDD #(
        .ENABLE(HDD_ENABLE),
        .ID(HDD_ID)
    ) hdd (
        .a2bus_if(a2bus_if),
        .slot_if(slot_if),
        .data_o(hdd_d_w),
        .rd_en_o(hdd_rd),
`ifdef VIDEO_FRAMEBUFFER
        .ram_hdd_if(storage_ports[2]),
`else
        .ram_hdd_if(mem_ports[HDD_MEM_PORT]),
`endif
        .volumes(hdd_volumes)
    );

    // Bus event FIFO
    wire        fifo_empty_w;
    wire        fifo_full_w;
    wire [8:0]  fifo_count_w;
    wire [31:0] fifo_rdata_w;
    wire        fifo_pop_w;
    wire [2:0]  capture_mode_w;
    wire        capture_enable_w;
    wire        trig_enable_w;
    wire [15:0] trig_addr_w;
    wire [15:0] trig_mask_w;
    wire        trig_matched_w;
    wire        oneshot_w;

    generate if (DEV_DIAGNOSTICS_ENABLE) begin : gen_bus_capture
    a2bus_event_fifo #(
        .ENABLE(1'b1)
    ) a2bus_event_fifo (
        .a2bus_if(a2bus_if),
        .fifo_empty(fifo_empty_w),
        .fifo_full(fifo_full_w),
        .fifo_count(fifo_count_w),
        .fifo_rdata(fifo_rdata_w),
        .fifo_pop(fifo_pop_w),
        .capture_enable(capture_enable_w),
        .capture_mode(capture_mode_w),
        .trig_enable(trig_enable_w),
        .trig_addr(trig_addr_w),
        .trig_mask(trig_mask_w),
        .trig_matched(trig_matched_w),
        .oneshot(oneshot_w)
    );
    end else begin : gen_no_bus_capture
        assign fifo_empty_w = 1'b1;
        assign fifo_full_w = 1'b0;
        assign fifo_count_w = 9'd0;
        assign fifo_rdata_w = 32'd0;
        assign trig_matched_w = 1'b0;
    end endgenerate

    // BL616 SPI connector -- drives LED and WS2812 internally
    wire [4:0] mcu_led_w;
    wire       mcu_ws2812_w;
    wire       mcu_ready_w;
    wire       mcu_access_stb_w;  // any MCU SPI transaction (liveness watchdog feed)
    wire [39:0] mcu_scratch_w;   // 5 MCU scratch regs {s4,s3,s2,s1,s0} for debug overlay

    // Uthernet2 (W5100) backing-store host link (SPI SPACE 3 <-> card port B)
    wire        u2_host_wr_w;
    wire [15:0] u2_host_addr_w;
    wire [7:0]  u2_host_wdata_w;
    wire [7:0]  u2_host_rdata_w;   // driven by the card
    wire [3:0]  u2_cmd_pending_w;  // driven by the card
    wire [3:0]  u2_cmd_clr_w;
    wire [15:0] u2_dbg_wr_count_w; // DEBUG: port-B write instrumentation (card -> connector)
    wire [15:0] u2_dbg_last_addr_w;
    wire [7:0]  u2_dbg_last_wdata_w;
    // Dedicated P10 SPI XFER spaces 4/5 from BL616 connector.
    wire hybrid_spi_wr_w,hybrid_spi_rd_w,hybrid_spi_rd_valid_w;
    wire [2:0] hybrid_spi_wr_space_w,hybrid_spi_rd_space_w;
    wire [23:0] hybrid_spi_wr_addr_w,hybrid_spi_rd_addr_w;
    wire [7:0] hybrid_spi_wr_data_w,hybrid_spi_rd_data_w;

    wire stream_lease_w,stream_drained_w;
    wire [22:0] stream_base_w,stream_size_w;
    bl616_spi_connector #(
        .USE_CRC(0),
        .DEV_DIAGNOSTICS_ENABLE(DEV_DIAGNOSTICS_ENABLE),
        .PHASOR_SLOT_TRACE_ENABLE(PHASOR_SLOT_TRACE_ENABLE),
        .CLOCK_SPEED_HZ(CLOCK_SPEED_HZ),
        .VERSION_STR(`BUILD_DATETIME)
    ) bl616_spi (
        .ssc_ctl_i(ssc_ctl_w),
        .sample_tick_i(pcm_sample_tick_w),
        .stream_lease_o(stream_lease_w),.stream_drained_i(stream_drained_w),
        .stream_base_o(stream_base_w),.stream_size_o(stream_size_w),
        .clk(clk_logic_w),
        .rst_n(device_reset_n_w),
        .spi_cs_n(spi_cs_n),
        .spi_sclk(spi_sclk),
        .spi_mosi(spi_mosi),
        .spi_miso(spi_miso),
        .a2bus_if(a2bus_if),
        .a2mem_if(a2mem_if),
        .a2bus_control_if(a2bus_control_if),
        .video_control_if(video_control_if),
        .slotmaker_config_if(slotmaker_config_if),
        .volumes(volumes),
        .hdd_volumes(hdd_volumes),
`ifdef VIDEO_FRAMEBUFFER
        .mem_if(storage_ports[0]),
`else
        .mem_if(mem_ports[MCU_MEM_PORT]),
`endif
        .sdram_init_complete_i(sdram_init_complete),
        .mcu_ready_o(mcu_ready_w),
        .standalone_o(standalone_w),
        .mcu_access_stb_o(mcu_access_stb_w),
        .scratch_o(mcu_scratch_w),
        .audio_mode_o(mcu_audio_mode_w),
        .instrument_bank_o(mcu_instrument_bank_w),
        .instrument_a2_o(mcu_instrument_a2_w),
        .instrument_profile_o(mcu_instrument_profile_w),
        .instrument_zone_i(instrument_zone_w),
        .instrument_desc_o(instrument_desc_w),
        .retrigger_counts_i(mb_retrigger_counts_w),
        .retrigger_status_i(mb_retrigger_status_w),
        .retrigger_clear_o(mb_retrigger_clear_w),
        .trace_valid_i(mb_trace_valid_w),
        .trace_collision_i(mb_trace_collision_w),
        .trace_data_i(mb_trace_data_w),
        .trace_mode_o(mb_trace_mode_w),
        .audio_active_route_i(audio_active_route_w),
        .cardrom_active_i(1'b0),        // CardROM excised
        .cardrom_release_o(),           // CardROM excised
        .button_i(s2),
        .led_o(mcu_led_w),
        .ws2812_o(mcu_ws2812_w),
        .sd_clk_o(sd_clk),
        .sd_cmd_o(sd_cmd),
        .sd_dat0_i(sd_dat0),
        .sd_dat3_o(sd_dat3),
        .fifo_empty(fifo_empty_w),
        .fifo_full(fifo_full_w),
        .fifo_count(fifo_count_w),
        .fifo_rdata(fifo_rdata_w),
        .fifo_pop(fifo_pop_w),
        .capture_mode_o(capture_mode_w),
        .capture_enable_o(capture_enable_w),
        .oneshot_o(oneshot_w),
        .trig_enable_o(trig_enable_w),
        .trig_addr_o(trig_addr_w),
        .trig_mask_o(trig_mask_w),
        .trig_matched_i(trig_matched_w),
        .w5100_host_wr(u2_host_wr_w),
        .w5100_host_addr(u2_host_addr_w),
        .w5100_host_wdata(u2_host_wdata_w),
        .w5100_host_rdata(u2_host_rdata_w),
        .w5100_cmd_pending(u2_cmd_pending_w),
        .w5100_cmd_clr(u2_cmd_clr_w),
        .w5100_dbg_wr_count(u2_dbg_wr_count_w),
        .w5100_dbg_last_addr(u2_dbg_last_addr_w),
        .w5100_dbg_last_wdata(u2_dbg_last_wdata_w),
        .ssi_spi_wr_o(hybrid_spi_wr_w),
        .ssi_spi_wr_space_o(hybrid_spi_wr_space_w),
        .ssi_spi_wr_addr_o(hybrid_spi_wr_addr_w),
        .ssi_spi_wr_data_o(hybrid_spi_wr_data_w),
        .ssi_spi_rd_o(hybrid_spi_rd_w),
        .ssi_spi_rd_space_o(hybrid_spi_rd_space_w),
        .ssi_spi_rd_addr_o(hybrid_spi_rd_addr_w),
        .ssi_spi_rd_valid_i(hybrid_spi_rd_valid_w),
        .ssi_spi_rd_data_i(hybrid_spi_rd_data_w),
        .pcm_spi_wr_o(pcm_spi_wr_w),
        .pcm_spi_wr_addr_o(pcm_spi_wr_addr_w),
        .pcm_spi_wr_data_o(pcm_spi_wr_data_w),
        .pcm_spi_rd_o(pcm_spi_rd_w),
        .pcm_spi_rd_addr_o(pcm_spi_rd_addr_w),
        .pcm_spi_rd_valid_i(pcm_spi_rd_valid_w),
        .pcm_spi_rd_data_i(pcm_spi_rd_data_w),
        .media_spi_wr_o(media_spi_wr_w),
        .media_spi_wr_addr_o(media_spi_wr_addr_w),
        .media_spi_wr_data_o(media_spi_wr_data_w),
        .media_spi_rd_o(media_spi_rd_w),
        .media_spi_rd_addr_o(media_spi_rd_addr_w),
        .media_spi_rd_valid_i(media_spi_rd_valid_w),
        .media_spi_rd_data_i(media_spi_rd_data_w)
    );

    // WS2812 status LED: FPGA-side MCU liveness watchdog + boot-progression
    // colors from the stage codes the firmware already writes to scratch reg
    // 0x07. Replaces the raw reg-0x69 bit (mcu_ws2812_w), which no firmware
    // ever wrote and which can't speak the WS2812 serial protocol anyway.
    // Blinking red = MCU silent >10 s (wedged update / dead app region) — the
    // user-visible failure signal that needs no DebugOverlay.
    wire [23:0] mcu_led_rgb_w;

    mcu_status_led #(
        .CLK_HZ(CLOCK_SPEED_HZ)
    ) mcu_status_led_inst (
        .clk(clk_logic_w),
        .rst_n(device_reset_n_w),
        .mcu_access_stb_i(mcu_access_stb_w),
        .standalone_i(standalone_w),
        .stage_i(mcu_scratch_w[7:0]),
        .rgb_o(mcu_led_rgb_w)
    );

    ws2812 #(
        .CLK_FRE(CLOCK_SPEED_HZ)
    ) ws2812_inst (
        .clk(clk_logic_w),
        .rgb(mcu_led_rgb_w),
        .WS2812(ws2812)
    );

`else

    // Stub out the external interfaces if not using PicoSOC or BL616

    assign slotmaker_config_if.slot = 3'b0;
    assign slotmaker_config_if.wr = 1'b0;
    assign slotmaker_config_if.card_i = 8'b0;
    assign slotmaker_config_if.reconfig = 1'b0;

    assign mcu_audio_mode_w = 2'd0; // legacy Enhanced personality without MCU
    assign mcu_instrument_bank_w = 2'd0;
    assign mcu_instrument_a2_w = 1'b0;
    assign mcu_instrument_profile_w = 2'd0;
    assign instrument_desc_w = 64'd0;
    assign mb_retrigger_clear_w = 1'b0;
    assign mb_trace_mode_w = 2'd0;
    assign pcm_spi_wr_w = 1'b0;
    assign pcm_spi_rd_w = 1'b0;
    assign pcm_spi_wr_addr_w = 24'b0;
    assign pcm_spi_rd_addr_w = 24'b0;
    assign pcm_spi_wr_data_w = 8'b0;
    assign media_spi_wr_w = 1'b0;
    assign media_spi_rd_w = 1'b0;
    assign media_spi_wr_addr_w = 24'b0;
    assign media_spi_rd_addr_w = 24'b0;
    assign media_spi_wr_data_w = 8'b0;

    // No BL616: Uthernet2 backing store has no host -- tie the link idle
    assign u2_host_wr_w    = 1'b0;
    assign u2_host_addr_w  = 16'b0;
    assign u2_host_wdata_w = 8'b0;
    assign u2_cmd_clr_w    = 4'b0;

    video_control_if video_control_if();
    assign video_control_if.enable = 1'b0;
    assign video_control_if.TEXT_MODE = 1'b0;
    assign video_control_if.MIXED_MODE = 1'b0;
    assign video_control_if.PAGE2 = 1'b0;
    assign video_control_if.HIRES_MODE = 1'b0;
    assign video_control_if.AN3 = 1'b0;
    assign video_control_if.STORE80 = 1'b0;
    assign video_control_if.COL80 = 1'b0;
    assign video_control_if.ALTCHAR = 1'b0;
    assign video_control_if.TEXT_COLOR = 4'b0;
    assign video_control_if.BACKGROUND_COLOR = 4'b0;
    assign video_control_if.BORDER_COLOR = 4'b0;
    assign video_control_if.MONOCHROME_MODE = 1'b0;
    assign video_control_if.MONOCHROME_DHIRES_MODE = 1'b0;
    assign video_control_if.SHRG_MODE = 1'b0;

    f18a_gpu_if f18a_gpu_if();
    assign f18a_gpu_if.running = 1'b0;
    assign f18a_gpu_if.pause_ack = 1'b1;
    assign f18a_gpu_if.vwe = 1'b0;
    assign f18a_gpu_if.vaddr = 14'b0;
    assign f18a_gpu_if.vdout = 8'b0;
    assign f18a_gpu_if.pwe = 1'b0;
    assign f18a_gpu_if.paddr = 6'b0;
    assign f18a_gpu_if.pdout = 12'b0;
    assign f18a_gpu_if.rwe = 1'b0;
    assign f18a_gpu_if.raddr = 13'b0;
    assign f18a_gpu_if.gstatus = 7'b0;

    wire [7:0] diskii_d_w = 8'b0;
    wire diskii_rd = 1'b0;

    wire [7:0] hdd_d_w = 8'b0;
    wire hdd_rd = 1'b0;

    assign a2bus_control_if.ready = 1'b1;

    assign inh_n_w = 1'b1;   // CardROM excised


    assign spi_miso = 1'b1;
    assign ws2812 = 1'b0;
    assign sd_clk  = 1'b0;
    assign sd_cmd  = 1'b1;
    assign sd_dat3 = 1'b1;

`endif


    // AUDIOCFG A3: one owner per DOC oscillator/RAM resource.
    // Enhanced keeps the M641 AY->DOC chain; Original and Shared use the
    // real YM2149 PSGs. Native/Shared get CPU Sound GLU register access.
    // Live 0x6F audio selection; Apple II reset is not involved.
    wire native_transport_busy_w;
    reg [1:0] active_audio_mode_r;
    // Drain old owner before selecting new one; no new slot traffic during handoff.
    always @(posedge clk_logic_w) begin
        if (!system_reset_n_w) active_audio_mode_r <= 2'd0;
        else if (!native_transport_busy_w && !mb_ram_wr_w)
            active_audio_mode_r <= mcu_audio_mode_w;
    end
    wire audio_enhanced_w = AUDIO_MODE_MB_DOC && (active_audio_mode_r == 2'd0);
    wire audio_original_w = AUDIO_MODE_MB_DOC && (active_audio_mode_r == 2'd1);
    wire audio_native_w   = AUDIO_MODE_MB_DOC && (active_audio_mode_r == 2'd2);
    wire audio_shared_w   = AUDIO_MODE_MB_DOC && (active_audio_mode_r == 2'd3);
    wire audio_native_doc_w = audio_native_w || audio_shared_w;
    wire audio_mb_enabled_w = !audio_native_w;
    wire audio_ay_enabled_w = audio_original_w || audio_shared_w;
    // Feed the actual mixer-select predicates back to the MCU. The older
    // A1/A2 core accepts 0x6F but cannot report an active audio route.
    // This is a runtime A3 identity check, independent of the stored menu.
    assign audio_active_route_w =
        audio_enhanced_w ? 2'd0 :
        audio_original_w ? 2'd1 :
        audio_native_w   ? 2'd2 :
        audio_shared_w   ? 2'd3 : 2'd0;

    // Video

    // HDMI raster position (driven by the HDMI encoder, clk_pixel domain)
    wire [9:0] hdmi_x;
    wire [9:0] hdmi_y;

    // Apple-side RGB + active that feed the SuperSprite compositor. Driven by
    // the legacy raster-locked generators (USE_PIXEL_STREAM=0), the
    // pixel_stream / direct_display generators (USE_PIXEL_STREAM=1), or the
    // framebuffer writers (VIDEO_FRAMEBUFFER).
    wire [7:0] ssp_apple_r_w;
    wire [7:0] ssp_apple_g_w;
    wire [7:0] ssp_apple_b_w;
    wire       ssp_apple_active_w;

    // SuperSprite composited output + scanline flag (hoisted above the video
    // pipeline: the framebuffer writers consume rgb_*_w, which the SSP
    // produces further down)
    wire [7:0] rgb_r_w;
    wire [7:0] rgb_g_w;
    wire [7:0] rgb_b_w;
    wire scanlines_w;

    // Videx bus response (driven inside VIDEO_FRAMEBUFFER, tied off otherwise)
    wire [7:0] videx_d_w;
    wire       videx_rd;

`ifdef VIDEO_FRAMEBUFFER

    // =====================================================================
    // Framebuffer path (the GS board's architecture): generators run in
    // Apple II native timing from scan_timer, SuperSprite composites in the
    // clk_logic domain inside the write path, and the SDRAM framebuffer is
    // read out at HDMI rate. Beam-racing software displays correctly, and
    // SDRAM fetch jitter lands in the buffer instead of on glass.
    // =====================================================================

    wire [8:0] scanline_w;
    wire       hsync_w;
    wire       vsync_w;

    wire [7:0] scan_dbg_vbl_correct_w;
    wire [7:0] scan_dbg_vertcnt_correct_w;

    scan_timer #(
        .VGC_VERTCNT_LOCK(1),
        .VGC_VBL_LOCK(1),
        .RESYNC_THRESHOLD(2)
    ) scan_timer (
        .a2bus_if(a2bus_if),
        .scanline_o(scanline_w),
        .hsync_o(hsync_w),
        .vsync_o(vsync_w),
        .pixel_o(),
        .dbg_vbl_correct_o(scan_dbg_vbl_correct_w),
        .dbg_vertcnt_correct_o(scan_dbg_vertcnt_correct_w)
    );

    // Border color: 4-bit palette index to RGB666, VDP backdrop override
    wire [3:0] vdp_border_r_w, vdp_border_g_w, vdp_border_b_w;
    wire vdp_border_active_w;

    wire border_gsp_w = a2bus_if.sw_gs;
    wire [3:0] gs_history_color;
    wire gs_history_valid;
    wire gs_history_foreground;
    wire gs_history_enable;
    reg console_border_p1, console_border_p2, console_border_prev;
    reg [3:0] console_border_color;
    always @(posedge clk_pixel_w) begin
        if (!device_reset_n_w) begin
            console_border_p1 <= 1'b0;
            console_border_p2 <= 1'b0;
            console_border_prev <= 1'b0;
            console_border_color <= 4'd0;
        end else begin
            console_border_p1 <= video_control_if.enable;
            console_border_p2 <= console_border_p1;
            console_border_prev <= console_border_p2;
            if (console_border_p2 && !console_border_prev)
                console_border_color <= a2mem_if.BORDER_COLOR;
        end
    end
    wire [4:0] border_idx_w = {border_gsp_w,
        console_border_p2 ? console_border_color :
        (gs_history_enable && gs_history_valid) ? gs_history_color : a2mem_if.BORDER_COLOR};
    wire [11:0] border_palette_w [0:31];
    assign border_palette_w = '{
        12'h000, 12'h924, 12'h42a, 12'hd4e,   // Apple II  0-3
        12'h064, 12'h888, 12'h39e, 12'hcbf,   //           4-7
        12'h450, 12'hc73, 12'h888, 12'hfac,   //           8-11
        12'h3c2, 12'hcd6, 12'h7ec, 12'hfff,   //          12-15
        12'h000, 12'hd03, 12'h009, 12'hd2d,   // IIgs      0-3
        12'h072, 12'h555, 12'h22f, 12'h6af,   //           4-7
        12'h850, 12'hf60, 12'haaa, 12'hf98,   //           8-11
        12'h1d0, 12'hff0, 12'h4f9, 12'hfff    //          12-15
    };
    wire [11:0] border_rgb444_w = border_palette_w[border_idx_w];
    wire [17:0] apple_border_rgb666_w = {
        border_rgb444_w[11:8], 2'b00,
        border_rgb444_w[7:4],  2'b00,
        border_rgb444_w[3:0],  2'b00
    };
    wire [17:0] vdp_border_rgb666_w = {vdp_border_r_w, 2'b00,
                                       vdp_border_g_w, 2'b00,
                                       vdp_border_b_w, 2'b00};
    wire [17:0] border_rgb666_w = vdp_border_active_w ? vdp_border_rgb666_w
                                                      : apple_border_rgb666_w;

    // --- Apple II generator -> framebuffer writer (SSP composited in) ---
    wire        fb_we_w;
    wire [17:0] fb_data_w;
    wire        fb_vsync_w;
    wire        vgc_fb_we_w;
    wire [17:0] vgc_fb_data_w;
    wire        vgc_fb_vsync_w;

    pixel_stream_if apple_ps();
    wire apple_chunk_not_ready_w;

    // VDP raster counter for SuperSprite — synced to scan_timer; the f18a
    // `_fb` VHDL variants (selected by this config's file list) take this
    // external raster instead of free-running. HMAX matches f18a_vga_cont_fb.
    localparam VDP_HMAX = 10'd856;

    reg [9:0] vdp_cx;
    reg [1:0] vdp_div;

    always @(posedge clk_logic_w) begin
        if (hsync_w) begin
            vdp_cx <= 10'd0;
            vdp_div <= 2'd0;
        end else begin
            vdp_div <= vdp_div + 2'd1;
            if (vdp_div == 2'd3 && vdp_cx < VDP_HMAX) begin
                vdp_cx <= vdp_cx + 10'd1;
            end
        end
    end

`ifdef PHASOR_SLOT_IIGS_NO_VIDEX
    reg use_vgc_r;
    wire use_videx_r = 1'b0;
`else
    reg use_vgc_r, use_videx_r;
`endif
    // R61: qualify a recurring legacy -> SHR -> legacy frame. The stride
    // only changes at vsync. Reuse the SSP divider for both launch strobes.
    // At ~53 clocks/slow cycle, sample NEWVIDEO at H12, then start text
    // at H26 after C022 settles. A 560-dot row can extend into blanking,
    // but finishes before the next H12. Hold ownership across raw hsync.
    wire mixed_probe = vdp_cx == 10'd159 && vdp_div == 0;
    wire text_launch = vdp_cx == 10'd344 && vdp_div == 0;
    wire mixed_candidate = GS_VIEW == 0 && a2bus_if.sw_gs && !use_videx_r &&
                           !use_vgc_r && a2mem_if.TEXT_MODE && !video_control_if.enable;
    reg saw_insert, mixed_frame, insert_line;
    wire late_text_ready;
    reg late_text_frame;
    // R69: reuse the validated H26 strobe for pure legacy paired palettes.
    // Mixed SHR has priority and its renderer/border/PLL behavior is unchanged.
    wire late_text_next = late_text_ready && mixed_candidate && !saw_insert &&
                         !a2mem_if.SHRG_MODE && !videx_mode_w && !SUPERSPRITE_ENABLE;
    always @(posedge clk_logic_w or negedge device_reset_n_w) begin
        if (!device_reset_n_w) late_text_frame <= 0;
        else if (vsync_w) late_text_frame <= late_text_next;
    end
    wire late_text_now = vsync_w ? late_text_next : late_text_frame;
    always @(posedge clk_logic_w or negedge device_reset_n_w) begin
        if (!device_reset_n_w) begin
            saw_insert <= 0;
            mixed_frame <= 0;
            insert_line <= 0;
        end else if (vsync_w) begin
            mixed_frame <= saw_insert && mixed_candidate && !a2mem_if.SHRG_MODE && !videx_mode_w;
            saw_insert <= 0;
            insert_line <= 0;
        end else if (mixed_probe) begin
            if (mixed_candidate && scanline_w < 192 && a2mem_if.SHRG_MODE)
                saw_insert <= 1;
            insert_line <= mixed_frame && scanline_w < 192 && a2mem_if.SHRG_MODE;
        end
    end
    // vsync coincides with raw line zero. Use the same decision there
    // as the sequential update above so no producer emits line zero twice.
    wire mixed_now = vsync_w ? (saw_insert && mixed_candidate &&
                     !a2mem_if.SHRG_MODE && !videx_mode_w) : mixed_frame;
    wire apple_start = (mixed_now || late_text_now) ? (text_launch && !insert_line) : hsync_w;
    wire wide_start = mixed_now ? (mixed_probe && scanline_w < 192 && a2mem_if.SHRG_MODE) : hsync_w;
    wire select_wide = use_videx_r || use_vgc_r || insert_line;
    // R62 experimental PLL recovery, legacy side only. Q2 packed words:
    // 1.3 * 14 legacy dots / 2 dots per word ~= 9 words.
    // Decay by 13/16 per sampled native line; no multiplier or new RAM.
    // Restrict to mixed frames so ordinary text and full SHR are unchanged.
    reg pll_prev_shr;
    reg [5:0] pll_words_q2;
    wire [5:0] pll_decay = pll_words_q2 - (pll_words_q2 >> 3)
                           - (pll_words_q2 >> 4) - 6'd1;
    always @(posedge clk_logic_w or negedge device_reset_n_w) begin
        if (!device_reset_n_w) begin
            pll_prev_shr <= 0;
            pll_words_q2 <= 0;
        end else if (!mixed_now || vsync_w) begin
            pll_prev_shr <= 0;
            pll_words_q2 <= 0;
        end else if (mixed_probe) begin
            pll_prev_shr <= a2mem_if.SHRG_MODE;
            if (a2mem_if.SHRG_MODE)
                pll_words_q2 <= 0;
            else if (pll_prev_shr)
                pll_words_q2 <= 6'd36;
            else if (pll_words_q2 != 0)
                pll_words_q2 <= pll_decay;
        end
    end


    apple_video_gen #(
        .VRAM_READ_LATENCY(16),      // SDRAM via mem_port_cdc
        .GS_MOUSETEXT(1),         // IIgs localized character ROM
        .RASTER_TEXT_COLORS(1),     // IIgs text palette is beam-sensitive
        .PIXEL_START_TICK(10)        // fixed start for deterministic SSP overlay
    ) apple_video_gen (
        .clk_i(clk_logic_w),
        .reset_n_i(system_reset_n_w),

        .a2mem_if(a2mem_if),
        .video_control_if(video_control_if),
        .sw_gs_i(sw_gs_w),

        .pixel_stream(apple_ps),

        .video_address_o(video_address_w),
        .video_bank_o(video_bank_w),
        .video_rd_o(video_rd_w),
        .video_data_i(video_data_w),
        .video_ready_i(video_ready_w),
        .dbg_chunk_not_ready_o(apple_chunk_not_ready_w)
    );

    framebuffer_writer #(
        .GAP_CYCLES(4)
    ) apple_fb_writer (
        .clk_i(clk_logic_w),
        .reset_n_i(system_reset_n_w),

        .pixel_stream(apple_ps),

        .scanline_i(scanline_w),
        .hsync_i(apple_start),
        .vsync_i(vsync_w),

        .fb_we_o(fb_we_w),
        .fb_data_o(fb_data_w),
        .fb_vsync_o(fb_vsync_w),

        .apple_r_o(ssp_apple_r_w),
        .apple_g_o(ssp_apple_g_w),
        .apple_b_o(ssp_apple_b_w),
        .apple_active_o(ssp_apple_active_w),

        .ssp_r_i(rgb_r_w),
        .ssp_g_i(rgb_g_w),
        .ssp_b_i(rgb_b_w),
        .ssp_active_i(1'b1)
    );

    // --- VGC (SHR) generator -> its own framebuffer writer ---
    pixel_stream_if vgc_ps();
    pixel_stream_if wide_ps();

    vgc_gen #(.LINE_INSERT(1)) vgc_gen (
        .insert_i(mixed_frame),
        .clk_i(clk_logic_w),
        .reset_n_i(system_reset_n_w),

        .a2mem_if(a2mem_if),
        .video_control_if(video_control_if),

        .pixel_stream(vgc_ps),

        .vgc_active_o(vgc_active_w),
        .vgc_address_o(vgc_address_w),
        .vgc_rd_o(vgc_rd_w),
        .vgc_data_i(vgc_data_w),
        .vgc_ready_i(vgc_ready_w),
        .dbg_missed_hsync_o()
    );

    framebuffer_writer #(
        .GAP_CYCLES(4)
    ) vgc_fb_writer (
        .clk_i(clk_logic_w),
        .reset_n_i(system_reset_n_w),

        .pixel_stream(wide_ps),

        .scanline_i(scanline_w),
        .hsync_i(wide_start),
        .vsync_i(vsync_w),

        .fb_we_o(vgc_fb_we_w),
        .fb_data_o(vgc_fb_data_w),
        .fb_vsync_o(vgc_fb_vsync_w),

        .apple_r_o(),
        .apple_g_o(),
        .apple_b_o(),
        .apple_active_o(),
        .ssp_r_i(8'd0),
        .ssp_g_i(8'd0),
        .ssp_b_i(8'd0),
        .ssp_active_i(1'b0)
    );

`ifdef PHASOR_SLOT_IIGS_NO_VIDEX
    // IIgs-only Phasor profile: Videx is already inhibited by sw_gs in
    // videx_card. Do not elaborate its bus responder, CRTC, ROMs, VRAM,
    // or pixel generator. Native Apple II/IIgs text and SHR stay intact.
    wire videx_mode_w = 1'b0;
    assign videx_d_w = 8'd0;
    assign videx_rd = 1'b0;
    assign vgc_ps.pixel_clk_en = wide_ps.pixel_clk_en;
    assign vgc_ps.hsync = wide_ps.hsync;
    assign vgc_ps.vsync = wide_ps.vsync;
    assign vgc_ps.scanline = wide_ps.scanline;
    assign wide_ps.active = vgc_ps.active;
    assign wide_ps.r = vgc_ps.r;
    assign wide_ps.g = vgc_ps.g;
    assign wide_ps.b = vgc_ps.b;
`else
    // --- Videx VideoTerm 80-column (slot 3, Apple ][+) -> its own writer ---
    wire        videx_mode_w;
    wire [7:0]  videx_r10_w, videx_r11_w;
    wire [10:0] videx_start_w, videx_cursor_w;
    wire        videx_gen_rd_w;
    wire [10:0] videx_gen_addr_w;
    wire [7:0]  videx_gen_data_w;
    wire        videx_gen_valid_w;
    wire        videx_rom_en_w;

    videx_card #(
        .ID(VIDEX_ID),
        .ENABLE(VIDEX_ENABLE)
    ) videx_card (
        .a2bus_if(a2bus_if),
        .a2mem_if(a2mem_if),
        .slot_if(slot_if),

        .data_o(videx_d_w),
        .rd_en_o(videx_rd),
        .rom_en_o(videx_rom_en_w),

        .videx_mode_o(videx_mode_w),
        .crtc_r10_o(videx_r10_w),
        .crtc_r11_o(videx_r11_w),
        .start_addr_o(videx_start_w),
        .cursor_addr_o(videx_cursor_w),

        .gen_rd_i(videx_gen_rd_w),
        .gen_addr_i(videx_gen_addr_w),
        .gen_data_o(videx_gen_data_w),
        .gen_valid_o(videx_gen_valid_w)
    );

    pixel_stream_if videx_ps();
    wire videx_frame_active_w;

    videx_gen videx_gen (
        .clk_i(clk_logic_w),
        .reset_n_i(system_reset_n_w),

        .a2mem_if(a2mem_if),
        .pixel_stream(videx_ps),

        .videx_mode_i(videx_mode_w),
        .crtc_r10_i(videx_r10_w),
        .crtc_r11_i(videx_r11_w),
        .start_addr_i(videx_start_w),
        .cursor_addr_i(videx_cursor_w),

        .vram_rd_o(videx_gen_rd_w),
        .vram_addr_o(videx_gen_addr_w),
        .vram_data_i(videx_gen_data_w),
        .vram_valid_i(videx_gen_valid_w),

        .videx_active_o(videx_frame_active_w)
    );

    // The two 640px planes are mutually exclusive. Both used the same
    // clocks, cadence and uncomposited writer; select pixels BEFORE the
    // shared registered adapter instead of duplicating that adapter.
    assign vgc_ps.pixel_clk_en = wide_ps.pixel_clk_en;
    assign vgc_ps.hsync = wide_ps.hsync;
    assign vgc_ps.vsync = wide_ps.vsync;
    assign vgc_ps.scanline = wide_ps.scanline;
    assign videx_ps.pixel_clk_en = wide_ps.pixel_clk_en;
    assign videx_ps.hsync = wide_ps.hsync;
    assign videx_ps.vsync = wide_ps.vsync;
    assign videx_ps.scanline = wide_ps.scanline;
    assign wide_ps.active = use_videx_r ? videx_ps.active : vgc_ps.active;
    assign wide_ps.r = use_videx_r ? videx_ps.r : vgc_ps.r;
    assign wide_ps.g = use_videx_r ? videx_ps.g : vgc_ps.g;
    assign wide_ps.b = use_videx_r ? videx_ps.b : vgc_ps.b;
`endif

    // Framebuffer source mux — apple or SHR, latched at the frame boundary.
    // Must go through the video_control_if override: when the MCU takeover
    // (boot console / menu) forces text mode while the machine is in SHR
    // (GS/OS flips SHRG during boot), the console renders into the APPLE
    // plane — latching raw SHRG here kept displaying the stale VGC plane
    // as garbage.
    always @(posedge clk_logic_w) begin
        if (vsync_w) begin
            use_vgc_r   <= video_control_if.shrg_mode(a2mem_if.SHRG_MODE);
            // Videx plane (640x216) whenever the card is live in 80-col mode,
            // except while the MCU console/menu owns the screen (it renders
            // into the APPLE plane). Same vsync edge videx_gen latches its
            // own mode on, so plane and content switch together.
`ifndef PHASOR_SLOT_IIGS_NO_VIDEX
            use_videx_r <= videx_mode_w && !video_control_if.enable;
`endif
        end
    end

    wire gs_shr_capture = a2bus_if.sw_gs && use_vgc_r && !use_videx_r && !video_control_if.enable;
    // Legacy text needs the same frame-coherent perimeter replay as SHR.
    // Exclude Videx, IIe, legacy graphics and the MCU console.
    wire gs_text_capture = a2bus_if.sw_gs && !use_vgc_r && !use_videx_r &&
                           !video_control_if.enable && a2mem_if.TEXT_MODE;
    wire gs_capture = gs_shr_capture || gs_text_capture;
    reg gs_capture_p1, gs_capture_p2;
    reg gs_shr_p1, gs_shr_p2;
    always @(posedge clk_pixel_w) begin
        gs_capture_p1 <= gs_capture;
        gs_capture_p2 <= gs_capture_p1;
        gs_shr_p1 <= gs_shr_capture;
        gs_shr_p2 <= gs_shr_p1;
    end
    assign gs_history_enable = gs_capture_p2;
    wire cyclo_locked;
    gs_cyclo_detect cyclo_detect (
        .clk(clk_logic_w), .rst_n(device_reset_n_w),
        .shr(gs_shr_capture && a2mem_if.SHRG_MODE), .vsync(vsync_w),
        .line(scanline_w), .color(a2mem_if.BORDER_COLOR), .locked(cyclo_locked)
    );
    (* ASYNC_REG="TRUE" *) reg cyclo_p1, cyclo_p2;
    always @(posedge clk_pixel_w) begin
        cyclo_p1 <= cyclo_locked;
        cyclo_p2 <= cyclo_p1;
    end

    wire track_pairs = gs_text_capture && !mixed_frame && !insert_line;
    wire pair_we;
    wire [7:0] pair_row, pair_data;
    wire [17:0] fetched_pair;
    gs_border_history #(
        .GS_VIEW(GS_VIEW), .LEFT_DELAY(GS_LEFT_DELAY)
    ) history (
        .clk(clk_logic_w), .pix(clk_pixel_w), .rst_n(device_reset_n_w),
        .hsync(hsync_w), .vsync(vsync_w), .line(scanline_w),
        .color(a2mem_if.BORDER_COLOR), .shr(gs_capture), .live_shr(use_vgc_r ? a2mem_if.SHRG_MODE : insert_line),
        .legacy(!use_vgc_r),
        .track_i(track_pairs), .late_text_o(late_text_ready),
        .pair_we_i(pair_we), .pair_row_i(pair_row),
        .pair_data_i(pair_data), .fetched_pair_i(fetched_pair),
        .text_fg(a2mem_if.TEXT_COLOR), .text_bg(a2mem_if.BACKGROUND_COLOR),
        .x(hdmi_x), .y(hdmi_y), .replay(gs_history_valid), .foreground(gs_history_foreground), .sample(gs_history_color)
    );

    // R61 simulation-only raster observation. No synthesized resources.
    // Enable with +r61_raster_trace. Coordinates are FPGA scan_timer
    // coordinates, not a claim about the physical IIgs horizontal counter.
`ifdef R61_SIM_TRACE
    integer r61_tick = 0;
    integer r61_frame = 0;
    reg [8:0] r61_line = 9'h1ff;
    reg [13:0] r61_previous = 14'h3fff;
    wire [13:0] r61_state = {a2mem_if.SHRG_MODE, use_vgc_r,
        a2mem_if.TEXT_COLOR, a2mem_if.BACKGROUND_COLOR, a2mem_if.BORDER_COLOR};
    always @(posedge clk_logic_w) begin
        if (!device_reset_n_w) begin
            r61_tick <= 0;
            r61_frame <= 0;
            r61_line <= 9'h1ff;
            r61_previous <= 14'h3fff;
        end else begin
            if (vsync_w) r61_frame <= r61_frame + 1;
            if (hsync_w || scanline_w != r61_line) r61_tick <= 0;
            else r61_tick <= r61_tick + 1;
            r61_line <= scanline_w;
            r61_previous <= r61_state;
            if ($test$plusargs("r61_raster_trace") &&
                (r61_state !== r61_previous || hsync_w || vsync_w))
                $display("R61,%0d,%0d,%0d,%b,%b,%h,%h,%h,%b,%b",
                    r61_frame + (vsync_w ? 1 : 0), scanline_w,
                    (hsync_w || scanline_w != r61_line) ? 0 : r61_tick + 1,
                    a2mem_if.SHRG_MODE, use_vgc_r, a2mem_if.TEXT_COLOR,
                    a2mem_if.BACKGROUND_COLOR, a2mem_if.BORDER_COLOR,
                    apple_ps.active, vgc_ps.active);
        end
    end
`endif

    // Each 320-mode pixel is emitted twice by vgc_gen. Compact the pair
    // BEFORE packing into SDRAM, and count accepted writes, not clocks.
    wire narrow_shr = (GS_VIEW == 320) && use_vgc_r && !use_videx_r;
    reg second_dot;
    always @(posedge clk_logic_w) begin
        if (!device_reset_n_w || vgc_fb_vsync_w || !narrow_shr)
            second_dot <= 1'b0;
        else if (vgc_fb_we_w)
            second_dot <= !second_dot;
    end
    wire wide_we = vgc_fb_we_w && !(narrow_shr && second_dot);
    wire fb_we_mux_w = select_wide ? wide_we : fb_we_w;
    wire [17:0] fb_data_mux_w = select_wide ? vgc_fb_data_w : fb_data_w;
    wire fb_vsync_mux_w       = (use_videx_r || use_vgc_r) ? vgc_fb_vsync_w : fb_vsync_w;

    wire [10:0] fb_width_w  = narrow_shr ? 11'd320 : (use_videx_r || use_vgc_r || mixed_frame) ? 11'd640 : 11'd560;
    wire [9:0]  fb_height_w = use_videx_r ? 10'd216 : use_vgc_r ? 10'd200 : 10'd192;

    // SDRAM framebuffer: write accumulate (clk_logic) + line-fetch readout
    // at HDMI rate (clk_pixel)
    wire [7:0] fb_r_w, fb_g_w, fb_b_w;
    wire [7:0] fb_dbg_fifo_overflow_w;
    wire [7:0] fb_dbg_late_line_w;
    wire [7:0] fb_dbg_line_not_ready_w;
    wire [7:0] fb_dbg_line_lag_max_w;
    wire [4:0] fb_diag_fault_w;
    wire fb_diag_frame_w;

    // Blank the display until there is meaningful content. The first frame
    // is rendered immediately from power-up SDRAM noise, so gating on the
    // first frame alone still flashed garbage; hold dark until the MCU
    // takeover asserts (console cleared and shown) or the Apple II has been
    // released from reset — whichever comes first — and a frame has been
    // written since.
    reg fb_display_live_r;
    always @(posedge clk_logic_w) begin
        if (!device_reset_n_w)
            fb_display_live_r <= 1'b0;
        else if (video_control_if.enable || !a2bus_control_if.reset_hold)
            fb_display_live_r <= 1'b1;
    end
    // Two vsyncs after going live = one COMPLETE frame painted in between.
    // Gating on the first vsync alone still flashed raw SDRAM noise: a
    // vsync is a frame boundary, not proof the writer has painted anything.
    reg [1:0] fb_seen_frame_cnt_r;
    always @(posedge clk_logic_w) begin
        if (!device_reset_n_w) fb_seen_frame_cnt_r <= 2'd0;
        else if (fb_display_live_r && fb_vsync_mux_w && fb_seen_frame_cnt_r != 2'd2)
            fb_seen_frame_cnt_r <= fb_seen_frame_cnt_r + 2'd1;
    end
    wire fb_seen_frame_r = (fb_seen_frame_cnt_r == 2'd2);
    reg fb_seen_frame_p1_r, fb_seen_frame_pix_r;
    always @(posedge clk_pixel_w) begin
        fb_seen_frame_p1_r  <= fb_seen_frame_r;
        fb_seen_frame_pix_r <= fb_seen_frame_p1_r;
    end

    wire [11:0] pll_bg444 = border_palette_w[{1'b1,a2mem_if.BACKGROUND_COLOR}];
    wire [17:0] pll_bg666 = {pll_bg444[11:8],2'b00,
                             pll_bg444[7:4],2'b00,pll_bg444[3:0],2'b00};
    sdram_framebuffer #(
        .MIXED_ROWS(1), .TEST_PATTERN(0),
        .THRESHOLD_DIAG(0), .RASTER_FOREGROUND(1), .CYCLO_SIDES(GS_VIEW == 0),
        .GS_VIEW(GS_VIEW)
    ) sdram_framebuffer (
        .clk(clk_logic_w),
        .clk_pixel(clk_pixel_w),
        .rst_n(device_reset_n_w),

        .fb_vsync(fb_vsync_mux_w),
        .fb_we(fb_we_mux_w),
        .fb_data(fb_data_mux_w),
        .track_i(track_pairs), .border_index_i(a2mem_if.BORDER_COLOR),
        .pair_we_o(pair_we), .pair_row_o(pair_row),
        .pair_data_o(pair_data), .fetched_pair_o(fetched_pair),
        .text_bg_i(pll_bg666),
        .text_shift_words_i(pll_words_q2[5:2]),
        .pad_text_i(mixed_frame && !insert_line),
        .fb_width(fb_width_w),
        .fb_height(fb_height_w),

        .fb_write_port(mem_ports[FB_WRITE_PORT]),
        .fb_read_port(mem_ports[FB_READ_PORT]),

        .hdmi_cx({1'b0, hdmi_x}),
        .hdmi_cy(hdmi_y),

        .r_o(fb_r_w),
        .g_o(fb_g_w),
        .b_o(fb_b_w),

        .border_color(border_rgb666_w),
        .cyclo_i(cyclo_p2),
        .cyclo_live_i(gs_shr_p2 && !console_border_p2 && !vdp_border_active_w),
        .raster_foreground(gs_capture_p2 && gs_history_foreground && !console_border_p2),
        .scanline_en(scanlines_w),
        .sleep_i(sleep_w),

        .dbg_fifo_overflow_o(fb_dbg_fifo_overflow_w),
        .dbg_late_line_o(fb_dbg_late_line_w),
        .dbg_line_not_ready_o(fb_dbg_line_not_ready_w),
        .dbg_line_lag_max_o(fb_dbg_line_lag_max_w),
        .dbg_fault_event_o(fb_diag_fault_w),
        .dbg_frame_event_o(fb_diag_frame_w)
    );

    // Passive client-clock observers. No new memory port, no change to SDRAM
    // arbitration or renderer timing. A snapshot is latched only on request.
    // R3: omit temporary DOC/video snapshot instrumentation for routing headroom.
    // Preserve the SPI response contract (zero data means no diagnostic snapshot).
    assign video_diag_valid_w = video_diag_rd_w;
    assign video_diag_data_w = '0;

`else

    generate if (!USE_PIXEL_STREAM) begin : gen_legacy_video

        // -----------------------------------------------------------------
        // Legacy path: apple_video -> vgc, combinational on hdmi_x/hdmi_y in
        // the clk_pixel domain (the original A2N20v2-Enhanced pipeline).
        // -----------------------------------------------------------------
        wire apple_vga_active;
        wire [7:0] apple_vga_r;
        wire [7:0] apple_vga_g;
        wire [7:0] apple_vga_b;

        apple_video apple_video (
            .a2bus_if(a2bus_if),
            .a2mem_if(a2mem_if),

            .video_control_if(video_control_if),

            .screen_x_i(hdmi_x),
            .screen_y_i(hdmi_y),

            .video_address_o(video_address_w),
            .video_bank_o(video_bank_w),
            .video_rd_o(video_rd_w),
            .video_data_i(video_data_w),

            .video_active_o(apple_vga_active),
            .video_r_o(apple_vga_r),
            .video_g_o(apple_vga_g),
            .video_b_o(apple_vga_b)
        );

        wire [7:0] vgc_vga_r;
        wire [7:0] vgc_vga_g;
        wire [7:0] vgc_vga_b;

        vgc vgc (
            .a2bus_if(a2bus_if),
            .a2mem_if(a2mem_if),

            .video_control_if(video_control_if),

            .cx_i(hdmi_x),
            .cy_i(hdmi_y),

            .apple_vga_r_i(apple_vga_r),
            .apple_vga_g_i(apple_vga_g),
            .apple_vga_b_i(apple_vga_b),

            .vgc_vga_r_o(vgc_vga_r),
            .vgc_vga_g_o(vgc_vga_g),
            .vgc_vga_b_o(vgc_vga_b),

            .R_o(),
            .G_o(),
            .B_o(),

            .vgc_active_o(vgc_active_w),
            .vgc_address_o(vgc_address_w),
            .vgc_rd_o(vgc_rd_w),
            .vgc_data_i(vgc_data_w)
        );

        assign ssp_apple_r_w      = vgc_vga_r;
        assign ssp_apple_g_w      = vgc_vga_g;
        assign ssp_apple_b_w      = vgc_vga_b;
        assign ssp_apple_active_w = apple_vga_active;

    end else begin : gen_pixel_stream_video

        // -----------------------------------------------------------------
        // Pixel-stream path: apple_video_gen + vgc_gen run on clk_logic
        // (54 MHz) with direct_display supplying pixel_clk_en at the 27 MHz
        // display rate (PIX_CLK_DIV=2), HDMI-locked via cx_i/cy_i. Equivalent
        // to the legacy pipeline but through pixel_stream_if. The composited
        // Apple/SHR RGB is CDC'd back to clk_pixel for the SuperSprite
        // compositor.
        //
        // Unlike the plain a2n20v2 board, the Apple II VRAM read goes through
        // SDRAM (mem_port_if), so apple_video_gen uses a real video_ready_i
        // handshake (video_ready_w) rather than tying it high. The SHR aux
        // memory is BSRAM, so vgc_gen still uses a 2-cycle-delayed ready.
        // -----------------------------------------------------------------

        // CDC HDMI raster counters into clk_logic (synchronous 2:1 clocks)
        reg [9:0] hdmi_x_logic_r;
        reg [9:0] hdmi_y_logic_r;
        always @(posedge clk_logic_w) begin
            hdmi_x_logic_r <= hdmi_x;
            hdmi_y_logic_r <= hdmi_y;
        end

        // Border color: 4-bit palette index -> RGB444 (Apple II + IIgs palettes)
        wire border_gsp_w = a2bus_if.sw_gs;
        wire [4:0] border_idx_w = {border_gsp_w, a2mem_if.BORDER_COLOR};
        wire [11:0] border_palette_w [0:31];
        assign border_palette_w = '{
            12'h000, 12'h924, 12'h42a, 12'hd4e,
            12'h064, 12'h888, 12'h39e, 12'hcbf,
            12'h450, 12'hc73, 12'h888, 12'hfac,
            12'h3c2, 12'hcd6, 12'h7ec, 12'hfff,
            12'h000, 12'hd03, 12'h009, 12'hd2d,
            12'h072, 12'h555, 12'h22f, 12'h6af,
            12'h850, 12'hf60, 12'haaa, 12'hf98,
            12'h1d0, 12'hff0, 12'h4f9, 12'hfff
        };
        wire [11:0] border_rgb444_w = border_palette_w[border_idx_w];
        // Match the generators' RGB888 format ({nibble,4'h0}) so the border
        // shade matches the same palette index inside the active window.
        wire [7:0] border_r_w = {border_rgb444_w[11:8], 4'h0};
        wire [7:0] border_g_w = {border_rgb444_w[7:4],  4'h0};
        wire [7:0] border_b_w = {border_rgb444_w[3:0],  4'h0};

        // --- Apple II generator + direct display ---
        pixel_stream_if apple_ps();

        apple_video_gen #(
            .VRAM_READ_LATENCY(16),  // SDRAM via mem_port_if
            // Fixed raster-locked output start. The SDRAM VRAM read has variable
            // priming latency (refresh/arbitration jitter), so PIXEL_START_TICK=0
            // let the line's first pixel begin "whenever the fetch finished",
            // shifting the whole line by 1 px when a refresh collided with the
            // first-chunk fetch — a 1-px band sweeping vertically as the 15us
            // refresh beat against the scanline rate. Holding output until a fixed
            // tick (> worst-case priming) raster-locks the start and removes the
            // jitter. Plain a2n20v2 keeps 0 (BSRAM = constant latency).
            .PIXEL_START_TICK(20)
        ) apple_video_gen (
            .clk_i(clk_logic_w),
            .reset_n_i(system_reset_n_w),

            .a2mem_if(a2mem_if),
            .video_control_if(video_control_if),
            .sw_gs_i(sw_gs_w),

            .pixel_stream(apple_ps),

            .video_address_o(video_address_w),
            .video_bank_o(video_bank_w),
            .video_rd_o(video_rd_w),
            .video_data_i(video_data_w),
            .video_ready_i(video_ready_w)   // SDRAM read-data beat
        );

        wire [7:0] dd_apple_r_w, dd_apple_g_w, dd_apple_b_w;
        direct_display #(
            .PIX_CLK_DIV(2),
            .H_GEN_START(DD_APPLE_H_START)
        ) apple_direct (
            .clk_i(clk_logic_w),
            .reset_n_i(system_reset_n_w),
            .pixel_stream(apple_ps),
            .cx_i(hdmi_x_logic_r),
            .cy_i(hdmi_y_logic_r),
            .border_r_i(border_r_w),
            .border_g_i(border_g_w),
            .border_b_i(border_b_w),
            .video_r_o(dd_apple_r_w),
            .video_g_o(dd_apple_g_w),
            .video_b_o(dd_apple_b_w)
        );

        wire [7:0] ps_r_w, ps_g_w, ps_b_w;
        wire       ps_active_w;
        if (IIE_SPEECH_VIDEO_TRIM) begin : gen_iie_speech_video_only
            // The IIe's SDRAM-backed apple_video_gen is retained.
            // No Super Hi-Res generator, SHRG mux or extra aux memory.
            assign vgc_active_w  = 1'b0;
            assign vgc_address_w = 13'd0;
            assign vgc_rd_w      = 1'b0;
            assign ps_r_w        = dd_apple_r_w;
            assign ps_g_w        = dd_apple_g_w;
            assign ps_b_w        = dd_apple_b_w;
            assign ps_active_w   = apple_ps.active;
        end else begin : gen_full_iigs_vgc
        // --- VGC (Super Hi-Res) generator + direct display ---
        pixel_stream_if vgc_ps();

        // Read-ready for vgc_gen comes from apple_memory_sdram: a fixed
        // 2-cycle sdpram32 latency in BSRAM mode, or the real SDRAM port
        // ready when VGC_IN_SDRAM (dual-rate config).

        vgc_gen vgc_gen (
            .clk_i(clk_logic_w),
            .reset_n_i(system_reset_n_w),

            .a2mem_if(a2mem_if),
            .video_control_if(video_control_if),

            .pixel_stream(vgc_ps),

            .vgc_active_o(vgc_active_w),
            .vgc_address_o(vgc_address_w),
            .vgc_rd_o(vgc_rd_w),
            .vgc_data_i(vgc_data_w),
            .vgc_ready_i(vgc_ready_w),
            .dbg_missed_hsync_o()
        );

        wire [7:0] dd_vgc_r_w, dd_vgc_g_w, dd_vgc_b_w;
        direct_display #(
            .PIX_CLK_DIV(2),
            .WINDOW_WIDTH(640),
            .WINDOW_HEIGHT(400),     // 200 * 2
            .H_GEN_START(DD_VGC_H_START)
        ) vgc_direct (
            .clk_i(clk_logic_w),
            .reset_n_i(system_reset_n_w),
            .pixel_stream(vgc_ps),
            .cx_i(hdmi_x_logic_r),
            .cy_i(hdmi_y_logic_r),
            .border_r_i(border_r_w),
            .border_g_i(border_g_w),
            .border_b_i(border_b_w),
            .video_r_o(dd_vgc_r_w),
            .video_g_o(dd_vgc_g_w),
            .video_b_o(dd_vgc_b_w)
        );

        // Select Apple II vs Super Hi-Res, latched once per frame. Goes
        // through the video_control_if override so the MCU takeover shows
        // the Apple plane (where the console/menu renders) even when the
        // machine itself is in SHR mode.
        reg use_vgc_r;
        always @(posedge clk_logic_w) begin
            if (apple_ps.vsync) use_vgc_r <= video_control_if.shrg_mode(a2mem_if.SHRG_MODE);
        end

        assign ps_r_w      = use_vgc_r ? dd_vgc_r_w : dd_apple_r_w;
        assign ps_g_w      = use_vgc_r ? dd_vgc_g_w : dd_apple_g_w;
        assign ps_b_w      = use_vgc_r ? dd_vgc_b_w : dd_apple_b_w;
        assign ps_active_w = use_vgc_r ? vgc_ps.active : apple_ps.active;

        end

        // Register the composited pixel in clk_logic first, so the clk_pixel
        // sampler below captures a clean single-FF source rather than a deep
        // combinational chain (palette LUT -> active/border mux in
        // direct_display -> Apple/SHR mux here). Collapsing the cross-domain
        // launch path to a flop removes the per-pixel CDC timing hazard that
        // produced faint flicker on high-spatial-frequency content (80-column
        // text); lower-frequency content such as SHR masked it.
        reg [7:0] ps_r_logic_r, ps_g_logic_r, ps_b_logic_r;
        reg       ps_active_logic_r;
        always @(posedge clk_logic_w) begin
            ps_r_logic_r      <= ps_r_w;
            ps_g_logic_r      <= ps_g_w;
            ps_b_logic_r      <= ps_b_w;
            ps_active_logic_r <= ps_active_w;
        end

        // CDC clk_logic -> clk_pixel (synchronous 2:1 clocks)
        reg [7:0] ps_r_pix_r, ps_g_pix_r, ps_b_pix_r;
        reg       ps_active_pix_r;
        always @(posedge clk_pixel_w) begin
            ps_r_pix_r      <= ps_r_logic_r;
            ps_g_pix_r      <= ps_g_logic_r;
            ps_b_pix_r      <= ps_b_logic_r;
            ps_active_pix_r <= ps_active_logic_r;
        end

        assign ssp_apple_r_w      = ps_r_pix_r;
        assign ssp_apple_g_w      = ps_g_pix_r;
        assign ssp_apple_b_w      = ps_b_pix_r;
        assign ssp_apple_active_w = ps_active_pix_r;

    end endgenerate

    assign videx_d_w = 8'd0;   // Videx is framebuffer-only
    assign videx_rd  = 1'b0;

`endif  // !VIDEO_FRAMEBUFFER

    wire [15:0] sg_audio_l;
    wire [15:0] sg_audio_r;
    wire [7:0] glu_drops_w;     // GLU write-queue drops (diagnostics)
`ifdef ENSONIQ
    wire [7:0] sg_d_w;
    wire sg_rd_w;
wire [7:0] doc_osc_en_w;
wire [1:0] doc_osc_mode_w[8];

// Existing oscillator 0-7 HALT state.
wire [7:0] doc_osc_halt_w;

// Complete oscillator 0-31 HALT state.
wire [31:0] doc_osc_halt_all_w;

wire [7:0] doc_halt_event_w;
    wire [7:0] doc_halt_wtp_w;
    wire [7:0] doc_halt_rts_w;
    wire [7:0] doc_swap_ca_w;
wire [1:0] doc_mb_run_w;
wire [10:0] doc_mb_run_detail_w;
wire [7:0] doc_host_ctrl_osc_w;
wire [7:0] doc_host_ctrl_data_w;
wire [7:0] doc_internal_ctrl_event_w;
wire [7:0] doc_internal_ctrl_data_w;

// Completed DOC mixer saturation diagnostic.
wire [7:0] doc_mix_clip_w;

// One-second DOC clipping histories, newest 125 ms slice in bit 0.
wire [7:0] doc_mix_clip_history_left_w;
wire [7:0] doc_mix_clip_history_right_w;
wire [7:0] doc_mix_clip_history_mono_w;

// Oscillator-to-mixer activity from the last completed 125 ms slice.
// The oscillator masks use the same left-to-right numbering as the
// existing HALT display: oscillator 0 through oscillator 31.
wire [31:0] doc_nonzero_osc_activity_w;
wire [31:0] doc_mixer_osc_activity_w;
wire [15:0] doc_channel_activity_w;

// One-second completed-mix activity histories, newest slice in bit 0.
wire [7:0] doc_left_nonzero_history_w;
wire [7:0] doc_right_nonzero_history_w;

// Live DOC waveform-read diagnostics. Each byte reports the saturating
// event count from the last completed 125 ms interval.
wire [7:0] doc_mem_overlap_count_w;
wire [7:0] doc_fetch_timeout_count_w;
wire [7:0] doc_mem_late_count_w;

// Current Sound GLU $C03C register.
// Low hexadecimal digit = global volume.
wire [7:0] glu_sound_control_w;

// A2FPGA DOC 128K protocol version/lock/load status.
wire [7:0] doc_128k_status_w;

    // P2: exclusive MB-DOC six-voice bridge drives the same
    // physical DOC, and preloads its 256-byte PCM waveform.
    // Mode=0 retains the original native GS DOC control path.
    wire        mb_doc_wr_w;
    wire [7:0]  mb_doc_addr_w;
    wire [7:0]  mb_doc_data_w;
    wire        mb_ram_wr_w;
    wire [20:0] mb_ram_addr_w;
    wire [31:0] mb_ram_data_w;
    wire [3:0]  mb_ram_byte_en_w;
    wire        mb_ram_ready_w;
    wire        mb_bridge_ready_w;
    wire [2:0]  mb_active_voice_w;

    // Virtual DOC slot C0n0..F: keep II/IIe decode unchanged. On IIgs,
    // require the same external-device cycle qualification as the mailbox.
    // The built-in GS sound registers C03C..F are not in this address range.
    wire native_doc_slot_w = AUDIO_MODE_MB_DOC && audio_native_doc_w &&
        (active_audio_mode_r == mcu_audio_mode_w) &&
        !slot_if.dev_select_n && (slot_if.card_id == MOCKINGBOARD_ID) &&
        a2bus_if.phi0 && (!a2bus_if.sw_gs ||
            (!a2bus_if.m2sel_n && (a2bus_if.addr[15:7] == 9'b110000001) &&
             slot_if.config_select_n && (slot_if.slot != 3'd0)));

    // ROMless mailbox on any selected DEVSEL slot 1..7. No slot ROM,
    // expansion ROM or IRQ. Retain IIgs M2SEL qualification.
    wire media_slot3_sel_w =
        !a2bus_if.m2sel_n && a2bus_if.phi0 &&
        (a2bus_if.addr[15:7] == 9'b110000001) &&
        !slot_if.dev_select_n && slot_if.config_select_n &&
        (slot_if.slot != 3'd0) && (slot_if.card_id == MEDIA_MAILBOX_ID);
    media_mailbox_slot3 media_mailbox (
        .clk(clk_logic_w),
        .rst_n(device_reset_n_w), // Apple /RESET must not clear audio/transfer
        .apple_sel_i(media_slot3_sel_w),
        .apple_rw_n_i(a2bus_if.rw_n),
        .apple_write_strobe_i(a2bus_if.data_in_strobe),
        .apple_reg_i(a2bus_if.addr[3:0]),
        .apple_wdata_i(a2bus_if.data),
        .apple_read_o(media_apple_rd_w),
        .apple_rdata_o(media_apple_data_w),
        .spi_wr_i(media_spi_wr_w),
        .spi_wr_addr_i(media_spi_wr_addr_w),
        .spi_wr_data_i(media_spi_wr_data_w),
        .spi_rd_i(media_spi_rd_w),
        .spi_rd_addr_i(media_spi_rd_addr_w),
        .spi_rd_valid_o(media_spi_rd_valid_w),
        .spi_rd_data_o(media_spi_rd_data_w)
    );

    // Direct 44.1 kHz stereo PCM bridge (full replacement for tracker).
    // It does NOT use the DOC, native slot mailbox, or DOC SDRAM ports.
    mcu_stereo_pcm_bridge #(.PCM_AW(11)) mcu_stereo_pcm (
        .sample_tick_o(pcm_sample_tick_w),
        .clk(clk_logic_w),
        .rst_n(device_reset_n_w),
        .audio_tick_pixel_i(clk_audio_w),
        .spi_wr_i(pcm_spi_wr_w && !capture_pcm_wr_w && !video_diag_wr_w),
        .spi_wr_addr_i(pcm_spi_wr_addr_w),
        .spi_wr_data_i(pcm_spi_wr_data_w),
        .spi_rd_i(pcm_spi_rd_w && !capture_pcm_rd_w && !video_diag_rd_w),
        .spi_rd_addr_i(pcm_spi_rd_addr_w),
        .spi_rd_valid_o(playback_pcm_valid_w),
        .spi_rd_data_o(playback_pcm_data_w),
        .pcm_left_o(pcm_audio_l_w),
        .pcm_right_o(pcm_audio_r_w),
        .hdmi_peak_left_i(hdmi_meter_peak_l_w),
        .hdmi_peak_right_i(hdmi_meter_peak_r_w),
        .hdmi_clip_history_i(hdmi_meter_clip_history_w),
        .hdmi_diag_valid_i(hdmi_meter_valid_w)
    );

    `ifdef DUAL_RATE_SDRAM
    // Follow the upstream staged audio clock crossing for the MOD PCM pair.
    reg [31:0] pcm_pair_logic_r, pcm_pair_sdram_r, pcm_pair_pixel_r;
    always @(posedge clk_logic_w) begin
        if (!device_reset_n_w) pcm_pair_logic_r <= 32'd0;
        else pcm_pair_logic_r <= {pcm_audio_l_w, pcm_audio_r_w};
    end
    always @(posedge clk_sdram_w) begin
        if (!device_reset_n_w) pcm_pair_sdram_r <= 32'd0;
        else pcm_pair_sdram_r <= pcm_pair_logic_r;
    end
    always @(posedge clk_pixel_w) begin
        if (!device_reset_n_w) pcm_pair_pixel_r <= 32'd0;
        else pcm_pair_pixel_r <= pcm_pair_sdram_r;
    end
    assign {pcm_audio_l_pixel_w, pcm_audio_r_pixel_w} = pcm_pair_pixel_r;
    `else
    cdc_sampling #(.WIDTH(16)) pcm_to_hdmi_l (
        .rst_n(device_reset_n_w), .clk_fast(clk_logic_w),
        .clk_slow(clk_pixel_w), .data_in(pcm_audio_l_w),
        .data_out(pcm_audio_l_pixel_w)
    );
    cdc_sampling #(.WIDTH(16)) pcm_to_hdmi_r (
        .rst_n(device_reset_n_w), .clk_fast(clk_logic_w),
        .clk_slow(clk_pixel_w), .data_in(pcm_audio_r_w),
        .data_out(pcm_audio_r_pixel_w)
    );
    `endif

    sound_glu #(
        .ENABLE(ENSONIQ_ENABLE),
        .MB_DOC_MODE(AUDIO_MODE_MB_DOC),
        .MONO_MIX(ENSONIQ_MONO_MIX), // If true, mono mix is used instead of stereo

        // Locked after reset. Only the explicit A2FP protocol enables
        // $C03C bit 4 and oscillator RTS bit 6 as bank selectors.
        .ENABLE_128K_EXTENSION(1'b1),
        .ENABLE_MB_EXTERNAL_BANK(1'b1),
        .ENABLE_MB_128K_BANKS(1'b1)
       // .MONO_MIX(1'b1) // If true, mono mix is used instead of stereo
    ) sg (
        .a2bus_if(a2bus_if),
        .audio_mode_i(active_audio_mode_r),
        .mb_instrument_bank_i(mcu_instrument_bank_w),
        .mb_instrument_profile_i(mcu_instrument_profile_w),
        .native_slot_sel_i(native_doc_slot_w),
        .stream_lease_i(stream_lease_w),.stream_base_i(stream_base_w),
        .stream_size_i(stream_size_w),
        .stream_drained_o(stream_drained_w),

        .mb_doc_wr_i(mb_doc_wr_w),
        .mb_doc_addr_i(mb_doc_addr_w),
        .mb_doc_data_i(mb_doc_data_w),
        .mb_ram_wr_i(mb_ram_wr_w),
        .mb_ram_addr_i(mb_ram_addr_w),
        .mb_ram_data_i(mb_ram_data_w),
        .mb_ram_byte_en_i(mb_ram_byte_en_w),
        .mb_ram_ready_o(mb_ram_ready_w),

        .data_o(sg_d_w),                 
        .rd_en_o(sg_rd_w),

        .audio_l_o(sg_audio_l),               
        .audio_r_o(sg_audio_r),

.debug_osc_en_o(
    doc_osc_en_w
),

.debug_osc_mode_o(
    doc_osc_mode_w
),

.debug_osc_halt_o(
    doc_osc_halt_w
),

.debug_osc_halt_all_o(
    doc_osc_halt_all_w
),

.debug_halt_event_o(
    doc_halt_event_w
),
        .debug_halt_wtp_o(doc_halt_wtp_w),
        .debug_halt_rts_o(doc_halt_rts_w),
        .debug_swap_ca_o(doc_swap_ca_w),

.debug_mb_run_o(doc_mb_run_w),
.debug_mb_run_detail_o(doc_mb_run_detail_w),
.debug_host_ctrl_osc_o(
    doc_host_ctrl_osc_w
),

.debug_host_ctrl_data_o(
    doc_host_ctrl_data_w
),

.debug_internal_ctrl_event_o(
    doc_internal_ctrl_event_w
),

.debug_internal_ctrl_data_o(
    doc_internal_ctrl_data_w
),

.debug_mix_clip_o(
    doc_mix_clip_w
),

.debug_mix_clip_history_left_o(
    doc_mix_clip_history_left_w
),

.debug_mix_clip_history_right_o(
    doc_mix_clip_history_right_w
),

.debug_mix_clip_history_mono_o(
    doc_mix_clip_history_mono_w
),

.debug_nonzero_osc_activity_o(
    doc_nonzero_osc_activity_w
),

.debug_mixer_osc_activity_o(
    doc_mixer_osc_activity_w
),

.debug_channel_activity_o(
    doc_channel_activity_w
),

.debug_left_nonzero_history_o(
    doc_left_nonzero_history_w
),

.debug_right_nonzero_history_o(
    doc_right_nonzero_history_w
),

.debug_mem_overlap_count_o(
    doc_mem_overlap_count_w
),

.debug_mem_timeout_count_o(
    doc_fetch_timeout_count_w
),

.debug_mem_late_count_o(
    doc_mem_late_count_w
),

.debug_sound_control_o(
    glu_sound_control_w
),

.debug_128k_status_o(
    doc_128k_status_w
),
    
        .glu_mem_if(mem_ports[GLU_MEM_PORT]),
        .doc_mem_if(mem_ports[DOC_MEM_PORT]),
        .glu_wq_drops_o(glu_drops_w),
        .native_transport_busy_o(native_transport_busy_w)
    );
`else
    assign glu_drops_w = 8'd0;
    assign sg_audio_l = 16'b0;
    assign sg_audio_r = 16'b0;
    wire [7:0] doc_osc_en_w = 8'h00; // Default value when ENSONIQ is disabled
`endif

    // SuperSprite

    wire VDP_OVERLAY_SW;
    wire APPLE_VIDEO_SW;
    wire [0:7] ssp_d_w;
    wire ssp_rd;
    wire [3:0] vdp_r;
    wire [3:0] vdp_g;
    wire [3:0] vdp_b;
    wire vdp_transparent;
    wire vdp_ext_video;
    wire vdp_irq_n;
    wire [9:0] ssp_audio_w;
    wire vdp_unlocked_w;
    wire [3:0] vdp_gmode_w;
    // (rgb_*_w and scanlines_w are declared above the video pipeline)

    // The disabled SuperSprite's F18A can otherwise survive synthesis
    // through its scanline output, even with ENABLE=0.  In the IIe-only
    // experiment do not elaborate this large VDP/PSG/GPU subsystem.
    // ENABLE=1 restores the exact original instance for other builds.
    generate if (SUPERSPRITE_ENABLE) begin : gen_supersprite
    SuperSprite #(
        .ENABLE(SUPERSPRITE_ENABLE),
        .ID(SUPERSPRITE_ID),
        .FORCE_VDP_OVERLAY(SUPERSPRITE_FORCE_VDP_OVERLAY)
    ) supersprite (
        .a2bus_if(a2bus_if),
        .slot_if(slot_if),

        .data_o(ssp_d_w),
        .rd_en_o(ssp_rd),
        .irq_n_o(vdp_irq_n),

`ifdef VIDEO_FRAMEBUFFER
        // clk_logic domain, raster from scan_timer (f18a _fb variants)
        .screen_x_i(vdp_cx),
        .screen_y_i({1'b0, scanline_w}),
`else
        .screen_x_i(hdmi_x),
        .screen_y_i(hdmi_y),
`endif
        .apple_vga_r_i(ssp_apple_r_w),
        .apple_vga_g_i(ssp_apple_g_w),
        .apple_vga_b_i(ssp_apple_b_w),
        .apple_vga_active_i(ssp_apple_active_w),

        .scanlines_i(SCANLINES_ENABLE | sw_scanlines_w),

        .ssp_r_o(rgb_r_w),
        .ssp_g_o(rgb_g_w),
        .ssp_b_o(rgb_b_w),

        .scanlines_o(scanlines_w),

        .vdp_ext_video_o(vdp_ext_video),
        .vdp_unlocked_o(vdp_unlocked_w),
        .vdp_gmode_o(vdp_gmode_w),

`ifdef VIDEO_FRAMEBUFFER
        .vdp_border_r_o(vdp_border_r_w),
        .vdp_border_g_o(vdp_border_g_w),
        .vdp_border_b_o(vdp_border_b_w),
        .vdp_border_active_o(vdp_border_active_w),
`endif

        .f18a_gpu_if(f18a_gpu_if),

        .ssp_audio_o(ssp_audio_w)
    );

    end else begin : gen_no_supersprite
`ifdef VIDEO_FRAMEBUFFER
        assign vdp_border_r_w = 4'd0;
        assign vdp_border_g_w = 4'd0;
        assign vdp_border_b_w = 4'd0;
        assign vdp_border_active_w = 1'b0;
`endif
        assign ssp_d_w = 8'h00;
        assign ssp_rd = 1'b0;
        assign vdp_irq_n = 1'b1;
        assign ssp_audio_w = 10'd0;
        assign vdp_ext_video = 1'b0;
        assign vdp_unlocked_w = 1'b0;
        assign vdp_gmode_w = 4'd0;
        assign scanlines_w = SCANLINES_ENABLE | sw_scanlines_w;
        assign rgb_r_w = ssp_apple_r_w;
        assign rgb_g_w = ssp_apple_g_w;
        assign rgb_b_w = ssp_apple_b_w;
    end endgenerate

    // Mockingboard

    wire [7:0] mb_d_w;
    wire mb_rd;
    wire mb_irq_n;
    wire [9:0] mb_audio_l;
    wire [9:0] mb_audio_r;
    wire signed [15:0] mb_speech_pcm_w;
    wire signed [15:0] hybrid_speech_pcm_w;
    wire hybrid_ssi_event_valid_w,hybrid_ssi_xck_w,hybrid_ssi_powered_w;
    wire [2:0] hybrid_ssi_event_reg_w;
    wire [7:0] hybrid_ssi_event_data_w;

    // The two independent AY command streams feed the future
    // single-DOC translator. They are never PCM audio sources.
    wire mb_ay_l_wr_w, mb_ay_r_wr_w;
    wire [3:0] mb_ay_l_reg_w, mb_ay_r_reg_w;
    wire [7:0] mb_ay_l_data_w, mb_ay_r_data_w;
    wire [4:0] mb_ay_l_env_level_w, mb_ay_r_env_level_w;
    wire mb_ay_l_reset_n_w, mb_ay_r_reset_n_w;
    wire mb_fx_ay_l_w, mb_fx_ay_r_w;
    wire [23:0] mb_ay_l_channels_w, mb_ay_r_channels_w;
    wire [5:0] mb_fx_voice_mask_w;

    Mockingboard #(
        .ENABLE(MOCKINGBOARD_ENABLE | AUDIO_MODE_MB_DOC),
        .HAS_RUNTIME_ENABLE(AUDIO_MODE_MB_DOC),
        .ENABLE_SSI263(MOCKINGBOARD_SSI263_ENABLE),
        .SSI263_VOICE_PROFILE(MOCKINGBOARD_SSI263_VOICE_PROFILE),
        .SSI263_FULL_CHIP_ENABLE(MOCKINGBOARD_SSI263_FULL_CHIP_ENABLE),
        .SSI263_HYBRID_ENABLE(MOCKINGBOARD_SSI263_HYBRID_ENABLE),
        .ID(MOCKINGBOARD_ID)
    ) mockingboard (
        .a2bus_if(a2bus_if),  // use system_reset_n
        .slot_if(slot_if),
        .active_i(audio_mb_enabled_w),

        .data_o(mb_d_w),
        .rd_en_o(mb_rd),
        .irq_n_o(mb_irq_n),

        .audio_l_o(mb_audio_l),
        .audio_r_o(mb_audio_r),
        .ay_l_channels_o(mb_ay_l_channels_w),
        .ay_r_channels_o(mb_ay_r_channels_w),
        .speech_pcm_o(mb_speech_pcm_w),
        .hybrid_pcm_i(hybrid_speech_pcm_w),
        .hybrid_event_valid_o(hybrid_ssi_event_valid_w),
        .hybrid_event_reg_o(hybrid_ssi_event_reg_w),
        .hybrid_event_data_o(hybrid_ssi_event_data_w),
        .hybrid_xck_tick_o(hybrid_ssi_xck_w),
        .hybrid_powered_o(hybrid_ssi_powered_w),

        .ay_l_wr_o(mb_ay_l_wr_w),
        .ay_l_reg_o(mb_ay_l_reg_w),
        .ay_l_data_o(mb_ay_l_data_w),
        .ay_r_wr_o(mb_ay_r_wr_w),
        .ay_r_reg_o(mb_ay_r_reg_w),
        .ay_r_data_o(mb_ay_r_data_w),
        .ay_l_env_level_o(mb_ay_l_env_level_w),
        .ay_r_env_level_o(mb_ay_r_env_level_w),
        .ay_l_reset_n_o(mb_ay_l_reset_n_w),
        .ay_r_reset_n_o(mb_ay_r_reset_n_w)
    );

    // FPGA-half of P10: event journal and clock-locked PCM bridge.
    // Audio will be silent until updated BL616 P10 firmware connects.
    // The native DOC piano and AY effects do not depend on this path.
    ssi263_hybrid_bridge #(
        .PCM_DEPTH(2048),.START_WATERMARK(512),.EVENT_DEPTH(256),
        .ENABLE_PERF_COUNTERS(1'b0) // J2R10 FPGA trim: no speech UND/OVR stats
    ) ssi263_hybrid (
        .clk_i(clk_logic_w),
        .reset_n_i(device_reset_n_w),
        .audio_tick_pixel_i(clk_audio_w),
        .speech_powered_i(hybrid_ssi_powered_w),
        .xck_tick_i(hybrid_ssi_xck_w),
        .event_valid_i(hybrid_ssi_event_valid_w),
        .event_reg_i(hybrid_ssi_event_reg_w),
        .event_data_i(hybrid_ssi_event_data_w),
        .spi_wr_i(hybrid_spi_wr_w),
        .spi_wr_space_i(hybrid_spi_wr_space_w),
        .spi_wr_addr_i(hybrid_spi_wr_addr_w),
        .spi_wr_data_i(hybrid_spi_wr_data_w),
        .spi_rd_i(hybrid_spi_rd_w),
        .spi_rd_space_i(hybrid_spi_rd_space_w),
        .spi_rd_addr_i(hybrid_spi_rd_addr_w),
        .spi_rd_valid_o(hybrid_spi_rd_valid_w),
        .spi_rd_data_o(hybrid_spi_rd_data_w),
        .speech_pcm_o(hybrid_speech_pcm_w)
    );

    // MCS IRQ hook fingerprint: DOS $03FE/$03FF is installed by the
    // original $8500 MCS driver and the Holiday $4900/$49B0 drivers.
    // A later vector write disarms the tap until a matching pair appears.
    // This is passive: use the existing captured main-RAM write strobe.
    wire mcs_main_write_w = a2bus_if.data_in_strobe && !a2bus_if.rw_n &&
        !a2bus_if.m2sel_n && !a2bus_if.m2b0 && !a2mem_if.RAMWRT;
    logic mcs_vector_low_valid_r, mcs_vector_low_b0_r, mcs_driver_r;
    always_ff @(posedge clk_logic_w) begin
        if (!system_reset_n_w) begin
            mcs_vector_low_valid_r <= 1'b0;
            mcs_vector_low_b0_r <= 1'b0;
            mcs_driver_r <= 1'b0;
        end else if (mcs_main_write_w) begin
            if (a2bus_if.addr == 16'h03FE) begin
                mcs_vector_low_valid_r <= (a2bus_if.data == 8'h00 ||
                                           a2bus_if.data == 8'hB0);
                mcs_vector_low_b0_r <= a2bus_if.data == 8'hB0;
                mcs_driver_r <= 1'b0;
            end else if (a2bus_if.addr == 16'h03FF) begin
                mcs_driver_r <= mcs_vector_low_valid_r &&
                    (a2bus_if.data == 8'h49 ||
                     (a2bus_if.data == 8'h85 && !mcs_vector_low_b0_r));
                mcs_vector_low_valid_r <= 1'b0;
            end
        end
    end
    wire mcs_shadow_write_w = mcs_main_write_w &&
        (a2bus_if.addr[15:5] == 11'h018);

    wire [1:0] mb_diag_ram_w, mb_diag_request_w, mb_diag_delay_w;
    wire [3:0] mb_diag_hidden_w;
    wire [5:0] mb_trace_hidden_w;
    wire mb_trace_voice_valid_w;
    wire [47:0] mb_trace_voice_data_w;
    wire [1:0] mb_trace_publish_w;
    genvar ds;
    generate if (DEV_DIAGNOSTICS_ENABLE) begin : gen_mb_observers
    // Tap captured bus writes before the main-RAM bank filters. The bus
    // capture strobe itself is still M2SEL-qualified; this is not a new
    // electrical tap and cannot observe a write absent from that strobe.
    wire trace_shadow_addr_w = (a2bus_if.addr[15:5] == 11'h018) &&
        (a2bus_if.addr[3:0] >= 4'd8 && a2bus_if.addr[3:0] <= 4'd10);
    wire trace_vector_addr_w = a2bus_if.addr == 16'h03FE ||
        a2bus_if.addr == 16'h03FF;
    wire trace_ram_w = a2bus_if.data_in_strobe && !a2bus_if.rw_n &&
        (trace_vector_addr_w || (trace_shadow_addr_w &&
        (a2bus_if.data == 8'h00 || a2bus_if.data == 8'h0A)));
    wire trace_run_w = |doc_mb_run_w;
    wire trace_hidden_w = |mb_trace_hidden_w;
    wire [2:0] trace_ram_voice_w = a2bus_if.addr[4] ?
        (3'd3 + {1'b0,a2bus_if.addr[1:0]}) :
        {1'b0,a2bus_if.addr[1:0]};
    // Trace A2 mode 1: every accepted AY write, even in Original mode.
    // Both chips may write in one cycle: pack both in the same record.
    reg [5:0] trace_route_prev_r;
    reg [1:0] trace_reset_prev_r;
    wire [1:0] trace_reset_w = {mb_ay_r_reset_n_w,mb_ay_l_reset_n_w};
    wire trace_route_w = mb_fx_voice_mask_w != trace_route_prev_r;
    wire trace_raw_w = mb_ay_l_wr_w || mb_ay_r_wr_w ||
        trace_reset_w != trace_reset_prev_r;
    wire trace_pub_w = |mb_trace_publish_w;
    // Register observation before the trace RAM. Priority is explicit and
    // collisions are sticky in the capture header, never affect audio.
    reg trace_valid_r, trace_collision_r;
    reg [47:0] trace_data_r;
    reg [1:0] trace_mode_tag_r;
    always @(posedge clk_logic_w) begin
        if (!device_reset_n_w || !system_reset_n_w) begin
            trace_valid_r <= 1'b0;
            trace_collision_r <= 1'b0;
            trace_data_r <= 48'd0;
            trace_mode_tag_r <= 2'd0;
            trace_route_prev_r <= 6'd0;
            trace_reset_prev_r <= 2'd0;
        end else begin
            trace_mode_tag_r <= mb_trace_mode_w;
            trace_route_prev_r <= mb_fx_voice_mask_w;
            trace_reset_prev_r <= trace_reset_w;
            trace_valid_r <= 1'b0;
            trace_collision_r <= 1'b0;
            if (mb_trace_mode_w == 2'd1 || mb_trace_mode_w == 2'd2) begin
                // Combined mode adds publication/routing-only events, while
                // sharing the same packet for coincident AY writes, publication
                // and routing. No priority loss across those observation points.
                trace_valid_r <= (audio_original_w || audio_enhanced_w) &&
                    (trace_raw_w || (mb_trace_mode_w == 2'd2 &&
                     audio_enhanced_w && (trace_pub_w || trace_route_w)));
                // kind6: L/R write valid, mode, L reg/data, R reg/data,
                // actual AY bypass mask, AY reset levels, publication mask,
                // routing change, reserved.
                trace_data_r <= {4'd6,mb_ay_l_wr_w,mb_ay_r_wr_w,active_audio_mode_r,
                    mb_ay_l_reg_w,mb_ay_l_data_w,mb_ay_r_reg_w,mb_ay_r_data_w,
                    mb_fx_voice_mask_w,trace_reset_w,mb_trace_publish_w,trace_route_w,5'd0};
            end else begin
            trace_valid_r <= audio_enhanced_w &&
                (trace_run_w || mb_trace_voice_valid_w || trace_hidden_w || trace_ram_w || trace_route_w);
            trace_collision_r <= (trace_run_w && (mb_trace_voice_valid_w || trace_hidden_w || trace_ram_w)) ||
                (mb_trace_voice_valid_w && (trace_hidden_w || trace_ram_w)) ||
                (trace_hidden_w && trace_ram_w) ||
                (trace_route_w && (trace_run_w || mb_trace_voice_valid_w || trace_hidden_w || trace_ram_w));
            if (trace_run_w)
                trace_data_r <= {4'd2,3'd7,doc_mb_run_detail_w[10:8],
                    12'd0,doc_mb_run_detail_w[7:0],18'd0};
            else if (mb_trace_voice_valid_w)
                trace_data_r <= mb_trace_voice_data_w;
            else if (trace_hidden_w)
                trace_data_r <= {4'd5,38'd0,mb_trace_hidden_w};
            else if (trace_ram_w)
                trace_data_r <= {(trace_vector_addr_w ? 4'd4 : 4'd3),
                    (trace_vector_addr_w ? 3'd7 : trace_ram_voice_w),3'd7,
                    a2bus_if.addr[11:0],a2bus_if.data,14'd0,
                    mcs_driver_r,a2mem_if.RAMWRT,a2bus_if.m2b0,mcs_main_write_w};
            else if (trace_route_w)
                trace_data_r <= {4'd8,32'd0,trace_route_prev_r,mb_fx_voice_mask_w};
            end
        end
    end
    // Discard a stale pipeline packet when the SPI arm command changes mode.
    assign mb_trace_valid_w = trace_valid_r && trace_mode_tag_r == mb_trace_mode_w;
    assign mb_trace_collision_w = trace_collision_r;
    assign mb_trace_data_w = trace_data_r;
    assign mb_retrigger_status_w = {audio_enhanced_w,mcs_driver_r};
    // Independent passive totals; snapshots are taken by the SPI connector.
    // 16-bit modulo counts, clear immediately before each music test.
    for (ds=0; ds<2; ds=ds+1) begin : gen_retrigger_counts
        reg [15:0] ram_count_r, hidden_count_r, request_count_r, run_count_r, delay_count_r;
        always @(posedge clk_logic_w) begin
            if (!device_reset_n_w || !system_reset_n_w || mb_retrigger_clear_w) begin
                ram_count_r <= 16'd0;
                hidden_count_r <= 16'd0;
                request_count_r <= 16'd0;
                run_count_r <= 16'd0;
                delay_count_r <= 16'd0;
            end else if (audio_enhanced_w) begin
                if (mb_diag_ram_w[ds]) ram_count_r <= ram_count_r + 1'b1;
                if (|mb_diag_hidden_w[2*ds+:2])
                    hidden_count_r <= hidden_count_r + {14'd0,mb_diag_hidden_w[2*ds+:2]};
                if (mb_diag_request_w[ds]) request_count_r <= request_count_r + 1'b1;
                if (doc_mb_run_w[ds]) run_count_r <= run_count_r + 1'b1;
                if (mb_diag_delay_w[ds]) delay_count_r <= delay_count_r + 1'b1;
            end
        end
        assign mb_retrigger_counts_w[80*ds+:80] =
            {delay_count_r,run_count_r,request_count_r,hidden_count_r,ram_count_r};
    end
    end else begin : gen_no_mb_observers
        // Passive tap: respect the actual split slot map, M2SEL and
        // sampled Apple data strobe. DEVSEL accesses (read or write)
        // select Phasor mode; IOSEL writes carry VIA data.
        if (PHASOR_SLOT_TRACE_ENABLE) begin : gen_phasor_slot_observer
            wire selected_w = system_reset_n_w && audio_original_w &&
                a2bus_if.data_in_strobe && !a2bus_if.m2sel_n &&
                slot_if.config_select_n && slot_if.slot == 3'd4 &&
                slot_if.card_id == MOCKINGBOARD_ID;
            assign mb_trace_valid_w = selected_w &&
                (!slot_if.dev_select_n || (!slot_if.io_select_n && !a2bus_if.rw_n));
            assign mb_trace_data_w = {31'd0,!slot_if.dev_select_n,
                a2bus_if.addr[7:0],a2bus_if.data};
        end else begin : gen_no_slot_observer
            assign mb_trace_valid_w = 1'b0;
            assign mb_trace_data_w = 48'd0;
        end
        assign mb_trace_collision_w = 1'b0;
        assign mb_retrigger_counts_w = 160'd0;
        assign mb_retrigger_status_w = 2'd0;
    end endgenerate

    // Synthesize no bridge at all in normal GS mode.
    // The document/golden IIgs Sound GLU remains in sole control.
    generate
        if (AUDIO_MODE_MB_DOC) begin : gen_mb_doc_audio
            mb_doc_bridge #(
                .SUSTAIN_RES(MB_DOC_SUSTAIN_RES),
                .MULTISAMPLE_ENABLE(MB_DOC_MULTISAMPLE_ENABLE),
                .PIANO_ENVELOPE_ENABLE(MB_DOC_PIANO_ARTICULATION_ENABLE),
                .PIANO_PER_VOICE_ENABLE(1'b1),
                .REST_MUTE_ENABLE(MB_DOC_REST_MUTE_ENABLE),
                .FX_AY_BYPASS_ENABLE(MB_DOC_FX_AY_BYPASS_ENABLE && !MB_HYBRID_VOICE_ENABLE),
                .HYBRID_VOICE_ENABLE(MB_HYBRID_VOICE_ENABLE),
                .EXTERNAL_INSTRUMENT_ENABLE(1'b1),
                .A2_INSTRUMENT_ENABLE(1'b1),
                .MCS_RAM_SNOOP_ENABLE(1'b1),
                .FIXED_SUSTAIN_FLOOR(8'd64),
                .BASS_SUSTAIN_ENABLE(1'b1),
                .HYBRID_FORCE_AY_MASK(MB_HYBRID_FORCE_AY_MASK),
                .DECLICK_ENABLE(MB_DOC_DECLICK_ENABLE),
                .INSTRUMENT_PROFILES_ENABLE(1'b1),
                .COHERENT_PUBLISH_ENABLE(MB_DOC_COHERENT_PUBLISH_ENABLE)
            ) bridge (
                .clk_i(clk_logic_w),
                .reset_n_i(system_reset_n_w && audio_enhanced_w),
                .sdram_ready_i(sdram_init_complete),
                .external_instrument_i(mcu_instrument_bank_w == 2'd1 || mcu_instrument_bank_w == 2'd2),
                .instrument_a2_i(mcu_instrument_a2_w),
                .instrument_profile_i(mcu_instrument_profile_w),
                .instrument_zone_o(instrument_zone_w),
                .instrument_desc_i(instrument_desc_w),
                .phi_tick_i(a2bus_if.phi1_negedge),

                .mcs_driver_i(mcs_driver_r),
                .mcs_shadow_wr_i(mcs_shadow_write_w),
                .mcs_shadow_addr_i(a2bus_if.addr[4:0]),
                .mcs_shadow_data_i(a2bus_if.data),
                .ay_l_wr_i(mb_ay_l_wr_w),
                .ay_l_reg_i(mb_ay_l_reg_w),
                .ay_l_data_i(mb_ay_l_data_w),
                .ay_r_wr_i(mb_ay_r_wr_w),
                .ay_r_reg_i(mb_ay_r_reg_w),
                .ay_r_data_i(mb_ay_r_data_w),
                .ay_l_env_level_i(mb_ay_l_env_level_w),
                .ay_r_env_level_i(mb_ay_r_env_level_w),
                .ay_l_reset_n_i(mb_ay_l_reset_n_w),
                .ay_r_reset_n_i(mb_ay_r_reset_n_w),

                .doc_wr_o(mb_doc_wr_w),
                .doc_addr_o(mb_doc_addr_w),
                .doc_data_o(mb_doc_data_w),

                .ram_wr_o(mb_ram_wr_w),
                .ram_addr_o(mb_ram_addr_w),
                .ram_data_o(mb_ram_data_w),
                .ram_byte_en_o(mb_ram_byte_en_w),
                .ram_ready_i(mb_ram_ready_w),
                .ready_o(mb_bridge_ready_w),
                .active_voice_o(mb_active_voice_w),
                .fx_ay_l_o(mb_fx_ay_l_w),
                .fx_ay_r_o(mb_fx_ay_r_w),
                .fx_voice_mask_o(mb_fx_voice_mask_w),
                .diag_ram_attack_o(mb_diag_ram_w),
                .diag_hidden_count_o(mb_diag_hidden_w),
                .diag_restart_request_o(mb_diag_request_w),
                .diag_restart_delay_o(mb_diag_delay_w),
                .trace_hidden_o(mb_trace_hidden_w),
                .trace_voice_valid_o(mb_trace_voice_valid_w),
                .trace_voice_data_o(mb_trace_voice_data_w),
                .trace_publish_o(mb_trace_publish_w)
            );
        end else begin : gen_gs_audio_only
            assign instrument_zone_w = 4'd0;
            assign mb_doc_wr_w = 1'b0;
            assign mb_doc_addr_w = 8'h00;
            assign mb_doc_data_w = 8'h00;
            assign mb_ram_wr_w = 1'b0;
            assign mb_ram_addr_w = 21'h000000;
            assign mb_ram_data_w = 32'h00000000;
            assign mb_ram_byte_en_w = 4'h0;
            assign mb_bridge_ready_w = 1'b0;
            assign mb_active_voice_w = 3'd0;
            assign mb_fx_ay_l_w = 1'b0;
            assign mb_fx_ay_r_w = 1'b0;
            assign mb_fx_voice_mask_w = 6'b0;
            assign mb_diag_ram_w = 2'b00;
            assign mb_diag_hidden_w = 4'b0000;
            assign mb_diag_request_w = 2'b00;
            assign mb_diag_delay_w = 2'b00;
            assign mb_trace_hidden_w = 6'd0;
            assign mb_trace_voice_valid_w = 1'b0;
            assign mb_trace_voice_data_w = 48'd0;
            assign mb_trace_publish_w = 2'd0;
        end
    endgenerate

    // SuperSerial Card

    wire [7:0] ssc_d_w;
    wire ssc_rd;
    wire ssc_irq_n;
    wire ssc_rom_en;

    wire ssc_uart_rx;
    wire ssc_uart_tx;
    assign uart_tx = ssc_uart_tx;
    assign ssc_uart_rx = uart_rx;

    SuperSerial #(
        .CLOCK_SPEED_HZ(CLOCK_SPEED_HZ),
        .ENABLE(SUPERSERIAL_ENABLE),
        .IRQ_ENABLE(SUPERSERIAL_IRQ_ENABLE),
        .ID(SUPERSERIAL_ID)
    ) superserial (
        .a2bus_if(a2bus_if),
        .a2mem_if(a2mem_if),
        .slot_if(slot_if),

        .data_o(ssc_d_w),
        .rd_en_o(ssc_rd),
        .irq_n_o(ssc_irq_n),

        .rom_en_o(ssc_rom_en),
        .uart_rx_i(ssc_uart_rx),
        .uart_tx_o(ssc_uart_tx),
        .ssc_ctl_o(ssc_ctl_w)
    );

    // Uthernet II (W5100) Ethernet card

    wire [7:0] u2_d_w;
    wire u2_rd;
    wire u2_irq_n;

    // M4: do not elaborate the host-accessible W5100 backing RAM
    // when this build explicitly disables the card.
    generate if (UTHERNET2_ENABLE) begin : gen_uthernet2
        Uthernet2 #(
            .ENABLE(UTHERNET2_ENABLE),
            .ID(UTHERNET2_ID)
        ) uthernet2 (
            .a2bus_if(a2bus_if),
            .slot_if(slot_if),

            .data_o(u2_d_w),
            .rd_en_o(u2_rd),
            .irq_n_o(u2_irq_n),

            .w5100_host_wr(u2_host_wr_w),
            .w5100_host_addr(u2_host_addr_w),
            .w5100_host_wdata(u2_host_wdata_w),
            .w5100_host_rdata(u2_host_rdata_w),
            .cmd_pending_o(u2_cmd_pending_w),
            .cmd_pending_clr(u2_cmd_clr_w),
            .dbg_portb_wr_count(u2_dbg_wr_count_w),
            .dbg_portb_last_addr(u2_dbg_last_addr_w),
            .dbg_portb_last_wdata(u2_dbg_last_wdata_w)
        );
    end else begin : gen_no_uthernet2
        assign u2_d_w = 8'h00;
        assign u2_rd = 1'b0;
        assign u2_irq_n = 1'b1;
        assign u2_host_rdata_w = 8'h00;
        assign u2_cmd_pending_w = 4'b0;
        assign u2_dbg_wr_count_w = 16'b0;
        assign u2_dbg_last_addr_w = 16'b0;
        assign u2_dbg_last_wdata_w = 8'b0;
    end endgenerate

    // Data output

    wire mb_bus_rd_w = mb_rd && audio_mb_enabled_w;
    assign data_out_en_w = media_apple_rd_w || ssp_rd || mb_bus_rd_w ||
        sg_rd_w || ssc_rd || u2_rd || diskii_rd || hdd_rd || videx_rd;

    // Parallel data terms, exact original priority even on overlapping
    // virtual slot reads. Avoid cascading nine byte-wide priority muxes.
    wire [8:0] bus_read_req_w = {videx_rd,hdd_rd,diskii_rd,u2_rd,
        mb_bus_rd_w,sg_rd_w,ssp_rd,ssc_rd,media_apple_rd_w};
    wire [79:0] bus_read_data_w = {a2bus_if.data,videx_d_w,hdd_d_w,
        diskii_d_w,u2_d_w,mb_d_w,sg_d_w,ssp_d_w,ssc_d_w,media_apple_data_w};
    // One logic-clock lookahead; IO_WRITE_DATA samples after WRITE_COUNT
    // and its FSM transition, so address/slot requests have already settled.
    // Live request keeps bridge OE and bus transaction timing unchanged.
    a2_grouped_read_mux bus_read_mux(
        .clk(clk_logic_w), .rst_n(device_reset_n_w),
        .req(bus_read_req_w),.data(bus_read_data_w),.value(data_out_w));

    // Interrupts

    assign irq_n_w = (audio_mb_enabled_w ? mb_irq_n : 1'b1) &&
        vdp_irq_n && ssc_irq_n && u2_irq_n;

    // Audio

    wire speaker_audio_w;

    apple_speaker apple_speaker (
        .a2bus_if(a2bus_if),
        .enable(APPLE_SPEAKER_ENABLE | sw_apple_speaker_w),
        .speaker_o(speaker_audio_w)
    );

    // Extend all the unsigned audio signals to 13 bits
    wire [12:0] speaker_audio_ext_w = {speaker_audio_w, 12'b0};
    wire [12:0] ssp_audio_ext_w = {ssp_audio_w, 3'b0};
    wire [12:0] mb_audio_l_ext_w = {mb_audio_l, 3'b0};
    wire [12:0] mb_audio_r_ext_w = {mb_audio_r, 3'b0};

    wire signed [15:0] core_audio_l_w;
    wire signed [15:0] core_audio_r_w;

    // Combine all the audio sources into a single 16-bit signed audio signal
    // This could theoretically overflow by 1 bit and clip, but unlikely
   // assign core_audio_l_w = sg_audio_l + ssp_audio_ext_w + mb_audio_l_ext_w + speaker_audio_ext_w;
   // assign core_audio_r_w = sg_audio_r + ssp_audio_ext_w + mb_audio_r_ext_w + speaker_audio_ext_w;

    // AY sound-effect compatibility: use the already-active native YM2149
    // cores for timer-driven noise and multi-tone sweeps rather than forcing
    // sound effects through a pitched piano wavetable. Their DAC is unipolar;
    // remove DC with a 27-bit fixed-point one-pole high-pass (~33Hz at 54MHz).
    // Mask individual raw DACs before the existing stereo DC blocker.
    // Original/Shared/native personalities retain their unmodified sum.
    function automatic [9:0] masked_ay_sum(input [23:0] channels, input [2:0] mask);
        masked_ay_sum = (mask[0] ? {2'b0,channels[7:0]} : 10'd0) +
                        (mask[1] ? {2'b0,channels[15:8]} : 10'd0) +
                        (mask[2] ? {2'b0,channels[23:16]} : 10'd0);
    endfunction
    wire [9:0] mb_ay_mix_l_w = MB_HYBRID_VOICE_ENABLE && audio_enhanced_w ?
        masked_ay_sum(mb_ay_l_channels_w,mb_fx_voice_mask_w[2:0]) : mb_audio_l;
    wire [9:0] mb_ay_mix_r_w = MB_HYBRID_VOICE_ENABLE && audio_enhanced_w ?
        masked_ay_sum(mb_ay_r_channels_w,mb_fx_voice_mask_w[5:3]) : mb_audio_r;
    logic signed [26:0] ay_dc_l_q16, ay_dc_r_q16;
    wire signed [26:0] ay_hp_l_q16 =
        $signed({1'b0,mb_ay_mix_l_w,16'h0000}) - ay_dc_l_q16;
    wire signed [26:0] ay_hp_r_q16 =
        $signed({1'b0,mb_ay_mix_r_w,16'h0000}) - ay_dc_r_q16;
    always_ff @(posedge clk_logic_w or negedge system_reset_n_w) begin
        if (!system_reset_n_w) begin
            ay_dc_l_q16 <= 27'sd0;
            ay_dc_r_q16 <= 27'sd0;
        end else begin
            ay_dc_l_q16 <= ay_dc_l_q16 + (ay_hp_l_q16 >>> 18);
            ay_dc_r_q16 <= ay_dc_r_q16 + (ay_hp_r_q16 >>> 18);
        end
    end
    wire signed [15:0] mb_fx_pcm_l = 16'(ay_hp_l_q16 >>> 12);
    wire signed [15:0] mb_fx_pcm_r = 16'(ay_hp_r_q16 >>> 12);
    // Original native AY volume: measured ~-24dBFS, desired -2dBFS.
    // 201/16 = 12.5625x (+21.98dB), shifts/adds, SATURATED.
    // Limit pre-HDMI music to 18508 so the existing 45/32 gain
    // reaches ~26028 (-2dBFS). Only ORIGINAL music/FX are boosted;
    // SSI263 speech is added later, unchanged.
    function automatic signed [15:0] mb_original_ay_music_gain;
        input signed [15:0] sample;
        logic signed [31:0] extended;
        logic signed [31:0] scaled;
    begin
        extended = {{16{sample[15]}}, sample};
        scaled = ((extended <<< 7) + (extended <<< 6) +
                  (extended <<< 3) + extended) >>> 4;
        if (scaled > 32'sd18508)
            mb_original_ay_music_gain = 16'sd18508;
        else if (scaled < -32'sd18508)
            mb_original_ay_music_gain = -16'sd18508;
        else
            mb_original_ay_music_gain = scaled[15:0];
    end
    endfunction

    // Widen before gain to avoid 16-bit wraparound; compensate for the
    // downstream music HDMI 8x gain only in MB-DOC mode. A value of 3
    // targets the measured ~9.3dB shortfall in voice2.wav relative to
    // -2dBFS without touching piano/FX gain. Final HDMI limiter remains.
    wire signed [31:0] mb_speech_gain_w =
        $signed(mb_speech_pcm_w) * MB_SPEECH_GAIN_NUM;
    wire signed [31:0] mb_speech_pre_mix_w = audio_native_w ? 32'sd0 :
        audio_enhanced_w ? (mb_speech_gain_w >>> 3) : mb_speech_gain_w;
    wire signed [15:0] mb_speech_mix_w =
        (mb_speech_pre_mix_w > 32'sd32767) ? 16'sh7FFF :
        (mb_speech_pre_mix_w < -32'sd32768) ? 16'sh8000 :
        mb_speech_pre_mix_w[15:0];
    // M4-P2D2: pipeline the feed-forward mixer, not the AY DC feedback.
    // Capture all parallel sources and route predicates on the same edge.
    reg signed [15:0] p2d2_fx_l_r, p2d2_fx_r_r;
    reg [15:0] p2d2_doc_l_r, p2d2_doc_r_r;
    reg signed [15:0] p2d2_speech_s1_r;
    reg p2d2_enhanced_r, p2d2_original_r, p2d2_shared_r;
    reg p2d2_fx_sel_l_r, p2d2_fx_sel_r_r;
    reg signed [15:0] p2d2_music_l_r, p2d2_music_r_r, p2d2_speech_s2_r;

    // In Shared, combine the native DOC and real AY PSG at unity before
    // HDMI's native +3dB calibration. Enhanced remains exactly M641.
    wire signed [16:0] shared_pcm_l_w =
        $signed({p2d2_doc_l_r[15],p2d2_doc_l_r}) +
        $signed({p2d2_fx_l_r[15],p2d2_fx_l_r});
    wire signed [16:0] shared_pcm_r_w =
        $signed({p2d2_doc_r_r[15],p2d2_doc_r_r}) +
        $signed({p2d2_fx_r_r[15],p2d2_fx_r_r});
    wire signed [15:0] shared_mix_l_w =
        shared_pcm_l_w > 17'sd32767 ? 16'sh7FFF :
        shared_pcm_l_w < -17'sd32768 ? 16'sh8000 : shared_pcm_l_w[15:0];
    wire signed [15:0] shared_mix_r_w =
        shared_pcm_r_w > 17'sd32767 ? 16'sh7FFF :
        shared_pcm_r_w < -17'sd32768 ? 16'sh8000 : shared_pcm_r_w[15:0];

    // Preserve the P4 DOC/native-AY FX selector and its calibrated
    // downstream 8x HDMI gain (-2 dBFS ceiling). Mix speech upstream of
    // audio_out at 1/8 amplitude in MB_DOC mode to compensate for that gain.
    // This avoids applying an unintended second 8x boost to P5 speech.
    wire signed [15:0] enhanced_doc_l_w =
        $signed(p2d2_doc_l_r) >>> MB_DOC_MUSIC_ATTENUATION_SHIFT;
    wire signed [15:0] enhanced_doc_r_w =
        $signed(p2d2_doc_r_r) >>> MB_DOC_MUSIC_ATTENUATION_SHIFT;
    // At the default shifts, the two signed 16-bit terms have a combined
    // worst-case magnitude <= 24576, so this sum cannot wrap.
    wire signed [16:0] hybrid_sum_l_w =
        $signed({enhanced_doc_l_w[15],enhanced_doc_l_w}) +
        ($signed({p2d2_fx_l_r[15],p2d2_fx_l_r}) >>> MB_HYBRID_FX_ATTENUATION_SHIFT);
    wire signed [16:0] hybrid_sum_r_w =
        $signed({enhanced_doc_r_w[15],enhanced_doc_r_w}) +
        ($signed({p2d2_fx_r_r[15],p2d2_fx_r_r}) >>> MB_HYBRID_FX_ATTENUATION_SHIFT);
    wire signed [15:0] hybrid_music_l_w = hybrid_sum_l_w > 17'sd32767 ? 16'sh7fff :
        hybrid_sum_l_w < -17'sd32768 ? 16'sh8000 : hybrid_sum_l_w[15:0];
    wire signed [15:0] hybrid_music_r_w = hybrid_sum_r_w > 17'sd32767 ? 16'sh7fff :
        hybrid_sum_r_w < -17'sd32768 ? 16'sh8000 : hybrid_sum_r_w[15:0];
    wire signed [15:0] mb_music_base_l_w =
        p2d2_enhanced_r ? (MB_HYBRID_VOICE_ENABLE ? hybrid_music_l_w :
                           (p2d2_fx_sel_l_r ? p2d2_fx_l_r : enhanced_doc_l_w)) :
        p2d2_original_r ? mb_original_ay_music_gain(p2d2_fx_l_r) :
        p2d2_shared_r ? shared_mix_l_w : p2d2_doc_l_r;
    wire signed [15:0] mb_music_base_r_w =
        p2d2_enhanced_r ? (MB_HYBRID_VOICE_ENABLE ? hybrid_music_r_w :
                           (p2d2_fx_sel_r_r ? p2d2_fx_r_r : enhanced_doc_r_w)) :
        p2d2_original_r ? mb_original_ay_music_gain(p2d2_fx_r_r) :
        p2d2_shared_r ? shared_mix_r_w : p2d2_doc_r_r;
    always @(posedge clk_logic_w) begin
        if (!device_reset_n_w) begin
            p2d2_fx_l_r <= 0; p2d2_fx_r_r <= 0;
            p2d2_doc_l_r <= 0; p2d2_doc_r_r <= 0;
            p2d2_speech_s1_r <= 0;
            p2d2_enhanced_r <= 0; p2d2_original_r <= 0; p2d2_shared_r <= 0;
            p2d2_fx_sel_l_r <= 0; p2d2_fx_sel_r_r <= 0;
            p2d2_music_l_r <= 0; p2d2_music_r_r <= 0; p2d2_speech_s2_r <= 0;
        end else begin
            p2d2_fx_l_r <= mb_fx_pcm_l; p2d2_fx_r_r <= mb_fx_pcm_r;
            // Suppress stale DOC oscillators during an external bank restart.
            p2d2_doc_l_r <= audio_enhanced_w && (mcu_instrument_bank_w != 0) && !mb_bridge_ready_w ? 16'd0 : sg_audio_l;
            p2d2_doc_r_r <= audio_enhanced_w && (mcu_instrument_bank_w != 0) && !mb_bridge_ready_w ? 16'd0 : sg_audio_r;
            p2d2_speech_s1_r <= mb_speech_mix_w;
            p2d2_enhanced_r <= audio_enhanced_w;
            p2d2_original_r <= audio_original_w;
            p2d2_shared_r <= audio_shared_w;
            p2d2_fx_sel_l_r <= mb_fx_ay_l_w; p2d2_fx_sel_r_r <= mb_fx_ay_r_w;
            p2d2_music_l_r <= mb_music_base_l_w;
            p2d2_music_r_r <= mb_music_base_r_w;
            p2d2_speech_s2_r <= p2d2_speech_s1_r;
        end
    end

    wire signed [16:0] mb_speech_sum_l_w =
        $signed({p2d2_music_l_r[15], p2d2_music_l_r}) +
        $signed({p2d2_speech_s2_r[15], p2d2_speech_s2_r});
    wire signed [16:0] mb_speech_sum_r_w =
        $signed({p2d2_music_r_r[15], p2d2_music_r_r}) +
        $signed({p2d2_speech_s2_r[15], p2d2_speech_s2_r});
    assign core_audio_l_w =
        (mb_speech_sum_l_w > 17'sd32767) ? 16'sh7FFF :
        (mb_speech_sum_l_w < -17'sd32768) ? 16'sh8000 :
        mb_speech_sum_l_w[15:0];
    assign core_audio_r_w =
        (mb_speech_sum_r_w > 17'sd32767) ? 16'sh7FFF :
        (mb_speech_sum_r_w < -17'sd32768) ? 16'sh8000 :
        mb_speech_sum_r_w[15:0];

//    wire signed [15:0] sg_mono_w = (sg_audio_l >>> 1) + (sg_audio_r >>> 1);

//    assign core_audio_l_w = sg_mono_w;
//    assign core_audio_r_w = sg_mono_w;



    // CDC to shift audio to the pixel clock domain from the logic clock domain

`ifdef DUAL_RATE_SDRAM
    // Audio CDC: 54 MHz (CLKDIV2) -> 108 MHz (PLL CLKOUT) -> 27 MHz (PLL CLKOUTD)
    //
    // Stage 1: 54->108 MHz is safe because CLKDIV2 guarantees every 54 MHz edge
    //          IS a 108 MHz edge. The 108 MHz register captures stable data.
    // Stage 2: 108->27 MHz is safe because both come from the same PLL
    //          (CLKOUT and CLKOUTD), with PLL-guaranteed phase alignment.
    //
    // A direct 54->27 MHz cdc_sampling would be broken here because CLKDIV2
    // output (54 MHz) and PLL CLKOUTD (27 MHz) don't have a PLL-guaranteed
    // phase relationship — their alignment depends on the asynchronous
    // CLKDIV2 RESETN timing. (See the identical structure in the GS board.)

    // Register the 4-input adder result to break the timing path
    reg signed [15:0] core_audio_l_r, core_audio_r_r;
    always @(posedge clk_logic_w) begin
        core_audio_l_r <= core_audio_l_w;
        core_audio_r_r <= core_audio_r_w;
    end

    // Stage 1: 54 MHz -> 108 MHz (CLKDIV2 alignment guarantee)
    reg signed [15:0] audio_l_sdram_r, audio_r_sdram_r;
    always @(posedge clk_sdram_w) begin
        audio_l_sdram_r <= core_audio_l_r;
        audio_r_sdram_r <= core_audio_r_r;
    end

    // Stage 2: 108 MHz -> 27 MHz (PLL CLKOUT/CLKOUTD phase guarantee)
    reg [15:0] cdc_audio_l, cdc_audio_r;
    always @(posedge clk_pixel_w) begin
        cdc_audio_l <= audio_l_sdram_r;
        cdc_audio_r <= audio_r_sdram_r;
    end
`else
    wire [15:0] cdc_audio_l;
    wire [15:0] cdc_audio_r;

    cdc_sampling #(
        .WIDTH(16)
    ) audio_cdc_left (
        .rst_n(device_reset_n_w),
        .clk_fast(clk_logic_w),
        .clk_slow(clk_pixel_w),
        .data_in(core_audio_l_w),
        .data_out(cdc_audio_l)
    );

    cdc_sampling #(
        .WIDTH(16)
    ) audio_cdc_right (
        .rst_n(device_reset_n_w),
        .clk_fast(clk_logic_w),
        .clk_slow(clk_pixel_w),
        .data_in(core_audio_r_w),
        .data_out(cdc_audio_r)
    );
`endif

    localparam [31:0] aflt_rate = 7_056_000;
    localparam [39:0] acx  = 4258969;
    localparam  [7:0] acx0 = 3;
    localparam  [7:0] acx1 = 3;
    localparam  [7:0] acx2 = 1;
    localparam [23:0] acy0 = -24'd6216759;
    localparam [23:0] acy1 =  24'd6143386;
    localparam [23:0] acy2 = -24'd2023767;

    localparam AUDIO_RATE = 44100;
    localparam AUDIO_BIT_WIDTH = 16;
    audio_timing #(
        .CLK_RATE(CLOCK_SPEED_HZ / 2),
        .AUDIO_RATE(AUDIO_RATE)
    ) audio_timing (
        .reset(~device_reset_n_w),
        .clk(clk_pixel_w),
        .audio_clk(clk_audio_w),
        .i2s_bclk(),
        .i2s_lrclk(),
        .i2s_data_shift_strobe(),
        .i2s_data_load_strobe()
    );

    // Raw 16-bit signed PCM produced by audio_out.
wire [15:0] audio_sample_word_raw[1:0];

// Final level-adjusted PCM sent only to HDMI.
wire [15:0] audio_sample_word[1:0];

    audio_out #(
        .CLK_RATE(CLOCK_SPEED_HZ / 2),
        // Fixed filter coefficients; 14.112 MHz increment < 27 MHz clock.
        // The accumulator always inserts an idle edge between filter strobes.
        .PIPELINE_IIR_X(1),
        .AUDIO_RATE(AUDIO_RATE)
    ) audio_out
    (
        .reset(~device_reset_n_w),
        .clk(clk_pixel_w),

        .flt_rate(aflt_rate),
        .cx(acx),
        .cx0(acx0),
        .cx1(acx1),
        .cx2(acx2),
        .cy0(acy0),
        .cy1(acy1),
        .cy2(acy2),

        .is_signed(1'b1),
        .core_l(cdc_audio_l),
        .core_r(cdc_audio_r),

        .audio_clk(clk_audio_w),
.audio_l(audio_sample_word_raw[0]),
.audio_r(audio_sample_word_raw[1])
    );

    // -------------------------------------------------------------
    // HDMI-only +3 dB output gain with signed saturation.
    //
    // DOC5503, Sound GLU, and audio_out remain unchanged.
    // Gain = 45 / 32 = 1.40625 = +2.96125 dB.
    // Two identical DOC oscillators per PCM channel provide
    // the other x2, so paired PCM retains the previous total
    // gain of 45 / 16 while dense native mixes gain 6.02 dB
    // of final HDMI headroom.
    // -------------------------------------------------------------

    function automatic signed [15:0] hdmi_gain_plus_3db;
        input signed [15:0] sample;
        logic signed [21:0] sample_ext;
        logic signed [21:0] product;
        logic signed [21:0] scaled;
    begin
        sample_ext = {{6{sample[15]}}, sample};

        // product = sample * 45
        product = (sample_ext <<< 5)
                + (sample_ext <<< 3)
                + (sample_ext <<< 2)
                +  sample_ext;

        // Divide by 32 with symmetric rounding.
        if (product >= 22'sd0)
            scaled = (product + 22'sd16) >>> 5;
        else
            scaled = -(((-product) + 22'sd16) >>> 5);

        // Saturate instead of allowing signed wraparound.
        if (scaled > 22'sd32767)
            hdmi_gain_plus_3db = 16'sh7FFF;
        else if (scaled < -22'sd32768)
            hdmi_gain_plus_3db = 16'sh8000;
        else
            hdmi_gain_plus_3db = scaled[15:0];
    end
    endfunction

    // Report whether the unchanged +2.961 dB calculation would require
    // its final signed clamp. This duplicates only the diagnostic decision;
    // the audio samples still pass through hdmi_gain_plus_3db above.
    function automatic hdmi_gain_would_saturate;
        input signed [15:0] sample;
        logic signed [21:0] sample_ext;
        logic signed [21:0] product;
        logic signed [21:0] scaled;
    begin
        sample_ext = {{6{sample[15]}}, sample};

        product = (sample_ext <<< 5)
                + (sample_ext <<< 3)
                + (sample_ext <<< 2)
                +  sample_ext;

        if (product >= 22'sd0)
            scaled = (product + 22'sd16) >>> 5;
        else
            scaled = -(((-product) + 22'sd16) >>> 5);

        hdmi_gain_would_saturate =
            (scaled > 22'sd32767) ||
            (scaled < -22'sd32768);
    end
    endfunction

    // The first Apple IIe/MB-DOC recording peaked at approximately -17.24
    // dBFS with the normal 45/32 (+3 dB) HDMI gain. A gain of 8x directly
    // on the raw PCM adds 15.05 dB relative to that baseline, making the
    // recorded peak approximately -2.19 dBFS without distorting the native
    // six-oscillator waveform. Clamp exceptional transients at -2 dBFS.
    // The original +3 dB path remains unchanged for non-MB-DOC builds.
    function automatic signed [15:0] mb_doc_gain_minus_2db;
        input signed [15:0] sample;
        logic signed [19:0] scaled;
    begin
        scaled = $signed({{4{sample[15]}},sample}) <<< 3;
        if (scaled > 20'sd26028)
            mb_doc_gain_minus_2db = 16'sd26028;
        else if (scaled < -20'sd26028)
            mb_doc_gain_minus_2db = -16'sd26028;
        else
            mb_doc_gain_minus_2db = scaled[15:0];
    end
    endfunction

    function automatic mb_doc_gain_would_limit;
        input signed [15:0] sample;
        logic signed [19:0] scaled;
    begin
        scaled = $signed({{4{sample[15]}},sample}) <<< 3;
        mb_doc_gain_would_limit =
            (scaled > 20'sd26028) || (scaled < -20'sd26028);
    end
    endfunction

    // Original mode retains the existing 45/32 (+3dB) output
    // calibration, but clamps the final mix at -2dBFS. This does NOT
    // multiply SSI263 speech again, unlike the Enhanced DOC 8x path.
    function automatic signed [15:0] mb_original_final_minus_2db;
        input signed [15:0] sample;
        logic signed [15:0] gained;
    begin
        gained = hdmi_gain_plus_3db(sample);
        if (gained > 16'sd26028)
            mb_original_final_minus_2db = 16'sd26028;
        else if (gained < -16'sd26028)
            mb_original_final_minus_2db = -16'sd26028;
        else
            mb_original_final_minus_2db = gained;
    end
    endfunction

    function automatic mb_original_gain_would_limit;
        input signed [15:0] sample;
    begin
        mb_original_gain_would_limit =
            (sample > 16'sd18508) || (sample < -16'sd18508);
    end
    endfunction

    // M4-P2D: register the mode in the related 27 MHz pixel domain.
    // Keep the 54 MHz ownership controls unchanged. This direct registered
    // transfer is timed by STA for Standard; revisit for DualRate.
    reg [1:0] hdmi_mode_pixel_r;
    always @(posedge clk_pixel_w) begin
        if (!device_reset_n_w) hdmi_mode_pixel_r <= 2'd0;
        else hdmi_mode_pixel_r <= active_audio_mode_r;
    end
    wire hdmi_enhanced_w = AUDIO_MODE_MB_DOC && (hdmi_mode_pixel_r == 2'd0);
    wire hdmi_original_w = AUDIO_MODE_MB_DOC && (hdmi_mode_pixel_r == 2'd1);

    wire hdmi_gain_clip_w = hdmi_enhanced_w ?
        (mb_doc_gain_would_limit($signed(audio_sample_word_raw[0])) ||
         mb_doc_gain_would_limit($signed(audio_sample_word_raw[1]))) :
        hdmi_original_w ?
        (mb_original_gain_would_limit($signed(audio_sample_word_raw[0])) ||
         mb_original_gain_would_limit($signed(audio_sample_word_raw[1]))) :
        (hdmi_gain_would_saturate($signed(audio_sample_word_raw[0])) ||
         hdmi_gain_would_saturate($signed(audio_sample_word_raw[1])));

    // One-second HDMI post-gain clipping history. Capture clipping only on
    // the 44.1 kHz audio sample strobe, then collapse each 125 ms slice to
    // one activity bit. Bit 0 is newest and bit 7 is oldest.
    localparam int HDMI_CLIP_HISTORY_SLICE_CYCLES =
        (CLOCK_SPEED_HZ / 2) / 8;
    localparam int HDMI_CLIP_HISTORY_COUNTER_WIDTH =
        $clog2(HDMI_CLIP_HISTORY_SLICE_CYCLES);

    logic [HDMI_CLIP_HISTORY_COUNTER_WIDTH-1:0]
        hdmi_clip_history_counter_r;
    logic hdmi_clip_history_pending_r;
    logic [7:0] hdmi_clip_history_r;

    wire pcm_hdmi_mix_over_peak_w;
    reg hdmi_gain_clip_stage_r, hdmi_final_clip_r;
    reg hdmi_tick_stage_r, hdmi_tick_final_r;
    wire hdmi_clip_sample_event_w = hdmi_tick_final_r && hdmi_final_clip_r;

    always_ff @(posedge clk_pixel_w) begin
        if (!device_reset_n_w) begin
            hdmi_clip_history_counter_r <= '0;
            hdmi_clip_history_pending_r <= 1'b0;
            hdmi_clip_history_r <= 8'h00;
        end else if (hdmi_clip_history_counter_r ==
                     HDMI_CLIP_HISTORY_SLICE_CYCLES - 1) begin
            hdmi_clip_history_counter_r <= '0;
            hdmi_clip_history_r <= {
                hdmi_clip_history_r[6:0],
                hdmi_clip_history_pending_r ||
                    hdmi_clip_sample_event_w
            };
            hdmi_clip_history_pending_r <= 1'b0;
        end else begin
            hdmi_clip_history_counter_r <=
                hdmi_clip_history_counter_r + 1'b1;

            if (hdmi_clip_sample_event_w)
                hdmi_clip_history_pending_r <= 1'b1;
        end
    end

    // Existing calibrated DOC/MB/SSI path. Remains bit-for-bit identical
    // when the new MOD stream is stopped (PCM zeros).
    wire signed [15:0] audio_core_gained_l_w, audio_core_gained_r_w;
    assign audio_core_gained_l_w = hdmi_enhanced_w ?
        mb_doc_gain_minus_2db($signed(audio_sample_word_raw[0])) :
        hdmi_original_w ?
        mb_original_final_minus_2db($signed(audio_sample_word_raw[0])) :
        hdmi_gain_plus_3db($signed(audio_sample_word_raw[0]));

    assign audio_core_gained_r_w = hdmi_enhanced_w ?
        mb_doc_gain_minus_2db($signed(audio_sample_word_raw[1])) :
        hdmi_original_w ?
        mb_original_final_minus_2db($signed(audio_sample_word_raw[1])) :
        hdmi_gain_plus_3db($signed(audio_sample_word_raw[1]));


    // Capture the exact native/MOD stereo pair at the original sample strobe.
    // The delayed output strobe is used only by HDMI and its diagnostics.
    // P3A: sample the C030 speaker independently of audio personality gain.
    // Two-flop single-bit CDC; one-pole DC removal at the HDMI sample rate.
    // 4096 PCM step, nominal steady square-wave peak about -24 dBFS.
    (* async_reg = "true" *) reg speaker_sync1_r, speaker_sync2_r;
    reg signed [21:0] speaker_dc_q8_r;
    wire signed [21:0] speaker_input_q8_w = speaker_sync2_r ? 22'sd1048576 : 22'sd0;
    wire signed [21:0] speaker_hp_q8_w = speaker_input_q8_w - speaker_dc_q8_r;
    reg signed [15:0] hdmi_speaker_r;
    always @(posedge clk_pixel_w) begin
        if (!device_reset_n_w) begin
            speaker_sync1_r <= 1'b0;
            speaker_sync2_r <= 1'b0;
            speaker_dc_q8_r <= 22'sd0;
            hdmi_speaker_r <= 16'sd0;
        end else begin
            speaker_sync1_r <= speaker_audio_w;
            speaker_sync2_r <= speaker_sync1_r;
            if (clk_audio_w) begin
                speaker_dc_q8_r <= speaker_dc_q8_r + (speaker_hp_q8_w >>> 8);
                hdmi_speaker_r <= 16'((speaker_hp_q8_w + (speaker_hp_q8_w < 0 ? 22'sd255 : 22'sd0)) >>> 8);
            end
        end
    end

    reg signed [15:0] hdmi_gain_l_r, hdmi_gain_r_r;
    reg signed [15:0] hdmi_mod_l_r, hdmi_mod_r_r;
    wire signed [15:0] hdmi_mix_l_w, hdmi_mix_r_w;
    reg signed [15:0] hdmi_final_l_r, hdmi_final_r_r;
    always @(posedge clk_pixel_w) begin
        if (!device_reset_n_w) begin
            hdmi_tick_stage_r <= 1'b0;
            hdmi_tick_final_r <= 1'b0;
            hdmi_gain_l_r <= 16'sd0;
            hdmi_gain_r_r <= 16'sd0;
            hdmi_mod_l_r <= 16'sd0;
            hdmi_mod_r_r <= 16'sd0;
            hdmi_gain_clip_stage_r <= 1'b0;
            hdmi_final_l_r <= 16'sd0;
            hdmi_final_r_r <= 16'sd0;
            hdmi_final_clip_r <= 1'b0;
        end else begin
            hdmi_tick_stage_r <= clk_audio_w;
            hdmi_tick_final_r <= hdmi_tick_stage_r;
            if (clk_audio_w) begin
                hdmi_gain_l_r <= audio_core_gained_l_w;
                hdmi_gain_r_r <= audio_core_gained_r_w;
                hdmi_mod_l_r <= $signed(pcm_audio_l_pixel_w);
                hdmi_mod_r_r <= $signed(pcm_audio_r_pixel_w);
                hdmi_gain_clip_stage_r <= hdmi_gain_clip_w;
            end
            if (hdmi_tick_stage_r) begin
                hdmi_final_l_r <= hdmi_mix_l_w;
                hdmi_final_r_r <= hdmi_mix_r_w;
                hdmi_final_clip_r <= hdmi_gain_clip_stage_r || pcm_hdmi_mix_over_peak_w;
            end
        end
    end
    // Capture the calibrated local core path only, before adding MCU PCM.
    // It includes DOC/AY/SSI but excludes incoming radio and MCU MOD audio.
    mcu_audio_capture a7_capture (
        .pixel_clk(clk_pixel_w), .logic_clk(clk_logic_w), .rst_n(device_reset_n_w),
        .sample_valid_i(hdmi_tick_stage_r), .sample_l_i(hdmi_gain_l_r), .sample_r_i(hdmi_gain_r_r),
        .spi_wr_i(capture_pcm_wr_w), .spi_wr_addr_i(pcm_spi_wr_addr_w), .spi_wr_data_i(pcm_spi_wr_data_w),
        .spi_rd_i(capture_pcm_rd_w), .spi_rd_addr_i(pcm_spi_rd_addr_w),
        .spi_rd_valid_o(capture_pcm_valid_w), .spi_rd_data_o(capture_pcm_data_w)
    );
    assign audio_sample_word[0] = hdmi_final_l_r;
    assign audio_sample_word[1] = hdmi_final_r_r;

    // M3 experimental output balance: the BL616's post-HxCMOD limiter
    // already calibrates MOD PCM to -2 dBFS. Do not halve it again here.
    // Preserve native/DOC/AY/SSI output bit-for-bit when MOD is silent.
    // Bound the combined sample peak and surface overlap overrange via
    // the pre-existing HDMI clip-history diagnostic. This is a hard peak
    // guard, NOT a transparent lookahead compressor; overlapping loud
    // sources may require master bus gain management in a later stage.
    // P3A: three-source wide signed sum; preserve Beta 1 bypass when
    // both auxiliary sources are silent. No intermediate 16-bit clipping.
    wire p3_aux_present_w = (hdmi_mod_l_r != 0) ||
        (hdmi_mod_r_r != 0) || (hdmi_speaker_r != 0);
    wire signed [17:0] p3_sum_l_w =
        $signed({{2{hdmi_gain_l_r[15]}},hdmi_gain_l_r}) +
        $signed({{2{hdmi_mod_l_r[15]}},hdmi_mod_l_r}) +
        $signed({{2{hdmi_speaker_r[15]}},hdmi_speaker_r});
    wire signed [17:0] p3_sum_r_w =
        $signed({{2{hdmi_gain_r_r[15]}},hdmi_gain_r_r}) +
        $signed({{2{hdmi_mod_r_r[15]}},hdmi_mod_r_r}) +
        $signed({{2{hdmi_speaker_r[15]}},hdmi_speaker_r});
    function automatic signed [15:0] p3_limit_peak(input signed [17:0] sample);
        if (sample > 18'sd26028) p3_limit_peak = 16'sd26028;
        else if (sample < -18'sd26028) p3_limit_peak = -16'sd26028;
        else p3_limit_peak = sample[15:0];
    endfunction
    assign hdmi_mix_l_w = p3_aux_present_w ? p3_limit_peak(p3_sum_l_w) : hdmi_gain_l_r;
    assign hdmi_mix_r_w = p3_aux_present_w ? p3_limit_peak(p3_sum_r_w) : hdmi_gain_r_r;
    assign pcm_hdmi_mix_over_peak_w = p3_aux_present_w &&
        ((p3_sum_l_w > 18'sd26028) || (p3_sum_l_w < -18'sd26028) ||
         (p3_sum_r_w > 18'sd26028) || (p3_sum_r_w < -18'sd26028));


    // One-second post-mix stereo sample-peak and clip snapshot, transferred
    // pixel->logic clock only once per second for infrequent MCU reporting.
    // No modification of the HDMI PCM samples, audio-rate DSP or SPI6 FIFO.
    generate if (DEV_DIAGNOSTICS_ENABLE) begin : gen_hdmi_meter
    hdmi_mix_meter #(.SAMPLE_RATE(AUDIO_RATE)) hdmi_mix_meter_inst (
        .clk_pixel_i(clk_pixel_w),
        .clk_logic_i(clk_logic_w),
        .reset_n_i(device_reset_n_w),
        .sample_tick_i(hdmi_tick_final_r),
        .sample_l_i($signed(audio_sample_word[0])),
        .sample_r_i($signed(audio_sample_word[1])),
        .clip_history_i(hdmi_clip_history_r),
        .peak_l_o(hdmi_meter_peak_l_w),
        .peak_r_o(hdmi_meter_peak_r_w),
        .clip_history_o(hdmi_meter_clip_history_w),
        .valid_o(hdmi_meter_valid_w)
    );
    end else begin : gen_no_hdmi_meter
        assign hdmi_meter_peak_l_w = 16'd0;
        assign hdmi_meter_peak_r_w = 16'd0;
        assign hdmi_meter_clip_history_w = 8'd0;
        assign hdmi_meter_valid_w = 1'b0;
    end endgenerate

    // HDMI

    wire scanline_en = scanlines_w && hdmi_y[0];

    reg show_debug_overlay_r = 1'b0;

    wire [7:0] debug_r_w;
    wire [7:0] debug_g_w;
    wire [7:0] debug_b_w;

`ifdef VIDEO_FRAMEBUFFER
    // FB A1: physically bypass the old two-row DOC debug overlay.
    // Match DebugOverlay's two clk_pixel pipeline registers exactly so
    // HDMI alignment and startup blanking remain unchanged.
    reg [23:0] fb_rgb_pass_s1_r, fb_rgb_pass_s2_r;
    always @(posedge clk_pixel_w) begin
        if (!device_reset_n_w) begin
            fb_rgb_pass_s1_r <= 24'd0;
            fb_rgb_pass_s2_r <= 24'd0;
        end else begin
            fb_rgb_pass_s1_r <= fb_seen_frame_pix_r ?
                {fb_r_w, fb_g_w, fb_b_w} : 24'd0;
            fb_rgb_pass_s2_r <= fb_rgb_pass_s1_r;
        end
    end
    assign {debug_r_w, debug_g_w, debug_b_w} = fb_rgb_pass_s2_r;
`else
    DebugOverlay #(
        .VERSION(`BUILD_DATETIME),  // 14-digit timestamp version
        .ENABLE(1'b0),  // M6.3: remove critical-path debug overlay from synthesis
        .NUM_BITS_FIELDS(4),
        .X_OFFSET(24),
        .Y_OFFSET(19)
    ) debug_overlay (
        .clk_i          (clk_pixel_w),
        .reset_n (device_reset_n_w),
        .enable_i(FORCE_DEBUG_OVERLAY ? 1'b1 : show_debug_overlay_r),

        // MCU/BL616 debug instrumentation: 5 scratch regs (0x07,0x0C-0x0F) the
        // firmware writes over SPI. hex[0]=stage, [1]=btn-lo, [2]=btn-hi,
        // [3]=event counter (heartbeat), [4]=status flags.
`ifdef VIDEO_FRAMEBUFFER
        // Framebuffer diagnostics: overlay shows the glitch counters live.
        // hex[0]=fw stage, [1]=heartbeat, [2]=CAPTURED AUX/SHR WRITES
        // (rolling; frozen while an SHR game draws = writes not reaching
        // the bus capture), [3]=CAPTURED M2B0 WRITES (IIgs bank-E1 style),
        // [4]=line not ready, [5]=max line lag, [6]=shadow write-queue
        // drops, [7]=GLU write-queue drops.
        .hex_values ({
            mcu_scratch_w[7:0],
            mcu_scratch_w[31:24],
            aux_wr_cnt_w,
            m2b0_wr_cnt_w,
            fb_dbg_line_not_ready_w,
            fb_dbg_line_lag_max_w,
            wq_drops_w,
            glu_drops_w
        }),
`else
        .hex_values ({
           // mcu_scratch_w[7:0],     // scratch0: firmware stage code
           // mcu_scratch_w[15:8],    // scratch1: XInput button low byte
           // mcu_scratch_w[23:16],   // scratch2: XInput button high byte
           // mcu_scratch_w[31:24],   // scratch3: event/heartbeat counter
           // mcu_scratch_w[39:32],   // scratch4: status flag bits
            {2'b0, doc_osc_mode_w[0], 2'b0, doc_osc_mode_w[1]},
            {2'b0, doc_osc_mode_w[2], 2'b0, doc_osc_mode_w[3]},
            {2'b0, doc_osc_mode_w[4], 2'b0, doc_osc_mode_w[5]}, 
            {2'b0, doc_osc_mode_w[6], 2'b0, doc_osc_mode_w[7]},
            doc_osc_en_w,
            doc_mix_clip_w,
            glu_sound_control_w,
            // 128K protocol status: $10 locked, $11 unlocked,
            // $13 unlocked with bank 1 populated.
            doc_128k_status_w
        }),
`endif

        .hex_values_2 ({
            // DOC channel-address mask from the last 125 ms slice.
            doc_channel_activity_w[15:8],
            doc_channel_activity_w[7:0],

            // One-second nonzero completed-mix histories.
            doc_left_nonzero_history_w,
            doc_right_nonzero_history_w,

            // Retain the most recent host control-write trace.
            doc_host_ctrl_osc_w,
            doc_host_ctrl_data_w,

            // Retain the two read-path diagnostics that ruled out
            // waveform timeout and late-response ownership loss.
            doc_fetch_timeout_count_w,
            doc_mem_late_count_w
        }),



        // Bit row 0 = what the FPGA + firmware think the MCU is doing:
        //   bit0 = mcu_ready (FPGA saw MCU register traffic), bit1 = standalone
        //   (watchdog fired, no MCU), bits2-7 = firmware status flags (scratch4).
        // Bit row 1 = live XInput button low byte (each press lights a block).
       // .debug_bits_1_i (mcu_scratch_w[15:8]),
// Oscillator-output and mixer-entry activity from the last completed
// 125 ms slice. Oscillator 0 is the leftmost bit and oscillator 31 is
// the rightmost bit.
//
// Row 1 fields 0-3: oscillator produced a nonzero sample*volume result.
// Row 2 fields 0-3: oscillator executed OSC_MIX.
//
// Comparing the rows distinguishes a silent oscillator from one that is
// suppressed before the mixer, including an odd SYNC/AM control oscillator.
.debug_bits_0_i(
    doc_nonzero_osc_activity_w[31:24]
),

.debug_bits_1_i(
    doc_nonzero_osc_activity_w[23:16]
),

.debug_bits_2_i(
    doc_mixer_osc_activity_w[31:24]
),

.debug_bits_3_i(
    doc_mixer_osc_activity_w[23:16]
),

.debug_bits_4_i(
    doc_nonzero_osc_activity_w[15:8]
),

.debug_bits_5_i(
    doc_nonzero_osc_activity_w[7:0]
),

.debug_bits_6_i(
    doc_mixer_osc_activity_w[15:8]
),

.debug_bits_7_i(
    doc_mixer_osc_activity_w[7:0]
),
        .screen_x_i     (hdmi_x),
        .screen_y_i     (hdmi_y),

`ifdef VIDEO_FRAMEBUFFER
        // Framebuffer readout (clk_pixel); the scanline effect is applied
        // inside sdram_framebuffer via its scanline_en input.
        .r_i            (fb_seen_frame_pix_r ? fb_r_w : 8'h00),
        .g_i            (fb_seen_frame_pix_r ? fb_g_w : 8'h00),
        .b_i            (fb_seen_frame_pix_r ? fb_b_w : 8'h00),
`else
        .r_i            (scanline_en ? {1'b0, rgb_r_w[7:1]} : rgb_r_w),
        .g_i            (scanline_en ? {1'b0, rgb_g_w[7:1]} : rgb_g_w),
        .b_i            (scanline_en ? {1'b0, rgb_b_w[7:1]} : rgb_b_w),
`endif

        .r_o            (debug_r_w),
        .g_o            (debug_g_w),
        .b_o            (debug_b_w)
    );  

`endif  // VIDEO_FRAMEBUFFER debug bypass

    logic [2:0] tmds;
    wire tmdsClk;

    hdmi #(
        .VIDEO_ID_CODE(2),
        .DVI_OUTPUT(0),
        .VIDEO_REFRESH_RATE(59.94),
        .IT_CONTENT(1),
        .AUDIO_RATE(AUDIO_RATE),
        .AUDIO_BIT_WIDTH(AUDIO_BIT_WIDTH),
        .VENDOR_NAME({"Unknown", 8'd0}),  // Must be 8 bytes null-padded 7-bit ASCII
        .PRODUCT_DESCRIPTION({"FPGA", 96'd0}),  // Must be 16 bytes null-padded 7-bit ASCII
        .SOURCE_DEVICE_INFORMATION(8'h00), // See README.md or CTA-861-G for the list of valid codes
        .START_X(0),
        .START_Y(0)
    ) hdmi (
        .clk_pixel_x5(clk_hdmi_w),
        .clk_pixel(clk_pixel_w),
        .clk_audio(hdmi_tick_final_r),
        .rgb({
            debug_r_w,
            debug_g_w,
            debug_b_w
        }),
        .reset(~device_reset_n_w),
        .audio_sample_word(audio_sample_word),
        .tmds(tmds),
        .tmds_clock(tmdsClk),
        .cx(hdmi_x),
        .cy(hdmi_y),
        .frame_width(),
        .frame_height(),
        .screen_width(),
        .screen_height()
    );

    // Gowin LVDS output buffer
    ELVDS_TBUF tmds_bufds[3:0] (
        .I({clk_pixel_w, tmds}),
        .O({tmds_clk_p, tmds_d_p}),
        .OB({tmds_clk_n, tmds_d_n}),
        .OEN(sleep_w && HDMI_SLEEP_ENABLE)
    );

    wire s2_debounced_w;
    debounce #(
        .DEBOUNCE_TIME(10000)
    ) debounce_a2reset (
        .clk(clk_logic_w),
        .rst(~device_reset_n_w),
        .i(s2),
        .o(s2_debounced_w)
    );

    // Release A2: sticky diagnostic LEDs on the framebuffer build.
    // S2 toggles the old overlay selector (overlay is compiled out).
    // Capture existing DOC slice counters in their 54 MHz domain;
    // no new instrumentation on the SDRAM or audio critical paths.
    reg [3:0] mb_audio_fault_r = 4'b0;
    reg prev_button_s2 = 1'b0;
    wire button_s2_posedge_w = s2_debounced_w && !prev_button_s2;
    always @(posedge clk_logic_w) begin 
        prev_button_s2 <= s2_debounced_w;
        if (button_s2_posedge_w) begin
            show_debug_overlay_r <= !show_debug_overlay_r;
        end
        //if (!s2) 
        if (!device_reset_n_w || !system_reset_n_w || !audio_enhanced_w ||
            !show_debug_overlay_r || button_s2_posedge_w) begin
            mb_audio_fault_r <= 4'b0;
        end else begin
            mb_audio_fault_r[0] <= mb_audio_fault_r[0] | (|doc_fetch_timeout_count_w);
            mb_audio_fault_r[1] <= mb_audio_fault_r[1] | (|doc_mem_late_count_w);
            mb_audio_fault_r[2] <= mb_audio_fault_r[2] | (|doc_mem_overlap_count_w);
            // Only stereo saturation is relevant to HDMI, not unused mono sum.
            mb_audio_fault_r[3] <= mb_audio_fault_r[3] | (|doc_mix_clip_w[1:0]);
        end
        // Active-low LED4 indicates diagnostics selected; LEDs 0..3
        // illuminate on a captured fault. Toggle S2 off/on to clear.
        if (show_debug_overlay_r && audio_enhanced_w)
            led <= {1'b0, ~mb_audio_fault_r};
        else
            led <= {!a2mem_if.TEXT_MODE, !a2mem_if.SHRG_MODE, !a2mem_if.HIRES_MODE, !a2mem_if.RAMWRT, !a2mem_if.STORE80};
        //if (!s2) led <= {!a2mem_if.TEXT_MODE, !a2mem_if.MIXED_MODE, !a2mem_if.HIRES_MODE, !a2mem_if.RAMWRT, !a2mem_if.STORE80};
        //if (!s2) led <= {!a2mem_if.TEXT_MODE, !a2mem_if.MIXED_MODE, !a2mem_if.HIRES_MODE, !a2mem_if.AN3, !a2mem_if.STORE80};
        //else led <= {!vdp_unlocked_w, ~vdp_gmode_w};
        //else led <= {!vdp_unlocked_w, dip_switches_n_w};
    end


endmodule

// Group by original priority. Register each 3-way group and fallback;
// the final stage chooses among three bytes rather than nine peripherals.
// 35 registers vs 89 for a full input register bank.
module a2_grouped_read_mux(
    input wire clk, rst_n,
    input wire [8:0] req,
    input wire [79:0] data,
    output wire [7:0] value
);
    reg [2:0] valid_q;
    reg [7:0] group_q[0:2];
    reg [7:0] fallback_q;
    for(genvar g=0;g<3;g=g+1) begin: gen_group
        always @(posedge clk) begin
            if (!rst_n) begin valid_q[g]<=0; group_q[g]<=0; end
            else begin
                valid_q[g]<=|req[g*3+:3];
                group_q[g]<=req[g*3] ? data[g*24+:8] :
                            req[g*3+1] ? data[g*24+8+:8] : data[g*24+16+:8];
            end
        end
    end
    always @(posedge clk) fallback_q<=data[79:72];
    assign value=valid_q[0] ? group_q[0] : valid_q[1] ? group_q[1] :
                 valid_q[2] ? group_q[2] : fallback_q;
endmodule

 // Priority 0 is highest; byte 9 is the no-request fallback.
module a2_priority_read_mux(
    input wire [8:0] req,
    input wire [79:0] data,
    output wire [7:0] value
);
    wire [9:0] select;
    assign select[0]=req[0];
    genvar k;
    generate for(k=1;k<9;k=k+1) begin: gen_priority
        assign select[k]=req[k] && !(|req[k-1:0]);
    end endgenerate
    assign select[9]=!(|req);
    genvar b;
    generate for(b=0;b<8;b=b+1) begin: gen_data
        wire [9:0] terms;
        for(genvar j=0;j<10;j=j+1) begin: gen_term
            assign terms[j]=select[j] && data[j*8+b];
        end
        assign value[b]=|terms;
    end endgenerate
endmodule
