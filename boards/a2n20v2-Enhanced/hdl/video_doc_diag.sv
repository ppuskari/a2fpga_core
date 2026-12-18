// A7R5 video/DOC observer: passive taps only, no SDRAM/renderer backpressure.
// Compact V1-compatible observer for the nearly full GW2AR-18.
// All inputs and counters live in the 54 MHz client clock domain.
// Fault counters saturate at 255, latency at 4095 clocks. Frames and
// DOC traffic counts retain their original widths. Snapshot is still atomic.
// SPACE6:A00000 read captures one immutable snapshot; write A5 clears stats.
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
    function automatic [15:0] inc16(input [15:0] x);
        inc16 = (&x) ? x : x + 16'd1;
    endfunction
    function automatic [31:0] inc32(input [31:0] x);
        inc32 = (&x) ? x : x + 32'd1;
    endfunction

    function automatic [7:0] inc8(input [7:0] x);
        inc8 = (&x) ? x : x + 8'd1;
    endfunction
    function automatic [11:0] inc12(input [11:0] x);
        inc12 = (&x) ? x : x + 12'd1;
    endfunction

    reg [15:0] frames_r;
    reg [7:0] wr_drop_r, rd_drop_r, late_r, notready_r, unexpected_r;
    reg [7:0] chunk_miss_r, doc_overlap_r, doc_orphan_r, doc_busy_r;
    reg [7:0] apple_overlap_r, apple_orphan_r;
    reg [31:0] doc_req_r, doc_ready_r;
    reg doc_pending_r, apple_pending_r;
    reg [11:0] doc_age_r, apple_age_r, doc_max_r, apple_max_r;
    wire [11:0] doc_age_next_w = inc12(doc_age_r);
    wire [11:0] apple_age_next_w = inc12(apple_age_r);
    // No wide variable-index barrel mux and no reset mux on every saved bit.
    // Snapshot-valid masks the uninitialized fields before the first capture.
    reg snap_valid_r;
    reg [6:0] snap_mode_r;
    reg [15:0] snap_frames_r;
    reg [7:0] snap_wr_drop_r, snap_rd_drop_r, snap_late_r, snap_notready_r, snap_unexpected_r;
    reg [7:0] snap_chunk_miss_r, snap_doc_overlap_r, snap_doc_orphan_r, snap_doc_busy_r;
    reg [7:0] snap_apple_overlap_r, snap_apple_orphan_r;
    reg [31:0] snap_doc_req_r, snap_doc_ready_r;
    reg [11:0] snap_doc_max_r, snap_apple_max_r;
    wire clear_w = spi_wr_i && spi_wr_addr_i == 24'hA00000 &&
                   spi_wr_data_i == 8'ha5;

    // Track oldest uncompleted request; if overlap occurs the owner is
    // ambiguous, flagged separately. Max is outstanding age in client clocks,
    // including a request that never completes. Clear does not cancel ownership.
    always @(posedge clk) begin
        if (!rst_n) begin
            doc_pending_r <= 0; doc_age_r <= 0;
            apple_pending_r <= 0; apple_age_r <= 0;
        end else begin
            if (doc_pending_r) begin
                if (doc_ready_i) begin
                    doc_pending_r <= doc_req_i; doc_age_r <= 0;
                end else doc_age_r <= doc_age_next_w;
            end else if (doc_req_i && !doc_ready_i) begin
                doc_pending_r <= 1; doc_age_r <= 0;
            end
            if (apple_pending_r) begin
                if (apple_ready_i) begin
                    apple_pending_r <= apple_req_i; apple_age_r <= 0;
                end else apple_age_r <= apple_age_next_w;
            end else if (apple_req_i && !apple_ready_i) begin
                apple_pending_r <= 1; apple_age_r <= 0;
            end
        end
    end

    always @(posedge clk) begin
        if (!rst_n || clear_w) begin
            frames_r <= 0; wr_drop_r <= 0; rd_drop_r <= 0;
            late_r <= 0; notready_r <= 0; unexpected_r <= 0;
            chunk_miss_r <= 0; doc_req_r <= 0; doc_ready_r <= 0;
            doc_max_r <= 0; doc_overlap_r <= 0; doc_orphan_r <= 0; doc_busy_r <= 0;
            apple_max_r <= 0; apple_overlap_r <= 0; apple_orphan_r <= 0;
        end else begin
            if (frame_i) frames_r <= inc16(frames_r);
            if (fb_fault_i[0]) wr_drop_r <= inc8(wr_drop_r);
            if (fb_fault_i[1]) rd_drop_r <= inc8(rd_drop_r);
            if (fb_fault_i[2]) late_r <= inc8(late_r);
            if (fb_fault_i[3]) notready_r <= inc8(notready_r);
            if (fb_fault_i[4]) unexpected_r <= inc8(unexpected_r);
            if (apple_chunk_miss_i) chunk_miss_r <= inc8(chunk_miss_r);
            if (doc_req_i) doc_req_r <= inc32(doc_req_r);
            if (doc_ready_i) doc_ready_r <= inc32(doc_ready_r);
            if (doc_pending_r && doc_age_next_w > doc_max_r) doc_max_r <= doc_age_next_w;
            if (apple_pending_r && apple_age_next_w > apple_max_r) apple_max_r <= apple_age_next_w;
            if (doc_req_i && doc_pending_r && !doc_ready_i) doc_overlap_r <= inc8(doc_overlap_r);
            if (doc_ready_i && !doc_pending_r && !doc_req_i) doc_orphan_r <= inc8(doc_orphan_r);
            if (doc_req_i && !doc_available_i) doc_busy_r <= inc8(doc_busy_r);
            if (apple_req_i && apple_pending_r && !apple_ready_i) apple_overlap_r <= inc8(apple_overlap_r);
            if (apple_ready_i && !apple_pending_r && !apple_req_i) apple_orphan_r <= inc8(apple_orphan_r);
        end
    end

    // V1 wire layout unchanged. High bytes of compact fault counters are
    // zero; the high nibble of each maximum latency field is zero.
    // Capture all fields on one edge; no live events lost while MCU reads.
    wire snap_capture_w = spi_rd_i && spi_rd_addr_i == 24'hA00000;
    always @(posedge clk) begin
        if (snap_capture_w) begin
            snap_mode_r <= {apple_pending_r,doc_pending_r,mode_i};
            snap_frames_r <= frames_r;
            snap_wr_drop_r <= wr_drop_r; snap_rd_drop_r <= rd_drop_r;
            snap_late_r <= late_r; snap_notready_r <= notready_r;
            snap_unexpected_r <= unexpected_r;
            snap_doc_req_r <= doc_req_r; snap_doc_ready_r <= doc_ready_r;
            snap_doc_max_r <= doc_max_r; snap_doc_overlap_r <= doc_overlap_r;
            snap_doc_orphan_r <= doc_orphan_r; snap_doc_busy_r <= doc_busy_r;
            snap_chunk_miss_r <= chunk_miss_r; snap_apple_max_r <= apple_max_r;
            snap_apple_overlap_r <= apple_overlap_r; snap_apple_orphan_r <= apple_orphan_r;
        end
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            spi_rd_valid_o <= 0; spi_rd_data_o <= 0; snap_valid_r <= 0;
        end else begin
            spi_rd_valid_o <= spi_rd_i;
            spi_rd_data_o <= 0;
            if (snap_capture_w) begin
                snap_valid_r <= 1;
                spi_rd_data_o <= 8'h56;
            end else if (spi_rd_i && snap_valid_r && spi_rd_addr_i[23:6] == 18'h28000) begin
                case (spi_rd_addr_i[5:0])
                    6'd1: spi_rd_data_o <= 8'h44;
                    6'd2: spi_rd_data_o <= 8'h01;
                    6'd3: spi_rd_data_o <= {1'b0,snap_mode_r};
                    6'd4: spi_rd_data_o <= snap_frames_r[7:0];
                    6'd5: spi_rd_data_o <= snap_frames_r[15:8];
                    6'd6: spi_rd_data_o <= snap_wr_drop_r;
                    6'd8: spi_rd_data_o <= snap_rd_drop_r;
                    6'd10: spi_rd_data_o <= snap_late_r;
                    6'd12: spi_rd_data_o <= snap_notready_r;
                    6'd14: spi_rd_data_o <= snap_unexpected_r;
                    6'd16: spi_rd_data_o <= snap_doc_req_r[7:0];
                    6'd17: spi_rd_data_o <= snap_doc_req_r[15:8];
                    6'd18: spi_rd_data_o <= snap_doc_req_r[23:16];
                    6'd19: spi_rd_data_o <= snap_doc_req_r[31:24];
                    6'd20: spi_rd_data_o <= snap_doc_ready_r[7:0];
                    6'd21: spi_rd_data_o <= snap_doc_ready_r[15:8];
                    6'd22: spi_rd_data_o <= snap_doc_ready_r[23:16];
                    6'd23: spi_rd_data_o <= snap_doc_ready_r[31:24];
                    6'd24: spi_rd_data_o <= snap_doc_max_r[7:0];
                    6'd25: spi_rd_data_o <= {4'b0,snap_doc_max_r[11:8]};
                    6'd26: spi_rd_data_o <= snap_doc_overlap_r;
                    6'd28: spi_rd_data_o <= snap_doc_orphan_r;
                    6'd30: spi_rd_data_o <= snap_doc_busy_r;
                    6'd32: spi_rd_data_o <= snap_chunk_miss_r;
                    6'd34: spi_rd_data_o <= snap_apple_max_r[7:0];
                    6'd35: spi_rd_data_o <= {4'b0,snap_apple_max_r[11:8]};
                    6'd36: spi_rd_data_o <= snap_apple_overlap_r;
                    6'd38: spi_rd_data_o <= snap_apple_orphan_r;
                    default: spi_rd_data_o <= 8'h00;
                endcase
            end
        end
    end
endmodule
