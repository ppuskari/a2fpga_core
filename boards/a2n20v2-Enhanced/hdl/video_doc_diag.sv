// A7R5 MICRO: exceptionally small passive observer for GW2AR-18.
// Wire layout V1, mode bit 7 marks presence-only/bucketed telemetry.
// FRAME retains its exact 16-bit saturating counter. All fault/traffic
// fields are occurrence latches, 0=no event, 1=one or more since clear.
// MAXCLK is a lower-bound power-of-two-ish age bucket, not exact.
// No observer outputs affect the framebuffer, DOC or SDRAM datapaths.
module video_doc_diag (
    input wire clk, rst_n,
    input wire frame_i,
    input wire [4:0] fb_fault_i, // bit0 write drop, bit1 read drop, 2 late, 3 not ready, 4 unexpected ready
    input wire apple_chunk_miss_i,
    input wire apple_req_i, apple_ready_i,
    input wire doc_req_i, doc_ready_i, doc_available_i,
    input wire [4:0] mode_i, // lease, Videx, VGC, MCU console, effective 80-col
    input wire spi_wr_i, spi_rd_i,
    input wire [23:0] spi_wr_addr_i, spi_rd_addr_i,
    input wire [7:0] spi_wr_data_i,
    output reg spi_rd_valid_o,
    output reg [7:0] spi_rd_data_o
);
    wire clear_w = spi_wr_i && spi_wr_addr_i == 24'hA00000 && spi_wr_data_i == 8'ha5;
    wire capture_w = spi_rd_i && spi_rd_addr_i == 24'hA00000;

    reg [15:0] frames_r;
    reg [12:0] seen_r, snap_seen_r;
    reg doc_pending_r, apple_pending_r;
    reg [11:0] doc_age_r, apple_age_r;
    reg [6:0] doc_age_seen_r, apple_age_seen_r;
    reg [6:0] snap_doc_age_r, snap_apple_age_r, snap_mode_r;
    reg [15:0] snap_frames_r;
    reg snap_valid_r;

    wire [12:0] events_w = {
        apple_ready_i && !apple_pending_r && !apple_req_i,
        apple_req_i && apple_pending_r && !apple_ready_i,
        doc_req_i && !doc_available_i,
        doc_ready_i && !doc_pending_r && !doc_req_i,
        doc_req_i && doc_pending_r && !doc_ready_i,
        doc_ready_i, doc_req_i, apple_chunk_miss_i, fb_fault_i};

    // The sticky threshold bits replace two full max comparators. Each
    // observed threshold means the oldest request lasted at least 1, 8,
    // 32, 128, 512, 2048 or 4095 client clocks. Pending tracking continues
    // even across G/clear. Simultaneous ready/request hands off ownership.
    wire [6:0] doc_threshold_w = doc_pending_r ?
        {&doc_age_r, doc_age_r[11], doc_age_r[9], doc_age_r[7],
         doc_age_r[5], doc_age_r[3], 1'b1} : 7'b0;
    wire [6:0] apple_threshold_w = apple_pending_r ?
        {&apple_age_r, apple_age_r[11], apple_age_r[9], apple_age_r[7],
         apple_age_r[5], apple_age_r[3], 1'b1} : 7'b0;

    always @(posedge clk) begin
        if (!rst_n) begin
            doc_pending_r <= 0; apple_pending_r <= 0;
            doc_age_r <= 0; apple_age_r <= 0;
        end else begin
            if (doc_pending_r) begin
                if (doc_ready_i) begin
                    doc_pending_r <= doc_req_i; doc_age_r <= 0;
                end else if (!(&doc_age_r)) doc_age_r <= doc_age_r + 12'd1;
            end else if (doc_req_i && !doc_ready_i) begin
                doc_pending_r <= 1; doc_age_r <= 0;
            end
            if (apple_pending_r) begin
                if (apple_ready_i) begin
                    apple_pending_r <= apple_req_i; apple_age_r <= 0;
                end else if (!(&apple_age_r)) apple_age_r <= apple_age_r + 12'd1;
            end else if (apple_req_i && !apple_ready_i) begin
                apple_pending_r <= 1; apple_age_r <= 0;
            end
        end
    end

    always @(posedge clk) begin
        if (!rst_n || clear_w) begin
            frames_r <= 0; seen_r <= 0;
            doc_age_seen_r <= 0; apple_age_seen_r <= 0;
        end else begin
            if (frame_i && !(&frames_r)) frames_r <= frames_r + 16'd1;
            seen_r <= seen_r | events_w;
            doc_age_seen_r <= doc_age_seen_r | doc_threshold_w;
            apple_age_seen_r <= apple_age_seen_r | apple_threshold_w;
        end
    end

    // Atomic and non-destructive capture: only 50 data bits instead of
    // several hundred. No reset mux on stored data: validity guards reads.
    always @(posedge clk) if (capture_w) begin
        snap_seen_r <= seen_r;
        snap_frames_r <= frames_r;
        snap_doc_age_r <= doc_age_seen_r;
        snap_apple_age_r <= apple_age_seen_r;
        snap_mode_r <= {apple_pending_r,doc_pending_r,mode_i};
    end

    function automatic [15:0] age_bucket(input [6:0] bits);
        age_bucket = bits[6] ? 16'd4095 : bits[5] ? 16'd2048 :
                     bits[4] ? 16'd512 : bits[3] ? 16'd128 :
                     bits[2] ? 16'd32 : bits[1] ? 16'd8 :
                     bits[0] ? 16'd1 : 16'd0;
    endfunction
    wire [15:0] doc_bucket_w = age_bucket(snap_doc_age_r);
    wire [15:0] apple_bucket_w = age_bucket(snap_apple_age_r);

    always @(posedge clk) begin
        if (!rst_n) begin
            spi_rd_valid_o <= 0; spi_rd_data_o <= 0; snap_valid_r <= 0;
        end else begin
            spi_rd_valid_o <= spi_rd_i;
            spi_rd_data_o <= 0;
            if (capture_w) begin
                snap_valid_r <= 1;
                spi_rd_data_o <= 8'h56;
            end else if (spi_rd_i && snap_valid_r && spi_rd_addr_i[23:6] == 18'h28000) begin
                case (spi_rd_addr_i[5:0])
                    6'd1: spi_rd_data_o <= 8'h44;
                    6'd2: spi_rd_data_o <= 8'h01;
                    6'd3: spi_rd_data_o <= {1'b1,snap_mode_r};
                    6'd4: spi_rd_data_o <= snap_frames_r[7:0];
                    6'd5: spi_rd_data_o <= snap_frames_r[15:8];
                    6'd6: spi_rd_data_o <= {7'b0,snap_seen_r[0]};
                    6'd8: spi_rd_data_o <= {7'b0,snap_seen_r[1]};
                    6'd10: spi_rd_data_o <= {7'b0,snap_seen_r[2]};
                    6'd12: spi_rd_data_o <= {7'b0,snap_seen_r[3]};
                    6'd14: spi_rd_data_o <= {7'b0,snap_seen_r[4]};
                    6'd16: spi_rd_data_o <= {7'b0,snap_seen_r[6]};
                    6'd20: spi_rd_data_o <= {7'b0,snap_seen_r[7]};
                    6'd24: spi_rd_data_o <= doc_bucket_w[7:0];
                    6'd25: spi_rd_data_o <= doc_bucket_w[15:8];
                    6'd26: spi_rd_data_o <= {7'b0,snap_seen_r[8]};
                    6'd28: spi_rd_data_o <= {7'b0,snap_seen_r[9]};
                    6'd30: spi_rd_data_o <= {7'b0,snap_seen_r[10]};
                    6'd32: spi_rd_data_o <= {7'b0,snap_seen_r[5]};
                    6'd34: spi_rd_data_o <= apple_bucket_w[7:0];
                    6'd35: spi_rd_data_o <= apple_bucket_w[15:8];
                    6'd36: spi_rd_data_o <= {7'b0,snap_seen_r[11]};
                    6'd38: spi_rd_data_o <= {7'b0,snap_seen_r[12]};
                    default: spi_rd_data_o <= 8'h00;
                endcase
            end
        end
    end
endmodule
