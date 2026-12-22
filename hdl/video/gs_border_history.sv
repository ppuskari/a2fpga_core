// NTSC SHR perimeter. Three 1K banks in one 4096x4 simple dual-port RAM.
// Writer, pending and displayed banks never overlap. Skip publication when
// HDMI is late. Keep the pending bank stable until the return toggle arrives.
module gs_border_history #(
    parameter [11:0] FIRST_TICK = 12'd1200
)(
    input wire clk, pix, rst_n,
    input wire hsync, vsync,
    input wire [8:0] line,
    input wire [3:0] color,
    input wire shr,
    input wire live_shr,
    input wire [9:0] x, y,
    output wire replay,
    output wire foreground,
    output reg [3:0] sample
);
    reg [3:0] mem [0:4095];
    // Banked live mode samples for native rows 195..199.
    reg [4:0] border_mode [0:2];
    reg [1:0] wr, pending, display_bank;
    reg request, ack, valid;
    (* ASYNC_REG="TRUE" *) reg ack1, ack2, req1, req2;
    reg [11:0] countdown;
    reg [4:0] col;
    reg [8:0] row;
    reg [8:0] expected;
    reg started;
    wire take = countdown == 0 && col < 23;
    wire [2:0] mode_wr_index = row[2:0] - 3'd3;
    always @(posedge clk)
        if (rst_n && take && !hsync && col == 11 && row >= 195 && row < 200)
            border_mode[wr][mode_wr_index] <= !live_shr;
    wire bottom = row >= 200 && row < 220;
    wire upper = row >= 242;
    // 0..399: two edge colors per SHR line. 472..511: top (one per line).
    // 512..831: first 16 lower bins. 832..991: remaining bins at stride 8.
    function automatic [9:0] address(input [7:0] r, input [4:0] c, input low);
        reg [4:0] n;
        begin
            n = r[4:0] - 5'd8;
            if (low)
                address = c[4] ? 10'd832 + {2'b00,n,c[2:0]} : {1'b1,n,c[3:0]};
            else
                address = {1'b0,r,c[4]};
        end
    endfunction
    wire [7:0] wr_row = upper ? row[7:0] - 8'd6 : row[7:0];
    wire edge_take = (row < 200 && (col == 0 || col == 22)) ||
                     (upper && col == 11);
    always @(posedge clk)
        if (take && (bottom || edge_take) && !hsync && rst_n)
            mem[{wr,address(wr_row,col,bottom)}] <= color;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr <= 0; pending <= 2; request <= 0;
            ack1 <= 0; ack2 <= 0; started <= 0;
            row <= 0; countdown <= FIRST_TICK; col <= 0; expected <= 0;
        end else begin
            ack1 <= ack; ack2 <= ack1;
            if (hsync) begin
                row <= line;
                countdown <= FIRST_TICK; col <= 0;
            end else begin
                if (col < 23) begin
                    if (countdown != 0) countdown <= countdown - 1'b1;
                    else begin
                        countdown <= 12'd95;
                        col <= col + 1'b1;
                    end
                end
                if (take && col == 22 && row == expected)
                    expected <= row == 219 ? 9'd242 : expected + 1'b1;
            end
            if (vsync) begin
                started <= 1;
                expected <= 0;
                if (started && expected == 262 && shr && ack2 == request) begin
                    pending <= wr;
                    request <= ~request;
                    wr <= wr == 2 ? 0 : wr + 1'b1;
                end
            end
        end
    end

    // Bundled bank number settles during the two-stage request crossing.
    // Commit in HDMI blanking, well before the first replayed pixel.
    always @(posedge pix or negedge rst_n) begin
        if (!rst_n) begin
            req1 <= 0; req2 <= 0; ack <= 0; valid <= 0; display_bank <= 2;
        end else begin
            req1 <= request; req2 <= req1;
            if (x == 0 && y == 480 && req2 != ack) begin
                display_bank <= pending;
                ack <= req2;
                valid <= 1;
            end
        end
    end
    // 480p wraps lines 242..261 above line 0. Predict the next pixel for
    // synchronous RAM, including the final blanking pixel before x=0.
    // Match the framebuffer's +3 address lookahead and two-stage pipeline.
    wire [9:0] replay_x = x + 10'd1;
    wire [9:0] ahead = x >= 718 ? 10'd0 : x + 10'd2;
    wire [9:0] next_y = x == 857 ? (y == 524 ? 10'd0 : y + 1'b1) : y;
    // R5: independent spatial offsets; leave capture and bank timing unchanged.
    wire lower = next_y >= 430 && next_y < 480;
    wire [7:0] lower_row = next_y >= 470 ? 8'd219 : next_y[8:1] - 8'd15;
    wire [7:0] side_row = next_y < 42 ? 8'd0 : next_y[8:1] - 8'd21;
    wire [7:0] rd_row = lower ? lower_row : next_y < 40 ? next_y[8:1] - 8'd20 : side_row;
    wire [4:0] rd_col = next_y < 40 ? 5'd0 : ahead[9:5];
    always @(posedge pix)
        sample <= mem[{display_bank,address(rd_row,rd_col,lower)}];
    // Only the experimental ten-pixel overlap strip overrides active SHR.
    wire [2:0] mode_rd_index = y[3:1] - 3'd7;
    assign foreground = valid && y >= 430 && y < 440 && x < 720 &&
                        border_mode[display_bank][mode_rd_index];
    assign replay = valid && y < 480 && x < 720 &&
                    (y < 40 || y >= 430 || replay_x < 40 || replay_x >= 680);
endmodule
