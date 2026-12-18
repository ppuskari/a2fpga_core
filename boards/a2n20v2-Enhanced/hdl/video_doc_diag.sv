// A7R5 video/DOC observer: passive taps only, no SDRAM/renderer backpressure.
// All inputs and counters live in the 54 MHz client clock domain.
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

    reg [15:0] frames_r, wr_drop_r, rd_drop_r, late_r, notready_r, unexpected_r;
    reg [15:0] chunk_miss_r, doc_overlap_r, doc_orphan_r, doc_busy_r;
    reg [15:0] apple_overlap_r, apple_orphan_r;
    reg [31:0] doc_req_r, doc_ready_r;
    reg doc_pending_r, apple_pending_r;
    reg [15:0] doc_age_r, apple_age_r, doc_max_r, apple_max_r;
    reg [319:0] snapshot_r;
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
                end else doc_age_r <= inc16(doc_age_r);
            end else if (doc_req_i && !doc_ready_i) begin
                doc_pending_r <= 1; doc_age_r <= 0;
            end
            if (apple_pending_r) begin
                if (apple_ready_i) begin
                    apple_pending_r <= apple_req_i; apple_age_r <= 0;
                end else apple_age_r <= inc16(apple_age_r);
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
            if (fb_fault_i[0]) wr_drop_r <= inc16(wr_drop_r);
            if (fb_fault_i[1]) rd_drop_r <= inc16(rd_drop_r);
            if (fb_fault_i[2]) late_r <= inc16(late_r);
            if (fb_fault_i[3]) notready_r <= inc16(notready_r);
            if (fb_fault_i[4]) unexpected_r <= inc16(unexpected_r);
            if (apple_chunk_miss_i) chunk_miss_r <= inc16(chunk_miss_r);
            if (doc_req_i) doc_req_r <= inc32(doc_req_r);
            if (doc_ready_i) doc_ready_r <= inc32(doc_ready_r);
            if (doc_pending_r && inc16(doc_age_r) > doc_max_r) doc_max_r <= inc16(doc_age_r);
            if (apple_pending_r && inc16(apple_age_r) > apple_max_r) apple_max_r <= inc16(apple_age_r);
            if (doc_req_i && doc_pending_r && !doc_ready_i) doc_overlap_r <= inc16(doc_overlap_r);
            if (doc_ready_i && !doc_pending_r && !doc_req_i) doc_orphan_r <= inc16(doc_orphan_r);
            if (doc_req_i && !doc_available_i) doc_busy_r <= inc16(doc_busy_r);
            if (apple_req_i && apple_pending_r && !apple_ready_i) apple_overlap_r <= inc16(apple_overlap_r);
            if (apple_ready_i && !apple_pending_r && !apple_req_i) apple_orphan_r <= inc16(apple_orphan_r);
        end
    end

    // Byte order: little endian, 40 bytes; return V at offset 0 and latch
    // all fields on the same edge. Subsequent reads cannot tear.
    always @(posedge clk) begin
        if (!rst_n) begin
            spi_rd_valid_o <= 0; spi_rd_data_o <= 0; snapshot_r <= 0;
        end else begin
            spi_rd_valid_o <= spi_rd_i;
            spi_rd_data_o <= 0;
            if (spi_rd_i && spi_rd_addr_i == 24'hA00000) begin
                snapshot_r <= {apple_orphan_r,apple_overlap_r,apple_max_r,chunk_miss_r,
                               doc_busy_r,doc_orphan_r,doc_overlap_r,doc_max_r,
                               doc_ready_r,doc_req_r,unexpected_r,notready_r,late_r,
                               rd_drop_r,wr_drop_r,frames_r,
                               {1'b0,apple_pending_r,doc_pending_r,mode_i},8'h01,8'h44,8'h56};
                spi_rd_data_o <= 8'h56;
            end else if (spi_rd_i && spi_rd_addr_i[23:6] == 18'h28000 &&
                         spi_rd_addr_i[5:0] < 6'd40) begin
                spi_rd_data_o <= snapshot_r[8*spi_rd_addr_i[5:0] +: 8];
            end
        end
    end
endmodule
