// R9 experimental event-driven perimeter. Capture in HDMI raster order,
// starting at native line 242; right border belongs to preceding native line.
// Three banks, each 256 entries. Reject incomplete or overflowing frames.
module gs_border_history #(
    parameter [11:0] FIRST_TICK = 12'd1200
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
    wire [6:0] phase_sum = {1'b0,phase} + 7'd16;
    wire right = tick < 12'd132;
    wire left_active = tick >= FIRST_TICK;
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
                row<=line; tick<=0; cap_x<=680; phase<=0;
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
                // 16 pixels per nominal 53 logic clocks (one slow cycle).
                // Phase is a calibration parameter, not a measured VGC lock.
                if (tick==FIRST_TICK-1'b1) begin
                    cap_x<=0; phase<=0;
                end else if (right || left_active) begin
                    if (phase_sum>=53) begin
                        phase<=phase_sum-7'd53;
                        if ((right && cap_x<719) || (left_active && cap_x<679))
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
    // R9A5: delay only the visible side colors by one native scanline.
    // Keep event ordering, right-border wrap, foreground and central replay
    // unchanged. The odd HDMI copy writes after its old color is sampled;
    // the even copy only reads. Seed from the last top-border native row.
    wire [9:0] side_x = x + 10'd1;
    wire side_right = side_x >= 680;
    wire side_pixel = side_x < 40 || side_right;
    wire [6:0] side_addr = {side_right,x[5:0]};
    (* syn_ramstyle = "distributed_ram" *) reg [3:0] side_history [0:127];
    always @(posedge pix)
        if (enable_p2 && valid && active && side_pixel &&
            y[0] && y>=39 && y<438)
            side_history[side_addr] <= pixel_state[3:0];
    assign sample = (side_pixel && y>=40 && y<440)
                  ? side_history[side_addr] : pixel_state[3:0];
    // GSplus distinguishes border from legacy display. Until physical
    // mode decoding is calibrated, restrict forced border to the native
    // 192..199 transition area; earlier SHR-off can be legacy graphics.
    assign foreground = enable_p2 && valid && active && y>=424 && y<440 && pixel_state[4];
    wire [9:0] replay_x = x + 10'd1;
    assign replay = enable_p2 && valid && active &&
                    (y<40 || y>=440 || replay_x<40 || replay_x>=680 || foreground);
endmodule
