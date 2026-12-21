// NTSC SHR lower border. Three 1K banks in one 4096x4 simple dual-port RAM.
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
    input wire [9:0] x, y,
    output wire replay,
    output reg [3:0] sample
);
    reg [3:0] mem [0:4095];
    reg [1:0] wr, pending, display_bank;
    reg request, ack, valid;
    (* ASYNC_REG="TRUE" *) reg ack1, ack2, req1, req2;
    reg [11:0] tick;
    reg [6:0] phase;
    reg [4:0] col;
    reg [8:0] row;
    reg [4:0] complete;
    reg started;
    wire take = tick >= FIRST_TICK && phase == 0 && col < 23;
    wire bottom = row >= 200 && row < 220;
    always @(posedge clk)
        if (take && bottom && !hsync && rst_n)
            mem[{wr,row[4:0],col}] <= color;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr <= 0; pending <= 2; request <= 0;
            ack1 <= 0; ack2 <= 0; started <= 0;
            row <= 0; tick <= 0; col <= 0; phase <= 0; complete <= 0;
        end else begin
            ack1 <= ack; ack2 <= ack1;
            if (hsync) begin
                row <= line;
                tick <= 0; phase <= 0; col <= 0;
            end else begin
                if (tick != 4095) tick <= tick + 1'b1;
                // 54 MHz logic, nominally 3 ticks per scaled pixel.
                if (tick >= FIRST_TICK && col < 23) begin
                    phase <= phase == 95 ? 0 : phase + 1'b1;
                    if (take) col <= col + 1'b1;
                end
                if (take && col == 22 && bottom && row == 9'd200 + {4'd0,complete})
                    complete <= complete + 1'b1;
            end
            if (vsync) begin
                started <= 1;
                complete <= 0;
                if (started && complete == 20 && shr && ack2 == request) begin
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
    // y/2 - 20 maps HDMI 440..479 to Apple 200..219, modulo 32.
    wire [4:0] rd_row = y[5:1] - 5'd20;
    wire [9:0] ahead = x >= 719 ? 0 : x + 1'b1;
    always @(posedge pix)
        sample <= mem[{display_bank,rd_row,ahead[9:5]}];
    assign replay = valid && y >= 440 && y < 480 && x < 720;
endmodule
