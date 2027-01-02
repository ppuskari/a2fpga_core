// M11-A3.2: lean, bounded slot-4 export. One 256 x 32-bit RAM.
// Reuse existing synchronized 44.1 kHz PCM strobe (no 54 MHz divider).
// PST1 [31:17] timestamp in groups of 16 PCM samples (header byte 7=16),
// [16] DEVSEL, [15:8] offset, [7:0] data. 14 significant timestamp bits.
module phasor_slot_trace (
    input  wire clk_i,
    input  wire rst_n_i,
    input  wire apple_reset_n_i,
    input  wire sample_tick_i,
    input  wire event_i,
    input  wire [16:0] event_data_i,
    input  wire reg_wr_i,
    input  wire [4:0] wr_addr_i,
    input  wire [7:0] wr_data_i,
    input  wire [4:0] rd_addr_i,
    output reg [7:0] rd_data_o
);
    reg armed_r, invalid_r, timeout_r;
    reg [8:0] count_r;
    reg [17:0] samples_r;
    reg [8:0] index_r;
    (* no_rw_check *) reg [31:0] records [0:255];
    reg [31:0] record_r;
    wire started_w = |count_r;
    wire full_w = count_r[8];
    wire command_w = reg_wr_i && wr_addr_i == 5'd4;
    wire record_w = rst_n_i && apple_reset_n_i && armed_r && event_i &&
        !command_w && !full_w;

    always @(posedge clk_i) begin
        if (record_w)
            records[count_r[7:0]] <= {1'b0,samples_r[17:4],event_data_i};
        if (!armed_r)
            record_r <= records[index_r[7:0]];
    end

    always @(posedge clk_i) begin
        if (!rst_n_i) begin
            armed_r <= 1'b0;
            invalid_r <= 1'b0;
            timeout_r <= 1'b0;
            count_r <= 9'd0;
            samples_r <= 18'd0;
            index_r <= 9'd0;
        end else begin
            if (reg_wr_i && wr_addr_i == 5'd8)
                index_r[7:0] <= wr_data_i;
            if (reg_wr_i && wr_addr_i == 5'd9)
                index_r[8] <= |wr_data_i;
            if (command_w && wr_data_i == 8'hA8) begin
                armed_r <= apple_reset_n_i;
                invalid_r <= !apple_reset_n_i;
                timeout_r <= 1'b0;
                count_r <= 9'd0;
                samples_r <= 18'd0;
            end else if (command_w && wr_data_i == 8'h5A) begin
                armed_r <= 1'b0;
                if (armed_r && !apple_reset_n_i)
                    invalid_r <= 1'b1;
            end else if (armed_r) begin
                if (!apple_reset_n_i) begin
                    armed_r <= 1'b0;
                    invalid_r <= 1'b1;
                end else begin
                    if (record_w) begin
                        count_r <= count_r + 1'b1;
                        if (&count_r[7:0]) armed_r <= 1'b0;
                    end
                    if (started_w && sample_tick_i) begin
                        if (&samples_r) begin
                            timeout_r <= 1'b1;
                            armed_r <= 1'b0;
                        end else samples_r <= samples_r + 1'b1;
                    end
                end
            end
        end
    end

    always @* begin
        case (rd_addr_i)
            5'd0: rd_data_o = 8'h50;
            5'd1: rd_data_o = 8'h53;
            5'd2: rd_data_o = 8'h54;
            5'd3: rd_data_o = 8'h31;
            5'd4: rd_data_o = {3'd0,started_w,timeout_r,invalid_r,full_w,armed_r};
            5'd5: rd_data_o = count_r[7:0];
            5'd6: rd_data_o = {7'd0,count_r[8]};
            5'd7: rd_data_o = 8'd16; // PCM samples per timestamp tick
            default: begin
                if (rd_addr_i[4:2] == 3'b100 && !armed_r && index_r < count_r)
                    rd_data_o = record_r[8*rd_addr_i[1:0]+:8];
                else rd_data_o = 8'd0;
            end
        endcase
    end
endmodule
