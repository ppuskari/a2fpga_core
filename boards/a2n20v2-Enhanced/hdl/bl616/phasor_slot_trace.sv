// M11-A3.3: lean, bounded slot-4 export. One 256 x 32-bit RAM.
// Reuse existing synchronized 44.1 kHz PCM strobe (no 54 MHz divider).
// PST1 code 0x88: [31:17] maximal-length LFSR state, advanced every
// eight PCM samples, seed 1 = t0. Host maps state to elapsed ticks.
// [16] DEVSEL, [15:8] offset, [7:0] data.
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
    reg [14:0] time_r;
    reg [2:0] phase_r;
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
            records[count_r[7:0]] <= {time_r,event_data_i};
        if (!armed_r)
            record_r <= records[index_r[7:0]];
    end

    always @(posedge clk_i) begin
        if (!rst_n_i) begin
            armed_r <= 1'b0;
            invalid_r <= 1'b0;
            timeout_r <= 1'b0;
            count_r <= 9'd0;
            time_r <= 15'd1;
            phase_r <= 3'd0;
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
                time_r <= 15'd1;
                phase_r <= 3'd0;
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
                        phase_r <= phase_r + 1'b1;
                        if (&phase_r) begin
                            // x^15+x^14+1: 32767 nonzero states; stop before
                            // wrapping to seed so no ambiguous timestamps.
                            if (time_r == 15'h4000) begin
                                timeout_r <= 1'b1;
                                armed_r <= 1'b0;
                            end else time_r <= {time_r[13:0],time_r[14]^time_r[13]};
                        end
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
            5'd7: rd_data_o = 8'h88; // LFSR timestamp, 8 PCM samples per step
            default: begin
                // Privileged MCU exporter validates count before selecting
                // each index. Avoid a 9-bit comparator on raw SPI reads.
                // Empty, armed and high-index reads stay zero.
                if (rd_addr_i[4:2] == 3'b100 && !armed_r && started_w && !index_r[8])
                    rd_data_o = record_r[8*rd_addr_i[1:0]+:8];
                else rd_data_o = 8'd0;
            end
        endcase
    end
endmodule
