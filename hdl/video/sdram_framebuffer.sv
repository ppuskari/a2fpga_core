// SDRAM Framebuffer for Tang Nano 20K — 480p output
//
// (c) 2025 Ed Anuff <ed@a2fpga.com>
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
// Description:
//
// SDRAM-backed framebuffer for the a2n20v2-GS board. Stores rendered Apple II
// video pixels in SDRAM and reads them back for 480p HDMI display.
//
// Architecture:
//   Write path: accepts fb_we/fb_data from renderers (apple_video_fb, vgc_fb),
//               converts RGB666 to RGB565, packs pixel pairs into 32-bit words,
//               buffers in a 256-entry FIFO, and drains to SDRAM via FB_WRITE_PORT.
//   Read path:  line fetch FSM prefetches scanlines from SDRAM into a dual-port
//               BRAM line buffer, unpacking 2 pixels per SDRAM word.
//               Yields to writes only when FIFO is near full (safety valve).
//   CDC:        only needed for the line buffer (54 MHz write, 27 MHz read)
//               using true dual-port BRAM with independent clocks.
//
// Pixel packing: 2x RGB565 per 32-bit SDRAM word halves SDRAM access count,
// solving the bandwidth contention between reads and writes that caused
// vertical artifacts with the original 1-pixel-per-word design.
//
// Display: 720x480 @ 59.94 Hz (VIDEO_ID_CODE=2)
//   Apple II modes: [80 border][560 active][80 border] x [48 border][384=192x2][48 border]
//   IIgs SHR modes: [40 border][640 active][40 border] x [40 border][400=200x2][40 border]
//   2x integer vertical scaling, optional scanline dimming on odd lines.
//

module sdram_framebuffer #(
    parameter COLOR_BITS = 18,           // RGB666
    // Base address offset applied by the memory arbiter (sdram_ports/ddr3_ports).
    // Test pattern modes:
    //   0 = normal (SDRAM data)
    //   1 = test pattern via line buffer (tests BRAM + display pipeline)
    //   2 = test pattern at output (bypasses BRAM entirely, tests display only)
    //   3 = test pattern at write packer input (tests full SDRAM round-trip)
    //   4 = 1-pixel alternating B/W stripes (mixed-color pair test)
    //   6 = frame-alternating solid color (stale-data/FIFO-drop detection)
    parameter TEST_PATTERN = 0,
    // EXP 22: Binary threshold diagnostic — all non-zero pixels become white,
    // zero pixels become black. Makes ghost artifacts maximally visible.
    parameter THRESHOLD_DIAG = 0,
    parameter RASTER_FOREGROUND = 0,
    parameter MIXED_ROWS = 0,
    parameter LOCK_LEGACY_FB = 0,
    parameter GS_VIEW = 0, // 0 normal, 320/640 center one SHR line per HDMI line
    parameter CYCLO_SIDES = 0  // 0 off, 1 automatic diagnostic, 2 forced diagnostic
) (
    // Clocks and reset
    input  logic        clk,             // 54 MHz logic clock
    input  logic        clk_pixel,       // 27 MHz pixel clock
    input  logic        rst_n,

    // Framebuffer write interface (from apple_video_fb / vgc_fb, clk domain)
    input  logic [COLOR_BITS-1:0] text_bg_i, // live C022 background
    input  logic [3:0]  text_shift_words_i, // R62: positive packed-word displacement
    input  logic        pad_text_i,     // stable during all writes of a row
    input  logic        fb_vsync,        // Frame start pulse
    input  logic        fb_we,           // Pixel write enable
    input  logic [COLOR_BITS-1:0] fb_data, // RGB666 pixel data
    input  logic [10:0] fb_width,        // Active width: 560 or 640
    input  logic [9:0]  fb_height,       // Active height: 192 or 200
    // R64: bank lease from completed perimeter capture. No new SDRAM
    // port; four disjoint regions share the original 1 MiB reservation.
    input  logic        capture_write_i,
    input  logic [1:0]  capture_bank_i,
    input  logic        display_locked_i,
    input  logic [1:0]  display_bank_i,
    input  logic        display_mixed_i,
    output wire         capture_complete_o,
    output wire         capture_mixed_o,

    // SDRAM port interfaces
    mem_port_if.client  fb_write_port,   // For writing pixels to SDRAM
    mem_port_if.client  fb_read_port,    // For reading scanlines from SDRAM

    // HDMI scan position (pixel clock domain, from HDMI encoder)
    input  logic [10:0] hdmi_cx,
    input  logic [9:0]  hdmi_cy,

    // Video output (pixel clock domain)
    output logic [7:0]  r_o,
    output logic [7:0]  g_o,
    output logic [7:0]  b_o,

    // Configuration
    input  logic [COLOR_BITS-1:0] border_color,
    input  logic        raster_foreground,
    input  logic        cyclo_i,          // synchronized detector result
    input  logic        cyclo_live_i,     // IIgs SHR with no console or VDP override
    input  logic        scanline_en,     // Enable CRT scanline dimming
    input  logic        sleep_i,         // Output black when high

    // Debug counters/flags (clk domain)
    output logic [7:0]  dbg_fifo_level_o,      // Current FIFO fill level (clamped)
    output logic [7:0]  dbg_fifo_highwater_o,  // Per-frame FIFO high-water mark
    output logic [7:0]  dbg_fifo_overflow_o,   // Dropped packed writes per frame
    output logic [7:0]  dbg_fetch_start_o,     // Line fetch starts per frame
    output logic [7:0]  dbg_fetch_done_o,      // Line fetch completions per frame
    output logic [7:0]  dbg_read_blocked_o,    // FETCH_READ cycles blocked by port unavailable
    output logic [7:0]  dbg_yield_busy_o,      // FETCH_READ cycles yielding to near-full write FIFO
    output logic [7:0]  dbg_late_line_o,       // Behind-display late-line detections per frame
    output logic [7:0]  dbg_flags_o,           // Live status flags
    output logic [7:0]  dbg_line_not_ready_o,  // Display line-starts before line fully fetched
    output logic [7:0]  dbg_line_lag_max_o,    // Max display-vs-fetched line lag per frame
    output logic [7:0]  dbg_ready_phase_err_o, // Read ready pulses outside FETCH_WAIT
    output logic [7:0]  dbg_vsync_raw_o,       // Raw fb_vsync pulses seen in this frame
    output logic [7:0]  dbg_frame_start_accept_o, // Accepted frame starts in this frame
    output logic [7:0]  dbg_frame_start_reject_o, // Rejected fb_vsync pulses in this frame
    output wire [4:0] dbg_fault_event_o, // passive cumulative monitor taps
    output wire dbg_frame_event_o
);

    // =========================================================================
    // 480p display parameters
    // =========================================================================

    localparam HDMI_WIDTH  = 720;
    localparam HDMI_HEIGHT = 480;

    // =========================================================================
    // Color conversion functions
    // =========================================================================

    // RGB666 (18-bit) to RGB565 (16-bit) for SDRAM storage
    function automatic [15:0] rgb666_to_565(input [17:0] c);
        return {c[17:13], c[11:6], c[5:1]};
    endfunction

    // RGB565 (16-bit) to RGB666 (18-bit) for line buffer
    function automatic [17:0] rgb565_to_666(input [15:0] c);
        return {c[15:11], c[15],   // R: 5->6 bits
                c[10:5],           // G: 6 bits
                c[4:0], c[4]};    // B: 5->6 bits
    endfunction

    // RGB666 to RGB888 for HDMI output
    function automatic [23:0] torgb(input [COLOR_BITS-1:0] c);
        return {c[17:12], c[17:16],   // R
                c[11:6],  c[11:10],   // G
                c[5:0],   c[5:4]};    // B
    endfunction

    // Test pattern: configurable vertical bars
    // TEST_PATTERN==3: 8-pixel wide bars (same-color pairs only)
    // TEST_PATTERN==4: 1-pixel alternating stripes (EVERY pair has mixed colors)
    //   Tests whether the pixel packer/SDRAM handles mixed-color pairs correctly.
    function automatic [COLOR_BITS-1:0] test_pixel(input [9:0] x);
        case (x[5:3])
            3'd0: test_pixel = 18'h3FFFF;  // white
            3'd1: test_pixel = 18'h3F000;  // red
            3'd2: test_pixel = 18'h00FC0;  // green
            3'd3: test_pixel = 18'h0003F;  // blue
            3'd4: test_pixel = 18'h00FFF;  // cyan
            3'd5: test_pixel = 18'h3F03F;  // magenta
            3'd6: test_pixel = 18'h3FFC0;  // yellow
            3'd7: test_pixel = 18'h00000;  // black
        endcase
    endfunction

    // 1-pixel alternating stripes for mixed-pair testing
    function automatic [COLOR_BITS-1:0] test_pixel_mixed(input [9:0] x);
        test_pixel_mixed = x[0] ? 18'h00000 : 18'h3FFFF;  // even=white, odd=black
    endfunction

    // Frame-alternating solid color for stale-data detection
    function automatic [COLOR_BITS-1:0] test_pixel_frame_alt(input parity);
        test_pixel_frame_alt = parity ? 18'h3FFFF : 18'h00000;  // white/black
    endfunction

    // =========================================================================
    // Input registration — 1-cycle pipeline for fb_data/fb_we/fb_vsync
    // =========================================================================
    // EXP 6: TEST_PATTERN=3 (clean) uses an internal register for pixel data,
    // while normal mode uses the external fb_data input through a combinational
    // mux chain. Register all write-path inputs to test whether a marginal
    // timing issue at the input boundary causes the ghosting artifact.

    reg [COLOR_BITS-1:0] fb_data_r;
    reg fb_we_r;
    reg fb_vsync_r;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            fb_data_r <= '0;
            fb_we_r <= 1'b0;
            fb_vsync_r <= 1'b0;
        end else begin
            fb_data_r <= fb_data;
            fb_we_r <= fb_we;
            fb_vsync_r <= fb_vsync;
        end
    end

    // =========================================================================
    // Write FIFO — buffers packed pixel pairs for SDRAM
    // =========================================================================
    //
    // Each entry: {21-bit addr, 32-bit data} = 53 bits
    // Depth 256 absorbs full write bursts during uninterrupted line fetches.
    // The fetcher only yields to writes as a safety valve when the FIFO is
    // near full, allowing line fetches to complete as fast as possible.

    localparam FIFO_DEPTH = 256;
    localparam FIFO_ADDR_BITS = 8;  // log2(256)
    // Yield reads only as a safety valve when write FIFO backs up.
    localparam FIFO_YIELD_THRESHOLD = 64;

    reg [52:0] wr_fifo [0:FIFO_DEPTH-1];
    reg [FIFO_ADDR_BITS:0] fifo_wr_ptr_r, fifo_rd_ptr_r;

    wire [FIFO_ADDR_BITS:0] fifo_count_w = fifo_wr_ptr_r - fifo_rd_ptr_r;
    wire fifo_empty_w = (fifo_wr_ptr_r == fifo_rd_ptr_r);
    wire fifo_full_w  = fifo_count_w[FIFO_ADDR_BITS];  // MSB set when count >= 256
    // Start yielding reads earlier so write FIFO never reaches drop-on-full behavior.
    wire fifo_busy_w  = (fifo_count_w >= FIFO_YIELD_THRESHOLD);
    wire [7:0] fifo_count_clamped_w = fifo_count_w[FIFO_ADDR_BITS] ? 8'hFF : fifo_count_w[7:0];

    // =========================================================================
    // Write path — pixel packing + FIFO (clk domain, 54 MHz)
    // =========================================================================
    //
    // Accepts RGB666 pixels from renderers, converts to RGB565, buffers even
    // pixels, packs pairs into 32-bit words, and pushes to FIFO for SDRAM.
    // SDRAM address uses packed width (fb_width/2 words per line).

    // 640-wide mixed frames store legacy dots at 40..599. Skip both
    // 20-word margins. Border replay covers these at HDMI readout.
    wire pad_text = MIXED_ROWS && pad_text_i;
    // Preserve the original 560-pixel count and 640-pixel stride.
    wire [20:0] text_shift_words = pad_text ? {17'd0,text_shift_words_i} : 21'd0;
    reg [3:0] gap_words_r;
    reg marker_pending_r;
    reg [3:0] marker_shift_r;
    reg [15:0] gap_color_r;
    reg [10:0] wr_x_r;
    reg [9:0]  wr_y_r;
    reg [10:0] wr_width_r;           // latched at vsync
    reg [20:0] wr_line_base_r;       // y * (fb_width/2)
    reg [15:0] wr_pixel_even_r;      // buffered even pixel (RGB565)
    reg        frame_pending_r;      // waiting for first fb_we after accepted frame start
    // Bank 0..2 offsets: 0x11000, 0x21000, 0x31000 (32-bit words).
    // 640*192/2 = 0xF000 words; the last bank ends at 0x40000.
    // Unbanked 640*216/2 = 0x10E00 words ends before bank zero.
    function automatic [20:0] legacy_base(input [1:0] bank);
        case (bank)
            0: legacy_base=21'h11000;
            1: legacy_base=21'h21000;
            default: legacy_base=21'h31000;
        endcase
    endfunction
    reg capture_owned_r, capture_drop_r;
    reg [1:0] capture_bank_r;
    wire capture_this = LOCK_LEGACY_FB && capture_write_i && fb_height==192 &&
                       (fb_width==560 || fb_width==640);
    wire [20:0] capture_base = capture_owned_r ? legacy_base(capture_bank_r) : 21'd0;
    assign capture_complete_o = LOCK_LEGACY_FB && capture_owned_r &&
        capture_bank_r==capture_bank_i && wr_y_r==192 && wr_x_r==0 &&
        !frame_pending_r && !capture_drop_r && fifo_empty_w &&
        !marker_pending_r && gap_words_r==0 && fb_write_port.available;
    assign capture_mixed_o = wr_width_r==640;
    // Frame lease is latched on accepted native vsync, NOT per line.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin capture_owned_r<=0; capture_bank_r<=0; capture_drop_r<=0; end
        else if (frame_start_w) begin
            capture_owned_r<=capture_this; capture_bank_r<=capture_bank_i;
            capture_drop_r<=0;
        end else if (wr_drop_w || (capture_owned_r && wr_y_r>=192 && fb_we_r && !frame_pending_r)) capture_drop_r<=1;
    end
    reg        frame_parity_r;      // toggles each frame for TEST_PATTERN==6
    // Reject implausibly short frame-start intervals so a spurious fb_vsync
    // pulse cannot reset write/read tracking mid-frame.
    localparam [19:0] FRAME_MIN_CYCLES = 20'd540000;  // ~10ms at 54MHz
    reg [19:0] frame_gap_r;
    wire frame_start_w = fb_vsync_r && (frame_gap_r >= FRAME_MIN_CYCLES);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            frame_gap_r <= FRAME_MIN_CYCLES;
        end else begin
            if (frame_gap_r != 20'hFFFFF)
                frame_gap_r <= frame_gap_r + 20'd1;
            if (frame_start_w)
                frame_gap_r <= 20'd0;
        end
    end

    // TEST_PATTERN==3: replace renderer data with 8-pixel test bars at write packer input
    // TEST_PATTERN==4: replace with 1-pixel alternating stripes (mixed-color pairs)
    // 3/4/6 test the full round-trip: RGB666→RGB565 → FIFO → SDRAM → fetch → RGB565→RGB666 → BRAM → display
    wire [COLOR_BITS-1:0] wr_pixel_data_w = (TEST_PATTERN == 6) ? test_pixel_frame_alt(frame_parity_r) :
                                             (TEST_PATTERN == 4) ? test_pixel_mixed(wr_x_r[9:0]) :
                                             (TEST_PATTERN == 3) ? test_pixel(wr_x_r[9:0]) : fb_data_r;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            gap_words_r <= 0;
            marker_pending_r <= 0;
            marker_shift_r <= 0;
            gap_color_r <= 0;
            wr_x_r <= 11'd0;
            wr_y_r <= 10'd0;
            wr_width_r <= 11'd560;
            wr_line_base_r <= 21'd0;
            fifo_wr_ptr_r <= '0;
            wr_pixel_even_r <= 16'd0;
            frame_pending_r <= 1'b0;
            frame_parity_r <= 1'b0;
        end else begin
            if (frame_start_w) begin
                frame_parity_r <= ~frame_parity_r;
                // Arm reset, but align to the first pixel write pulse so
                // wr_x/wr_y stay phase-locked to the producer's fb_we stream.
                frame_pending_r <= 1'b1;
                gap_words_r <= 0;
                marker_pending_r <= 0;
                wr_width_r <= fb_width;
            end

            // Fill vacated left words during otherwise idle packer cycles.
            // First pixel latches the row's actual C022 background.
            if (!fb_we_r && !frame_start_w && marker_pending_r && !fifo_full_w) begin
                // Reserved left-margin word: RGB444-derived pixels cannot
                // produce the low RGB565 green bits of this tag.
                wr_fifo[fifo_wr_ptr_r[FIFO_ADDR_BITS-1:0]] <= {
                    wr_line_base_r, 28'hD7BDE7B, marker_shift_r
                };
                fifo_wr_ptr_r <= fifo_wr_ptr_r + 1'b1;
                marker_pending_r <= 0;
            end else if (!fb_we_r && !frame_start_w && gap_words_r != 0 && !fifo_full_w) begin
                wr_fifo[fifo_wr_ptr_r[FIFO_ADDR_BITS-1:0]] <= {
                    wr_line_base_r + 21'd19 + {17'd0,gap_words_r},
                    gap_color_r, gap_color_r
                };
                fifo_wr_ptr_r <= fifo_wr_ptr_r + 1'b1;
                gap_words_r <= gap_words_r - 1'b1;
            end
            if (fb_we_r && (!capture_owned_r || wr_y_r<192 || frame_pending_r || frame_start_w)) begin
                if (frame_pending_r || frame_start_w || wr_x_r == 0) begin
                    gap_words_r <= pad_text ? text_shift_words_i : 4'd0;
                    marker_pending_r <= pad_text;
                    marker_shift_r <= text_shift_words_i;
                    gap_color_r <= rgb666_to_565(text_bg_i);
                end
                if (frame_pending_r || frame_start_w) begin
                    // First pixel of new frame: consume as x=0 even pixel.
                    wr_x_r <= pad_text ? 11'd41 : 11'd1;
                    wr_y_r <= 10'd0;
                    wr_line_base_r <= frame_start_w ? (capture_this ? legacy_base(capture_bank_i) : 21'd0) : capture_base;
                    wr_pixel_even_r <= rgb666_to_565(wr_pixel_data_w);
                    frame_pending_r <= 1'b0;
                end else begin
                    if (wr_x_r[0] == 1'b0) begin
                        // Even pixel — buffer as RGB565
                        wr_pixel_even_r <= rgb666_to_565(wr_pixel_data_w);
                    end else if (!fifo_full_w) begin
                        // Odd pixel — pack with buffered even and push to FIFO
                        wr_fifo[fifo_wr_ptr_r[FIFO_ADDR_BITS-1:0]] <= {
                            wr_line_base_r + {11'd0, wr_x_r[10:1]} + text_shift_words,  // packed addr
                            rgb666_to_565(wr_pixel_data_w),            // odd pixel [31:16]
                            wr_pixel_even_r                            // even pixel [15:0]
                        };
                        fifo_wr_ptr_r <= fifo_wr_ptr_r + 1;
                    end

                    // Advance position
                    if (pad_text ? wr_x_r == 11'd599 : wr_x_r == wr_width_r - 11'd1) begin
                        wr_x_r <= 11'd0;
                        wr_y_r <= wr_y_r + 10'd1;
                        wr_line_base_r <= wr_line_base_r + {11'd0, wr_width_r[10:1]};
                    end else begin
                        wr_x_r <= (pad_text && wr_x_r == 0) ? 11'd41 : wr_x_r + 11'd1;
                    end
                end
            end
        end
    end

    // FIFO drain to SDRAM write port
    wire [52:0] fifo_head_w = wr_fifo[fifo_rd_ptr_r[FIFO_ADDR_BITS-1:0]];
    // Keep the FIFO head stable for a full client clock before and after
    // the rising-edge write request. The 54/108 MHz crossing is false-pathed;
    // sampling address/data with the strobe on the same fast edge is not
    // sufficient when the FIFO-head and control routes have different delays.
    // Do not advance the head until the HOLD cycle has completed.
    localparam [1:0] FB_WR_ARM = 2'd0, FB_WR_SEND = 2'd1, FB_WR_HOLD = 2'd2;
    reg [1:0] fb_wr_state_r;
    wire fifo_pop_w = (fb_wr_state_r == FB_WR_SEND) && fb_write_port.available;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            fb_wr_state_r <= FB_WR_ARM;
            fifo_rd_ptr_r <= '0;
        end else begin
            case (fb_wr_state_r)
                FB_WR_ARM:  if (!fifo_empty_w) fb_wr_state_r <= FB_WR_SEND;
                FB_WR_SEND: if (fifo_pop_w) fb_wr_state_r <= FB_WR_HOLD;
                FB_WR_HOLD: begin
                    fifo_rd_ptr_r <= fifo_rd_ptr_r + 1'b1;
                    fb_wr_state_r <= FB_WR_ARM;
                end
                default: fb_wr_state_r <= FB_WR_ARM;
            endcase
        end
    end

    assign fb_write_port.addr    = fifo_head_w[52:32];
    assign fb_write_port.data    = fifo_head_w[31:0];
    assign fb_write_port.byte_en = 4'b1111;
    assign fb_write_port.wr      = fifo_pop_w;
    assign fb_write_port.rd      = 1'b0;
    assign fb_write_port.burst   = 1'b0;

    // =========================================================================
    // CDC: HDMI cy → clk domain (gray-code)
    // =========================================================================

    function automatic [9:0] bin2gray(input [9:0] b);
        return b ^ (b >> 1);
    endfunction

    function automatic [9:0] gray2bin(input [9:0] g);
        reg [9:0] b;
        b[9] = g[9];
        for (int i = 8; i >= 0; i--)
            b[i] = b[i+1] ^ g[i];
        return b;
    endfunction

    reg [9:0] cy_gray_px_r;
    always @(posedge clk_pixel) begin
        cy_gray_px_r <= bin2gray(hdmi_cy);
    end

    reg [9:0] cy_gray_sync1_r, cy_gray_sync2_r;
    reg [9:0] cy_sync_r;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cy_gray_sync1_r <= 10'd0;
            cy_gray_sync2_r <= 10'd0;
            cy_sync_r <= 10'd0;
        end else begin
            cy_gray_sync1_r <= cy_gray_px_r;
            cy_gray_sync2_r <= cy_gray_sync1_r;
            cy_sync_r <= gray2bin(cy_gray_sync2_r);
        end
    end

    // =========================================================================
    // Read path / Line Fetch FSM — clk domain (54 MHz)
    // =========================================================================
    //
    // Reactive fetch: continuously checks whether a new line needs fetching
    // based on the CDC'd display position (cy_sync_r). No counter, no frame
    // reset, no cy-change gating — conditions are evaluated every cycle in
    // FETCH_IDLE for immediate response.
    //
    // - When approaching the active area from vblank: prefetches line 0
    // - During active display of line N: prefetches line N+1
    // - last_fetched_line_r (sentinel 9'h1FF = invalid) prevents re-fetches
    // - Bank = target_line[0] (line parity); display reads bank fb_line[0]
    // - Natural pacing: the fetcher can't outrun the display because
    //   next_line == last_fetched prevents re-fetch of the same line.

    // Register fb_width/fb_height derivatives to break timing path from
    // use_vgc_r mux (only changes at vsync, 1-cycle latency is fine)
    // Only SHR uses a 200-row source. Preserve 192-row Apple text,
    // console, graphics and 216-row Videx timing in every profile.
    // Display lease changes at y=480, >45 HDMI lines before line-zero
    // prefetch. Bundled bank/stride settle long before the next read.
    wire locked_px = LOCK_LEGACY_FB && display_locked_i;
    wire [2:0] lease_px = {locked_px,display_bank_i};
    (* ASYNC_REG="TRUE" *) reg [3:0] lease1, lease2;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin lease1<=0; lease2<=0; end
        else begin lease1<={lease_px,display_mixed_i}; lease2<=lease1; end
    end
    wire locked_read = LOCK_LEGACY_FB && lease2[3];
    wire [10:0] read_width = locked_read ? (lease2[0] ? 11'd640 : 11'd560) : fb_width;
    wire [9:0] read_height = locked_read ? 10'd192 : fb_height;
    wire [10:0] display_width = locked_px ? (display_mixed_i ? 11'd640 : 11'd560) : fb_width;
    wire [9:0] display_height = locked_px ? 10'd192 : fb_height;
    wire [20:0] read_base = locked_read ? legacy_base(lease2[2:1]) : 21'd0;
    wire native_input = (GS_VIEW != 0) && read_height == 10'd200;
    wire [9:0] top_margin = native_input ? 10'd140 :
                            (HDMI_HEIGHT - {read_height, 1'b0}) >> 1;
    wire [9:0] display_top_margin = ((GS_VIEW != 0) && display_height==200) ? 10'd140 :
                                    (HDMI_HEIGHT - {display_height,1'b0}) >> 1;
    reg [10:0] h_border_r;
    reg [9:0]  v_border_r;
    reg [8:0]  fb_height_r;
    always @(posedge clk) begin
        h_border_r <= (HDMI_WIDTH - read_width) >> 1;
        v_border_r <= top_margin;
        fb_height_r <= read_height[8:0];
    end

    // Packed width: SDRAM words per line (fb_width / 2), registered to break
    // timing path from use_vgc_r→fb_width mux (only changes at vsync)
    reg [10:0] packed_width_r;
    always @(posedge clk) begin
        packed_width_r <= {1'b0, read_width[10:1]};
    end
    localparam integer FB_READ_BURST_WORDS = 2;  // Must match SDRAM controller's READ_BURST_WORDS
    localparam integer PREFETCH_LEAD_LINES = 12;

    localparam FETCH_IDLE    = 2'd0;
    localparam FETCH_READ    = 2'd1;
    localparam FETCH_WAIT    = 2'd2;
    localparam FETCH_GAP     = 2'd3;  // 1-cycle gap between bursts for port fairness

    reg [1:0]  fetch_state_r;
    reg [8:0]  last_fetched_line_r;  // 9'h1FF = invalid sentinel
    reg [10:0] fetch_word_r;
    reg [20:0] fetch_addr_r;
    reg [20:0] fetch_bank_base_r;
    reg [20:0] fetch_line_base_r;   // Base SDRAM addr of current/last fetched line
    reg        fetch_bank_r;
    reg [3:0]  fetch_beats_left_r;

    // Debug counters (saturating, reset each frame at fb_vsync)
    reg [7:0] dbg_fifo_highwater_r;
    reg [7:0] dbg_fifo_overflow_r;
    reg [7:0] dbg_fetch_start_r;
    reg [7:0] dbg_fetch_done_r;
    reg [7:0] dbg_read_blocked_r;
    reg [7:0] dbg_yield_busy_r;
    reg [7:0] dbg_late_line_r;
    reg       late_line_prev_r;
    reg [7:0] dbg_line_not_ready_r;
    reg [7:0] dbg_line_lag_max_r;
    reg [7:0] dbg_ready_phase_err_r;
    reg [7:0] dbg_vsync_raw_r;
    reg [7:0] dbg_frame_start_accept_r;
    reg [7:0] dbg_frame_start_reject_r;
    reg [8:0] completed_line_even_r;
    reg [8:0] completed_line_odd_r;
    reg [8:0] display_line_prev_r;
    reg       display_active_prev_r;

    // Display position in clk domain (from CDC'd cy)
    wire [9:0] cy_minus_border_w = cy_sync_r - v_border_r;
    wire native_fetch = (GS_VIEW != 0) && fb_height_r == 9'd200;
    wire [8:0] display_fb_line_w = native_fetch ? cy_minus_border_w[8:0] :
                                                cy_minus_border_w[9:1];
    wire       display_in_active_w = (cy_sync_r >= v_border_r) &&
                                      (cy_sync_r < v_border_r + (native_fetch ? 10'd200 : {fb_height_r, 1'b0}));

    // Approaching active area: prefetch line 0 early in vblank so first active
    // lines are guaranteed ready.
    wire [10:0] cy_prefetch_sum_w = {1'b0, cy_sync_r} + 11'(PREFETCH_LEAD_LINES);
    wire cy_approaching_active_w = (cy_sync_r < v_border_r) &&
                                    (cy_prefetch_sum_w >= {1'b0, v_border_r});

    wire [8:0] next_line_w = display_fb_line_w + 9'd1;
    wire [10:0] fetch_words_left_w = packed_width_r - fetch_word_r;
    wire fetch_use_burst_w = (fetch_words_left_w >= FB_READ_BURST_WORDS[10:0]);
    wire wr_drop_w = fb_we_r && wr_x_r[0] && fifo_full_w;
    wire [8:0] completed_line_for_display_w = display_fb_line_w[0] ? completed_line_odd_r : completed_line_even_r;
    wire line_ready_w = (completed_line_for_display_w == display_fb_line_w);
    wire [8:0] line_lag_w = (completed_line_for_display_w == 9'h1FF ||
                             completed_line_for_display_w >= display_fb_line_w) ?
                             9'd0 : (display_fb_line_w - completed_line_for_display_w);
    wire [7:0] line_lag_clamped_w = line_lag_w[8] ? 8'hFF : line_lag_w[7:0];
    wire display_line_step_w = display_in_active_w &&
                               (!display_active_prev_r || (display_fb_line_w != display_line_prev_r));
    wire ready_phase_err_w = fb_read_port.ready && (fetch_state_r != FETCH_WAIT);
    wire late_line_w = display_in_active_w &&
                       (display_fb_line_w != 9'd0) &&
                       (last_fetched_line_r != 9'h1FF) &&
                       (last_fetched_line_r < display_fb_line_w);
    wire fetch_start_line0_w = (fetch_state_r == FETCH_IDLE) &&
                               cy_approaching_active_w &&
                               (last_fetched_line_r != 9'd0) &&
                               px_empty;
    wire fetch_start_next_w = (fetch_state_r == FETCH_IDLE) &&
                              !fetch_start_line0_w &&
                              display_in_active_w &&
                              (next_line_w < fb_height_r) &&
                              (next_line_w != last_fetched_line_r) &&
                              px_empty;
    // Keep the line address absolute, even if a late fetch missed one or
    // more display lines. The previous incremental base assumed no skips.
    wire [20:0] next_line_base_w = 21'(next_line_w) * 21'(packed_width_r);
    wire fetch_start_pulse_w = fetch_start_line0_w || fetch_start_next_w;
    wire fetch_done_pulse_w = (fetch_state_r == FETCH_WAIT) &&
                              fb_read_port.ready &&
                              (fetch_word_r == packed_width_r - 11'd1);

    // Native 640 halves the prefetch interval. When the first beat has
    // returned, the SDRAM READ has already consumed this port's command.
    // Queue the next burst now, ahead of the second response. Beat count
    // 3 means the outstanding tail plus two ordered words. If writes are
    // backed up, drain the tail normally and return to FETCH_GAP.
    reg native_fetch_r;
    wire fast_line = GS_VIEW == 640 && native_fetch_r;
    wire lb_wr_w = fb_read_port.ready && (fetch_state_r == FETCH_WAIT);
    wire early_read = fast_line && lb_wr_w && fetch_beats_left_r == 2 &&
                      fetch_words_left_w > 2 && !fifo_busy_w;
    wire read_request = ((fetch_state_r == FETCH_READ) && !fifo_busy_w) || early_read;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            native_fetch_r <= 1'b0;
        else if (fetch_start_pulse_w)
            native_fetch_r <= native_fetch;
    end

    // Per-frame debug counters and live high-water tracking
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            dbg_fifo_highwater_r <= 8'd0;
            dbg_fifo_overflow_r <= 8'd0;
            dbg_fetch_start_r <= 8'd0;
            dbg_fetch_done_r <= 8'd0;
            dbg_read_blocked_r <= 8'd0;
            dbg_yield_busy_r <= 8'd0;
            dbg_late_line_r <= 8'd0;
            late_line_prev_r <= 1'b0;
            dbg_line_not_ready_r <= 8'd0;
            dbg_line_lag_max_r <= 8'd0;
            dbg_ready_phase_err_r <= 8'd0;
            dbg_vsync_raw_r <= 8'd0;
            dbg_frame_start_accept_r <= 8'd0;
            dbg_frame_start_reject_r <= 8'd0;
            completed_line_even_r <= 9'h1FF;
            completed_line_odd_r <= 9'h1FF;
            display_line_prev_r <= 9'd0;
            display_active_prev_r <= 1'b0;
        end else if (frame_start_w) begin
            dbg_fifo_highwater_r <= fifo_count_clamped_w;
            dbg_fifo_overflow_r <= 8'd0;
            dbg_fetch_start_r <= 8'd0;
            dbg_fetch_done_r <= 8'd0;
            dbg_read_blocked_r <= 8'd0;
            dbg_yield_busy_r <= 8'd0;
            dbg_late_line_r <= 8'd0;
            late_line_prev_r <= 1'b0;
            dbg_line_not_ready_r <= 8'd0;
            dbg_line_lag_max_r <= 8'd0;
            dbg_ready_phase_err_r <= 8'd0;
            dbg_vsync_raw_r <= 8'd1;
            dbg_frame_start_accept_r <= 8'd1;
            dbg_frame_start_reject_r <= 8'd0;
            // Native writer vsync is not a display line boundary. In a
            // leased image these are still the actual prefetched rows;
            // clearing them would report false misses every phase crossing.
            if (!locked_read) begin
                completed_line_even_r <= 9'h1FF;
                completed_line_odd_r <= 9'h1FF;
                display_line_prev_r <= 9'd0;
                display_active_prev_r <= 1'b0;
            end else begin
                if (fetch_done_pulse_w) begin
                    if (last_fetched_line_r[0]) completed_line_odd_r <= last_fetched_line_r;
                    else completed_line_even_r <= last_fetched_line_r;
                end
                if (display_in_active_w) display_line_prev_r <= display_fb_line_w;
                display_active_prev_r <= display_in_active_w;
            end
        end else begin
            if (fb_vsync_r) begin
                if (dbg_vsync_raw_r != 8'hFF)
                    dbg_vsync_raw_r <= dbg_vsync_raw_r + 8'd1;
                if (dbg_frame_start_reject_r != 8'hFF)
                    dbg_frame_start_reject_r <= dbg_frame_start_reject_r + 8'd1;
            end

            if (fifo_count_clamped_w > dbg_fifo_highwater_r)
                dbg_fifo_highwater_r <= fifo_count_clamped_w;

            if (wr_drop_w && dbg_fifo_overflow_r != 8'hFF)
                dbg_fifo_overflow_r <= dbg_fifo_overflow_r + 8'd1;

            if (fetch_start_pulse_w && dbg_fetch_start_r != 8'hFF)
                dbg_fetch_start_r <= dbg_fetch_start_r + 8'd1;

            if (fetch_done_pulse_w && dbg_fetch_done_r != 8'hFF)
                dbg_fetch_done_r <= dbg_fetch_done_r + 8'd1;

            if ((fetch_state_r == FETCH_READ) && fifo_busy_w && dbg_yield_busy_r != 8'hFF)
                dbg_yield_busy_r <= dbg_yield_busy_r + 8'd1;

            if ((fetch_state_r == FETCH_READ) && !fifo_busy_w &&
                !fb_read_port.available && dbg_read_blocked_r != 8'hFF)
                dbg_read_blocked_r <= dbg_read_blocked_r + 8'd1;

            if (late_line_w && !late_line_prev_r && dbg_late_line_r != 8'hFF)
                dbg_late_line_r <= dbg_late_line_r + 8'd1;

            late_line_prev_r <= late_line_w;

            if (fetch_done_pulse_w) begin
                if (last_fetched_line_r[0])
                    completed_line_odd_r <= last_fetched_line_r;
                else
                    completed_line_even_r <= last_fetched_line_r;
            end

            if (display_line_step_w && !line_ready_w && dbg_line_not_ready_r != 8'hFF)
                dbg_line_not_ready_r <= dbg_line_not_ready_r + 8'd1;

            if (display_in_active_w && (line_lag_clamped_w > dbg_line_lag_max_r))
                dbg_line_lag_max_r <= line_lag_clamped_w;

            if (ready_phase_err_w && dbg_ready_phase_err_r != 8'hFF)
                dbg_ready_phase_err_r <= dbg_ready_phase_err_r + 8'd1;

            if (display_in_active_w)
                display_line_prev_r <= display_fb_line_w;
            display_active_prev_r <= display_in_active_w;
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            fetch_state_r <= FETCH_IDLE;
            last_fetched_line_r <= 9'h1FF;
            fetch_word_r <= 11'd0;
            fetch_addr_r <= 21'd0;
            fetch_line_base_r <= 21'd0;
            fetch_bank_base_r <= 21'd0;
            fetch_bank_r <= 1'b0;
            fetch_beats_left_r <= 4'd0;
        end else begin
            // Fast requests always span two 32-bit words. Move the
            // address on issue so it is stable before the next request.
            if (fast_line && read_request)
                fetch_addr_r <= fetch_addr_r + 21'd2;
            case (fetch_state_r)

            FETCH_IDLE: begin
                // Check every cycle — no cy_changed gate needed.
                // last_fetched_line_r prevents redundant fetches.
                // Use exactly the same predicates as the unpacker reset.
                // Never switch banks or reset pixel X while old words drain.
                if (fetch_start_line0_w) begin
                    // Approaching active area — prefetch line 0
                    last_fetched_line_r <= 9'd0;
                    fetch_bank_base_r <= read_base;
                    fetch_bank_r <= 1'b0;
                    fetch_word_r <= 11'd0;
                    fetch_beats_left_r <= 4'd0;
                    fetch_line_base_r <= 21'd0;
                    fetch_addr_r <= 21'd0;
                    fetch_state_r <= FETCH_READ;
                end else if (fetch_start_next_w) begin
                    // Displaying line N — prefetch line N+1.
                    // Rebase to the actual target even after a skipped line.
                    last_fetched_line_r <= next_line_w;
                    fetch_bank_base_r <= read_base;
                    fetch_bank_r <= next_line_w[0];
                    fetch_word_r <= 11'd0;
                    fetch_beats_left_r <= 4'd0;
                    fetch_line_base_r <= next_line_base_w;
                    fetch_addr_r <= next_line_base_w;
                    fetch_state_r <= FETCH_READ;
                end
            end

            FETCH_READ: begin
                // SDRAM runs at 108 MHz via CDC (~49% utilization), no available
                // gate needed — port 0 hardware priority keeps DOC latency well
                // within budget. Only yield if write FIFO is near full.
                if (!fifo_busy_w) begin
                    fetch_beats_left_r <= fetch_use_burst_w ? 4'(FB_READ_BURST_WORDS) : 4'd1;
                    fetch_state_r <= FETCH_WAIT;
                end
            end

            FETCH_WAIT: begin
                if (fb_read_port.ready) begin
                    if (fetch_word_r == packed_width_r - 11'd1) begin
                        fetch_state_r <= FETCH_IDLE;
                    end else begin
                        fetch_word_r <= fetch_word_r + 11'd1;
                        if (!fast_line)
                            fetch_addr_r <= fetch_addr_r + 21'd1;
                        fetch_beats_left_r <= early_read ? 4'd3 : fetch_beats_left_r - 4'd1;
                        // Go through FETCH_GAP between bursts so lower-priority
                        // ports (DOC, FB_WRITE) get a window to be serviced.
                        fetch_state_r <= (fetch_beats_left_r == 4'd1) ? FETCH_GAP : FETCH_WAIT;
                    end
                end
            end

            FETCH_GAP: begin
                // 1-cycle gap: port 0 has no queued request, SDRAM can
                // service DOC or FB_WRITE if they have pending requests.
                fetch_state_r <= FETCH_READ;
            end

            default: fetch_state_r <= FETCH_IDLE;
            endcase
        end
    end

    // Drive read port — SDRAM runs at 108 MHz via CDC, ample bandwidth headroom
    assign fb_read_port.addr    = fetch_bank_base_r + fetch_addr_r;
    assign fb_read_port.data    = 32'd0;
    assign fb_read_port.byte_en = 4'b1111;
    assign fb_read_port.wr      = 1'b0;
    assign fb_read_port.rd      = read_request;
    assign fb_read_port.burst   = fetch_use_burst_w;

    assign dbg_fifo_level_o = fifo_count_clamped_w;
    assign dbg_fifo_highwater_o = dbg_fifo_highwater_r;
    assign dbg_fifo_overflow_o = dbg_fifo_overflow_r;
    assign dbg_fetch_start_o = dbg_fetch_start_r;
    assign dbg_fetch_done_o = dbg_fetch_done_r;
    assign dbg_read_blocked_o = dbg_read_blocked_r;
    assign dbg_yield_busy_o = dbg_yield_busy_r;
    assign dbg_late_line_o = dbg_late_line_r;
    assign dbg_line_not_ready_o = dbg_line_not_ready_r;
    assign dbg_line_lag_max_o = dbg_line_lag_max_r;
    assign dbg_ready_phase_err_o = dbg_ready_phase_err_r;
    assign dbg_vsync_raw_o = dbg_vsync_raw_r;
    assign dbg_frame_start_accept_o = dbg_frame_start_accept_r;
    assign dbg_frame_start_reject_o = dbg_frame_start_reject_r;
    assign dbg_flags_o = {
        fifo_full_w,                 // [7]
        fifo_busy_w,                 // [6]
        (fetch_state_r != FETCH_IDLE), // [5]
        fb_read_port.available,      // [4]
        fb_read_port.ready,          // [3]
        fb_write_port.available,     // [2]
        (dbg_fifo_overflow_r != 8'd0), // [1]
        (dbg_line_not_ready_r != 8'd0) // [0]
    };

    // =========================================================================
    // Line Buffer — 1 pixel per entry (matches DDR3 architecture)
    // =========================================================================
    //
    // Single BRAM array: 2 banks x 1024 entries x 18 bits (RGB666).
    // Write port: clk (54 MHz) — serialized SDRAM read responses
    // Read port: clk_pixel (27 MHz) — HDMI pixel output
    //
    // Previous experiments (EXP 1-3) showed that the even/odd pixel mux
    // between two separate BRAMs causes ghosting artifacts regardless of
    // pipeline depth or register placement. This approach eliminates the
    // mux entirely by storing 1 pixel per entry (like the working DDR3
    // framebuffer), serializing the 2-pixel SDRAM words through a small
    // buffer on the write side.

    reg [COLOR_BITS-1:0] line_buf [0:2047] /* synthesis syn_ramstyle="block_ram" */;

    // ---- Write side (clk domain, 54 MHz) ----
    // Each 32-bit SDRAM word contains 2 packed RGB565 pixels.
    // SDRAM ready can pulse on consecutive cycles during burst reads,
    // so we buffer pixels and drain 1 per cycle to the single-port BRAM.

    // ---- Read FIFO: buffer raw 32-bit SDRAM words (single write port) ----
    // Replaces the 4-entry px_buf that used simultaneous 2-write push.
    // Gowin distributed RAM has a single write port; the old dual-write pattern
    // forced register duplication and caused pixel data corruption (ghosting).
    localparam RD_FIFO_DEPTH = 8;
    localparam RD_FIFO_ADDR_BITS = 3;
    reg [31:0] rd_fifo [0:RD_FIFO_DEPTH-1];
    reg [RD_FIFO_ADDR_BITS:0] rd_fifo_wr_ptr, rd_fifo_rd_ptr;
    wire [RD_FIFO_ADDR_BITS:0] rd_fifo_count = rd_fifo_wr_ptr - rd_fifo_rd_ptr;
    wire rd_fifo_empty = (rd_fifo_wr_ptr == rd_fifo_rd_ptr);

    // Response handler: pop 32-bit words and write 2 pixels sequentially.
    // Matches the DDR3 framebuffer's rd_pixel_active / rd_pixel_idx pattern.
    reg [31:0] rd_word_latched_r;
    reg        rd_pixel_idx_r;      // 0 = even pixel [15:0], 1 = odd pixel [31:16]
    reg        rd_pixel_active_r;
    wire rd_fifo_push = lb_wr_w && !rd_fifo_count[RD_FIFO_ADDR_BITS];
    assign dbg_fault_event_o = {ready_phase_err_w,
        display_line_step_w && !line_ready_w, late_line_w && !late_line_prev_r,
        lb_wr_w && rd_fifo_count[RD_FIFO_ADDR_BITS], wr_drop_w};
    assign dbg_frame_event_o = frame_start_w;
    wire px_empty = rd_fifo_empty && !rd_pixel_active_r;
    reg [10:0] lb_wr_pixel_x;
    reg [3:0] row_shift0, row_shift1;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin row_shift0 <= 0; row_shift1 <= 0; end
        else if (rd_pixel_active_r && lb_wr_pixel_x == 0) begin
            if (fetch_bank_r)
                row_shift1 <= (MIXED_ROWS && rd_word_latched_r[31:4] == 28'hD7BDE7B) ? rd_word_latched_r[3:0] : 4'd0;
            else
                row_shift0 <= (MIXED_ROWS && rd_word_latched_r[31:4] == 28'hD7BDE7B) ? rd_word_latched_r[3:0] : 4'd0;
        end
    end

    // Push 1 word per SDRAM ready pulse (single write port — no multi-write)
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rd_fifo_wr_ptr <= '0;
        end else if (fetch_start_pulse_w) begin
            rd_fifo_wr_ptr <= '0;
        end else if (rd_fifo_push) begin
            rd_fifo[rd_fifo_wr_ptr[RD_FIFO_ADDR_BITS-1:0]] <= fb_read_port.q;
            rd_fifo_wr_ptr <= rd_fifo_wr_ptr + 1;
        end
    end

    // Pop + extract: latch word, then write 2 pixels sequentially to line buffer.
    // Even pixel (bits [15:0]) first, then odd pixel (bits [31:16]).
    // RGB565→RGB666 conversion at extraction time.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rd_fifo_rd_ptr <= '0;
            rd_word_latched_r <= 32'd0;
            rd_pixel_idx_r <= 1'b0;
            rd_pixel_active_r <= 1'b0;
            lb_wr_pixel_x <= 11'd0;
        end else if (fetch_start_pulse_w) begin
            rd_fifo_rd_ptr <= '0;
            rd_pixel_idx_r <= 1'b0;
            rd_pixel_active_r <= 1'b0;
            lb_wr_pixel_x <= 11'd0;
        end else if (rd_pixel_active_r) begin
            // Extract pixel from latched word and write to line buffer
            line_buf[{fetch_bank_r, lb_wr_pixel_x[9:0]}] <=
                (TEST_PATTERN == 1) ? test_pixel(lb_wr_pixel_x[9:0]) :
                rd_pixel_idx_r ? rgb565_to_666(rd_word_latched_r[31:16]) :
                                 rgb565_to_666(rd_word_latched_r[15:0]);
            lb_wr_pixel_x <= lb_wr_pixel_x + 11'd1;
            if (rd_pixel_idx_r)
                rd_pixel_active_r <= 1'b0;
            rd_pixel_idx_r <= ~rd_pixel_idx_r;
        end else if (!rd_fifo_empty && TEST_PATTERN != 5) begin
            // Pop next word from FIFO and start pixel extraction
            rd_word_latched_r <= rd_fifo[rd_fifo_rd_ptr[RD_FIFO_ADDR_BITS-1:0]];
            rd_fifo_rd_ptr <= rd_fifo_rd_ptr + 1;
            rd_pixel_idx_r <= 1'b0;
            rd_pixel_active_r <= 1'b1;
        end
    end

    // TEST_PATTERN==5: SDRAM bypass — write fb_data directly to line buffer.
    // Bypasses FIFO, SDRAM, px_buf entirely. Tests line buffer + display pipeline
    // in isolation from the SDRAM round-trip.
    //
    // Sync strategy: use frame_start_w (scan_timer vsync) for frame boundaries,
    // but defer the reset until a clean line boundary (bypass_x_r wraps) to
    // avoid mid-line x corruption. The scan_timer and HDMI display have
    // slightly different frame rates (~59.94 Hz vs ~60.0 Hz), causing a slow
    // vertical scroll (~1 full cycle every ~17 seconds). This is an inherent
    // limitation of the 2-bank line buffer without full-frame storage — the
    // scroll confirms the line buffer + display pipeline is clean.
    generate if (TEST_PATTERN == 5) begin : gen_bypass
        reg [10:0] bypass_x_r;
        reg [8:0]  bypass_y_r;
        reg        bp_sync_pending_r;

        always @(posedge clk or negedge rst_n) begin
            if (!rst_n) begin
                bypass_x_r <= 11'd0;
                bypass_y_r <= 9'd0;
                bp_sync_pending_r <= 1'b0;
            end else begin
                // Mark frame sync pending on scan_timer vsync
                if (frame_start_w)
                    bp_sync_pending_r <= 1'b1;

                if (fb_we_r) begin
                    line_buf[{bypass_y_r[0], bypass_x_r[9:0]}] <= fb_data_r;
                    if (bypass_x_r == fb_width - 11'd1) begin
                        bypass_x_r <= 11'd0;
                        // Apply frame sync at clean line boundary only
                        if (bp_sync_pending_r) begin
                            bypass_y_r <= 9'd0;
                            bp_sync_pending_r <= 1'b0;
                        end else begin
                            bypass_y_r <= bypass_y_r + 9'd1;
                        end
                    end else begin
                        bypass_x_r <= bypass_x_r + 11'd1;
                    end
                end
            end
        end
    end endgenerate

    // ---- Read side (clk_pixel domain, 27 MHz) ----
    // Bank = line parity, computed directly from hdmi_cy — no CDC needed.
    wire [9:0] display_cy_offset_px_w = hdmi_cy - v_border_px_r;
    wire native_view = (GS_VIEW != 0) && fb_height_px_r == 10'd200;
    wire rd_bank_w = native_view ? display_cy_offset_px_w[0] : display_cy_offset_px_w[1];

    // =========================================================================
    // Output path — clk_pixel domain (27 MHz)
    // =========================================================================

    reg [10:0] fb_width_px_r;
    reg [9:0]  fb_height_px_r;
    reg [10:0] h_border_px_r;
    reg [9:0]  v_border_px_r;

    always @(posedge clk_pixel) begin
        fb_width_px_r <= display_width;
        fb_height_px_r <= display_height;
        h_border_px_r <= (HDMI_WIDTH - display_width) >> 1;
        v_border_px_r <= display_top_margin;
    end

    wire in_v_active_px_w = (hdmi_cy >= v_border_px_r) &&
                             (hdmi_cy < v_border_px_r + (native_view ? 10'd200 : {fb_height_px_r[8:0], 1'b0}));

    // EXP 20: Explicit BSRAM read register + pipeline alignment.
    //
    // The line buffer is inferred as BSRAM (syn_ramstyle="block_ram"), which has
    // synchronous reads — but the original code used a wire assignment
    // (line_buf[addr]) that implies async read. This mismatch causes:
    //   1) Ambiguous read-port clock selection by the synthesizer
    //   2) Unconstrained timing path from address to data
    //   3) in_active_px_r / scanline_dim_r 1 cycle ahead of pixel data
    //
    // Fix: explicitly register the BSRAM read output on clk_pixel, and delay
    // the control signals to match.

    wire [10:0] next_cx_w = hdmi_cx + 11'd3;
    wire        next_in_h_active_w = (next_cx_w >= {1'b0, h_border_px_r}) &&
                                      (next_cx_w < {1'b0, h_border_px_r} + fb_width_px_r);
    wire [9:0]  next_fb_x_w = next_cx_w[9:0] - h_border_px_r[9:0];

    // Pipeline stage 1: address register + control flags (posedge N)
    reg [10:0] lb_rd_addr;
    reg in_active_s1_r;
    reg scanline_dim_s1_r;

    always @(posedge clk_pixel) begin
        if (next_in_h_active_w && in_v_active_px_w)
            lb_rd_addr <= {rd_bank_w, next_fb_x_w[9:0]};
        else
            // During blanking use the existing synchronous read port to
            // preview pixel zero of the next SHR row. Both copies use one
            // bank. At odd y, the upcoming bank is the opposite parity.
            lb_rd_addr <= CYCLO_SIDES ? {~hdmi_cy[1], 10'd0} : 11'd0;
        in_active_s1_r <= next_in_h_active_w && in_v_active_px_w;
        scanline_dim_s1_r <= scanline_en && !native_view && hdmi_cy[0];
    end

    // Pipeline stage 2: BSRAM read register + delayed control (posedge N+1)
    // This gives the synthesizer a clear clk_pixel read clock for the BSRAM
    // and ensures deterministic 1-cycle read latency.
    reg [COLOR_BITS-1:0] lb_rd_data_r;
    reg in_active_px_r;
    reg scanline_dim_r;

    always @(posedge clk_pixel) begin
        lb_rd_data_r <= (TEST_PATTERN == 2) ?
            test_pixel(lb_rd_addr[9:0]) : line_buf[lb_rd_addr];
        in_active_px_r <= in_active_s1_r;
        scanline_dim_r <= scanline_dim_s1_r;
    end

    // EXP 22: Binary threshold — non-zero pixel data → white, zero → black.
    // This makes ghost pixels maximally visible by eliminating color ambiguity.
    wire [23:0] active_rgb_w = (THRESHOLD_DIAG != 0) ?
        (lb_rd_data_r != {COLOR_BITS{1'b0}} ? 24'hFFFFFF : 24'h000000) :
        torgb(lb_rd_data_r);
    // The measured Cyclo edge nibbles select entry zero, except on
    // glyph rows 185..191. Hold row 184's palette-8 background there.
    // Read the displayed bank after SDRAM prefetch, so even a mixed
    // palette word follows the same generation as the visible SHR row.
    reg [COLOR_BITS-1:0] side_color;
    reg side_row;
    always @(posedge clk_pixel) begin
        if (!rst_n)
            side_row <= 1'b0;
        else if (hdmi_cx == 11'd840 && hdmi_cy[0]) begin
            // Previous odd HDMI y = 39 + 2 * native row.
            side_row <= (hdmi_cy >= 39 && hdmi_cy <= 149) ||
                        (hdmi_cy >= 397 && hdmi_cy <= 437);
            if (hdmi_cy < 409 || hdmi_cy > 421)
                side_color <= lb_rd_data_r;
        end
    end
    // Change the selection only during HDMI blanking. Losing live SHR
    // cancels it immediately. No changes to line prefetch or history RAM.
    reg cyclo_frame;
    always @(posedge clk_pixel) begin
        if (!rst_n || !cyclo_live_i)
            cyclo_frame <= 1'b0;
        else if (hdmi_cx == 0 && hdmi_cy == 480)
            cyclo_frame <= (CYCLO_SIDES == 2) || cyclo_i;
    end
    wire diagnostic = (CYCLO_SIDES != 0) && cyclo_live_i;
    wire use_side = diagnostic && cyclo_frame && side_row && !raster_foreground;
    wire [23:0] border_rgb_w = torgb(use_side ? side_color :
                                    rgb565_to_666(rgb666_to_565(border_color)));

    // Metadata travels with the fetched row; synchronize while the bank
    // is prefetched, then use the same bank as the displayed pixels.
    (* ASYNC_REG="TRUE" *) reg [7:0] shift_p1, shift_p2;
    always @(posedge clk_pixel) begin
        shift_p1 <= {row_shift1,row_shift0};
        shift_p2 <= shift_p1;
    end
    wire [3:0] displayed_shift = rd_bank_w ? shift_p2[7:4] : shift_p2[3:0];
    wire pll_right = MIXED_ROWS && fb_width_px_r == 640 &&
                     hdmi_cx >= 639 && hdmi_cx < 639 + {displayed_shift,1'b0};
    wire [23:0] pixel_rgb_w = (in_active_px_r && !(RASTER_FOREGROUND && raster_foreground && !pll_right)) ? active_rgb_w : border_rgb_w;

    wire [23:0] dimmed_rgb_w = {1'b0, pixel_rgb_w[23:17],
                                 1'b0, pixel_rgb_w[15:9],
                                 1'b0, pixel_rgb_w[7:1]};

    // Matte outside the 240-row native raster. The RGB mux is one
    // HDMI pixel ahead, as in gs_border_history.
    wire matte = native_view && ((hdmi_cx == 857 ? (hdmi_cy < 119 || hdmi_cy >= 359) :
                                                       (hdmi_cy < 120 || hdmi_cy >= 360)) ||
                 (GS_VIEW == 320 && (hdmi_cx < 179 || hdmi_cx >= 539)));
    wire [23:0] final_rgb_w = (sleep_i || matte) ? 24'd0 :
                               scanline_dim_r ? dimmed_rgb_w : pixel_rgb_w;

    assign r_o = final_rgb_w[23:16];
    assign g_o = final_rgb_w[15:8];
    assign b_o = final_rgb_w[7:0];

endmodule
