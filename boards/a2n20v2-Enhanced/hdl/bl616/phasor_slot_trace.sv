// M11-A3.1: passive, bounded slot-4 export. One 512 x 32-bit RAM;
// no additional AY, VIA, audio path, Apple-bus readback or IRQ logic.
// SPI LOCAL $800420..43f, mutually exclusive with MBT2 diagnostics.
// PST1 record: [31:17] 0.5 ms ticks, [16] DEVSEL, [15:8] offset, [7:0] data.
module phasor_slot_trace #(
    parameter integer TICK_CYCLES = 27000
) (
    input  wire clk_i,
    input  wire rst_n_i,
    input  wire apple_reset_n_i,
    input  wire event_i,
    input  wire [16:0] event_data_i,
    input  wire reg_wr_i,
    input  wire [4:0] wr_addr_i,
    input  wire [7:0] wr_data_i,
    input  wire [4:0] rd_addr_i,
    output reg [7:0] rd_data_o
);
    reg armed_r, full_r, invalid_r, timeout_r, started_r;
    reg [9:0] count_r;
    reg [14:0] ticks_r;
    localparam integer DIV_BITS = $clog2(TICK_CYCLES);
    localparam [DIV_BITS-1:0] DIV_LIMIT = DIV_BITS'(TICK_CYCLES-1);
    reg [DIV_BITS-1:0] div_r;
    reg [8:0] index_r;
    (* no_rw_check *) reg [31:0] records [0:511];
    reg [31:0] record_r;
    wire command_w = reg_wr_i && wr_addr_i == 5'd4;
    wire record_w = rst_n_i && apple_reset_n_i && armed_r && event_i &&
        !command_w && !count_r[9];

    // Synchronous simple dual-port RAM (unreset memory; count guards reads).
    always @(posedge clk_i) begin
        if (record_w)
            records[count_r[8:0]] <= {ticks_r,event_data_i};
        if (!armed_r)
            record_r <= records[index_r];
    end

    always @(posedge clk_i or negedge rst_n_i) begin
        if (!rst_n_i) begin
            armed_r <= 1'b0;
            full_r <= 1'b0;
            invalid_r <= 1'b0;
            timeout_r <= 1'b0;
            started_r <= 1'b0;
            count_r <= 10'd0;
            ticks_r <= 15'd0;
            div_r <= '0;
            index_r <= 9'd0;
        end else begin
            if (reg_wr_i && wr_addr_i == 5'd8)
                index_r[7:0] <= wr_data_i;
            if (reg_wr_i && wr_addr_i == 5'd9)
                index_r[8] <= wr_data_i[0];
            if (command_w && wr_data_i == 8'hA8) begin
                armed_r <= apple_reset_n_i;
                full_r <= 1'b0;
                invalid_r <= !apple_reset_n_i;
                timeout_r <= 1'b0;
                started_r <= 1'b0;
                count_r <= 10'd0;
                ticks_r <= 15'd0;
                div_r <= '0;
            end else if (command_w && wr_data_i == 8'h5A) begin
                armed_r <= 1'b0;
                if (armed_r && !apple_reset_n_i)
                    invalid_r <= 1'b1;
            end else if (armed_r) begin
                if (!apple_reset_n_i) begin
                    // A reset during capture invalidates the missing VIA state.
                    armed_r <= 1'b0;
                    invalid_r <= 1'b1;
                end else begin
                    if (record_w) begin
                        started_r <= 1'b1;
                        count_r <= count_r + 1'b1;
                        if (count_r == 10'd511) begin
                            armed_r <= 1'b0;
                            full_r <= 1'b1;
                        end
                    end
                    if (started_r) begin
                        if (div_r == DIV_LIMIT) begin
                            div_r <= '0;
                            if (&ticks_r) begin
                                timeout_r <= 1'b1;
                                armed_r <= 1'b0;
                            end else ticks_r <= ticks_r + 1'b1;
                        end else div_r <= div_r + 1'b1;
                    end
                end
            end
        end
    end

    always @* begin
        case (rd_addr_i)
            5'd0: rd_data_o = 8'h50; // P
            5'd1: rd_data_o = 8'h53; // S
            5'd2: rd_data_o = 8'h54; // T
            5'd3: rd_data_o = 8'h31; // 1
            5'd4: rd_data_o = {3'd0,started_r,timeout_r,invalid_r,full_r,armed_r};
            5'd5: rd_data_o = count_r[7:0];
            5'd6: rd_data_o = {6'd0,count_r[9:8]};
            5'd7: rd_data_o = 8'd2; // ticks per ms
            default: begin
                if (rd_addr_i[4:2] == 3'b100 && !armed_r &&
                    {1'b0,index_r} < count_r)
                    rd_data_o = record_r[8*rd_addr_i[1:0]+:8];
                else rd_data_o = 8'd0;
            end
        endcase
    end
endmodule
