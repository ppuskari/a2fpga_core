// R9 experimental event-driven perimeter. Capture in HDMI raster order,
// starting at native line 242; right border belongs to preceding native line.
// Three banks, each 256 entries. Reject incomplete or overflowing frames.
module gs_border_history #(
    parameter [11:0] FIRST_TICK = 12'd1194,
    parameter [11:0] FULL_FIRST_TICK = 12'd1162,
    parameter [11:0] FULL_RIGHT_TICK = 12'd264,
    parameter [9:0] FULL_EDGE = 10'd645,
    parameter [6:0] FULL_RATE = 7'd15
)(
    input wire clk, pix, rst_n,
    input wire hsync, vsync,
    input wire [8:0] line,
    input wire [3:0] color,
    input wire shr, live_shr,
    input wire [9:0] x, y,
    output wire replay, foreground,
    output wire [3:0] sample
);
    // {native viewport row, HDMI x, SHR-disabled, color}
    reg [22:0] events [0:1023];
    reg [1:0] wr, pending, display_bank;
    reg [8:0] count, pending_count, display_count;
    reg request, ack, valid;
    (* ASYNC_REG="TRUE" *) reg ack1, ack2, req1, req2;
    reg started, bad;
    reg [8:0] expected, row;
    reg [11:0] tick;
    reg [9:0] cap_x;
    reg [5:0] phase;
    reg [4:0] last_state;
    reg [17:0] last_pos;
    // Full top/bottom rows have no SHR content. Map the entire 48-slot
    // aperture independently of the 640-pixel active/side-border geometry.
    // The right segment belongs to the previous native row, including
    // the 261->0 transition and the lower-border 219->220 transition.
    // Preserve the existing side geometry for native rows 0..199.
    wire full_row = row >= 242 || (row >= 200 && row < 220);
    wire full_prev = row > 242 || row == 0 || (row > 200 && row <= 220);
    wire full_prev_next = line > 242 || line == 0 || (line > 200 && line <= 220);
    wire [11:0] left_start = full_row ? FULL_FIRST_TICK : FIRST_TICK;
    wire right = tick < (full_prev ? FULL_RIGHT_TICK : 12'd132);
    wire left_active = tick >= left_start;
    wire full_span = right ? full_prev : full_row;
    wire [6:0] phase_sum = {1'b0,phase} + (full_span ? FULL_RATE : 7'd16);
    wire visible_row = row >= 242 || row < 220;
    wire visible_right = row != 242 && (row > 242 || row <= 220);
    wire [7:0] viewport_row = row >= 242 ? row[7:0]-8'd242 : row[7:0]+8'd20;
    wire [7:0] event_row = right ? viewport_row-8'd1 : viewport_row;
    wire [17:0] pos = {event_row,cap_x};
    wire [4:0] state_now = {!live_shr,color};
    wire capture = shr && started && !bad && !hsync &&
                   ((right && visible_right) || (left_active && visible_row));
    wire changed = count == 0 || state_now != last_state;
    wire replace_last = count != 0 && pos == last_pos;
    wire write_event = capture && changed && (replace_last || count < 256);
    wire [7:0] write_index = replace_last ? count[7:0]-8'd1 : count[7:0];
    always @(posedge clk)
        if (rst_n && write_event)
            events[{wr,write_index}] <= {pos,state_now};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr<=0; pending<=2; count<=0; pending_count<=0;
            request<=0; ack1<=0; ack2<=0;
            started<=0; bad<=0; expected<=242; row<=0;
            tick<=0; cap_x<=680; phase<=0; last_state<=0; last_pos<=0;
        end else begin
            ack1<=ack; ack2<=ack1;
            if (!shr) begin
                started<=0; bad<=0; count<=0; expected<=242;
                tick<=0; cap_x<=680; phase<=0;
            end else if (hsync) begin
                row<=line; tick<=0; cap_x<=full_prev_next ? FULL_EDGE : 10'd680; phase<=0;
                if (line==242) begin
                    if (started && !bad && expected==242 && count!=0 &&
                        shr && ack2==request) begin
                        pending<=wr; pending_count<=count; request<=~request;
                        wr<=wr==2 ? 0 : wr+1'b1;
                    end
                    started<=1; bad<=0; count<=0; expected<=243;
                end else if (started) begin
                    if (line!=expected) bad<=1;
                    expected<=line==261 ? 0 : line+1'b1;
                end
            end else begin
                if (tick!=4095) tick<=tick+1'b1;
                // 16 pixels per nominal 53 clocks in normal rows; 15 in full borders.
                // Phase is a calibration parameter, not a measured VGC lock.
                if (tick==left_start-1'b1) begin
                    cap_x<=0; phase<=0;
                end else if (right || left_active) begin
                    if (phase_sum>=53) begin
                        phase<=phase_sum-7'd53;
                        if ((right && cap_x<719) || (left_active && cap_x<(full_row ? FULL_EDGE-1'b1 : 10'd679)))
                            cap_x<=cap_x+1'b1;
                    end else phase<=phase_sum[5:0];
                end
                if (capture && changed) begin
                    if (count!=0 && pos<last_pos) bad<=1;
                    else if (write_event) begin
                        last_state<=state_now; last_pos<=pos;
                        if (!replace_last) count<=count+1'b1;
                    end else bad<=1;
                end
            end
        end
    end

    // Sequential replay. Rewind cursor/state for the second HDMI copy of
    // each native line. Synchronous RAM read has one bubble after a consume.
    reg [8:0] cursor, saved_cursor;
    reg [4:0] state, saved_state;
    reg [22:0] event_q;
    reg ready;
    (* ASYNC_REG="TRUE" *) reg enable_p1, enable_p2;
    always @(posedge pix or negedge rst_n) begin
        if (!rst_n) begin enable_p1<=0; enable_p2<=0; end
        else begin enable_p1<=shr; enable_p2<=enable_p1; end
    end
    wire [9:0] next_y = y==524 ? 10'd0 : y+1'b1;
    wire preline = x>=850 && next_y<480;
    wire active = y<480 && x<720;
    wire [7:0] target_row = preline ? next_y[8:1] : y[8:1];
    wire [9:0] target_x = preline ? 10'd0 : (x<718 ? x+10'd1 : 10'd719);
    wire [17:0] target = {target_row,target_x};
    wire due = enable_p2 && valid && ready && cursor<display_count &&
               (active || preline) && event_q[22:5]<=target;
    always @(posedge pix)
        if (enable_p2) event_q<=events[{display_bank,cursor[7:0]}];

    always @(posedge pix or negedge rst_n) begin
        if (!rst_n) begin
            req1<=0; req2<=0; ack<=0; valid<=0; display_bank<=2;
            display_count<=0; cursor<=0; saved_cursor<=0;
            state<=0; saved_state<=0; ready<=0;
        end else begin
            req1<=request; req2<=req1;
            ready<=1;
            if (!enable_p2) begin
                valid<=0; ack<=req2; cursor<=0; saved_cursor<=0;
                state<=0; saved_state<=0; ready<=0;
            end else if (x==0 && y==480) begin
                if (req2!=ack) begin
                    display_bank<=pending; display_count<=pending_count;
                    ack<=req2; valid<=1;
                end
                cursor<=0; saved_cursor<=0; state<=0; saved_state<=0; ready<=0;
            end else if (x==720 && y<480) begin
                if (!y[0]) begin
                    cursor<=saved_cursor; state<=saved_state; ready<=0;
                end else begin
                    saved_cursor<=cursor; saved_state<=state;
                end
            end else if (due) begin
                state<=event_q[4:0]; cursor<=cursor+1'b1; ready<=0;
            end
        end
    end
    wire [4:0] pixel_state = due ? event_q[4:0] : state;
    assign sample = pixel_state[3:0];
    // GSplus distinguishes border from legacy display. Until physical
    // mode decoding is calibrated, restrict forced border to the native
    // 192..199 transition area; earlier SHR-off can be legacy graphics.
    assign foreground = enable_p2 && valid && active && y>=424 && y<440 && pixel_state[4];
    wire [9:0] replay_x = x + 10'd1;
    assign replay = enable_p2 && valid && active &&
                    (y<40 || y>=440 || replay_x<40 || replay_x>=680 || foreground);
endmodule

// R9B6. Observe the same registered color used by history. The two
// scroller rails bracket a dark blue plateau. Repeated writes vanish
// here, so qualify by native row and transitions, independent of IRQ
// acknowledgement visibility, aux write strobes or CPU cycle counts.
module gs_cyclo_detect (
    input wire clk, rst_n, shr, vsync,
    input wire [8:0] line,
    input wire [3:0] color,
    output reg locked
);
    reg [3:0] prev_color;
    reg [2:0] step;
    reg found;
    wire start_window = line[8:3] == 6'd22; // 176..183
    wire end_window = line[8:3] == 6'd24;   // 192..199
    wire window = start_window || line[8:3] == 6'd23 || end_window;
    always @(posedge clk) begin
        prev_color <= color;
        if (!rst_n || !shr) begin
            step <= 0;
            found <= 0;
            locked <= 0;
        end else if (vsync) begin
            locked <= found;
            found <= 0;
            step <= 0;
        end else if (!window) begin
            step <= 0;
        end else if (color != prev_color) begin
            if (start_window && prev_color == 0 && color == 7)
                step <= 1;
            else case (step)
                1: step <= color == 6 ? 3'd2 : 3'd0;
                2: step <= color == 2 ? 3'd3 : 3'd0;
                3: step <= color == 6 ? 3'd4 : 3'd0;
                4: step <= color == 7 ? 3'd5 : 3'd0;
                5: begin
                    if (end_window && color == 0)
                        found <= 1;
                    step <= 0;
                end
                default: step <= 0;
            endcase
        end
    end
endmodule
