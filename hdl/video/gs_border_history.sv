// R9 experimental event-driven perimeter. Capture in HDMI raster order,
// starting at native line 242; right border belongs to preceding native line.
// Three banks, each 256 entries. Reject incomplete or overflowing frames.
module gs_border_history #(
    parameter [11:0] FIRST_TICK = 12'd1194
)(
    input wire clk, pix, rst_n,
    input wire hsync, vsync,
    input wire [8:0] line,
    input wire [3:0] color,
    input wire shr, live_shr,
    input wire legacy, // 560x192 text viewport; shr is capture enable
    input wire [3:0] text_fg, text_bg,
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
    reg capture_legacy, pending_legacy, display_legacy;
    // R2: classify background-linked raster frames from actual palette
    // transitions, not demo identity, speed or fixed colors. Require two
    // matching changes; reject any independent background or foreground write.
    reg [3:0] prev_bg, prev_fg;
    reg [1:0] bg_state; // 0/1/2 matched transitions, 3 rejected
    reg pending_bg_shift, display_bg_shift;
    reg [3:0] first_color, pending_first_color, display_first_color;
    wire bg_transition = text_bg != prev_bg;
    wire fg_transition = text_fg != prev_fg;
    wire bg_linked = bg_transition && color == text_bg;
    // R4B: C022 and C034 are separate bus writes. Allow a bounded
    // interval for the border to catch up to a new background.
    reg [8:0] bg_wait;
    wire bg_reject = fg_transition ||
                     (bg_transition && bg_wait != 0) ||
                     (bg_wait == 1 && color != text_bg);
    wire bg_match = bg_linked || (bg_wait != 0 && color == text_bg);
    reg [8:0] expected, row;
    reg [11:0] tick;
    reg [9:0] cap_x;
    reg [5:0] phase;
    reg [4:0] last_state;
    reg [17:0] last_pos;
    wire [6:0] phase_sum = {1'b0,phase} + 7'd16;
    wire right = tick < 12'd132;
    wire left_active = tick >= FIRST_TICK;
    // Both viewports have 240 native rows. Legacy text is centered on
    // 192 active rows (24 each side); SHR has 200 (20 each side).
    wire [8:0] first_row = legacy ? 9'd238 : 9'd242;
    wire [8:0] end_row = legacy ? 9'd216 : 9'd220;
    wire [7:0] top_rows = legacy ? 8'd24 : 8'd20;
    wire visible_row = row >= first_row || row < end_row;
    wire visible_right = row != first_row && (row > first_row || row <= end_row);
    wire [7:0] viewport_row = row >= first_row ? row[7:0]-first_row[7:0] : row[7:0]+top_rows;
    wire [7:0] event_row = right ? viewport_row-8'd1 : viewport_row;
    wire [17:0] pos = {event_row,cap_x};
    wire [4:0] state_now = {!legacy && !live_shr,color};
    wire capture = shr && started && !bad && !hsync && (capture_legacy == legacy) &&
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
            capture_legacy<=0; pending_legacy<=0;
            prev_bg<=0; prev_fg<=15;
            bg_state<=0; bg_wait<=0;
            pending_bg_shift<=0; first_color<=0; pending_first_color<=0;
            tick<=0; cap_x<=680; phase<=0; last_state<=0; last_pos<=0;
        end else begin
            ack1<=ack; ack2<=ack1;
            prev_bg<=text_bg; prev_fg<=text_fg;
            // One common saturating classifier; frame-start/reset below
            // overrides this update. No duplicate hsync/non-hsync logic.
            if (started && legacy) begin
                if (bg_reject) begin bg_state<=2'd3; bg_wait<=0; end
                else if (bg_match) begin
                    bg_wait<=0;
                    if (bg_state<2) bg_state<=bg_state+1'b1;
                end else if (bg_transition) bg_wait<=9'd511;
                else if (bg_wait!=0) bg_wait<=bg_wait-1'b1;
            end
            if (!shr || capture_legacy != legacy) begin
                capture_legacy<=legacy;
                started<=0; bad<=0; count<=0; expected<=first_row;
                bg_state<=0; bg_wait<=0;
                tick<=0; cap_x<=680; phase<=0;
            end else if (hsync) begin
                row<=line; tick<=0; cap_x<=680; phase<=0;
                if (line==first_row) begin
                    if (started && !bad && expected==first_row && count!=0 &&
                        shr && ack2==request) begin
                        pending<=wr; pending_count<=count; pending_legacy<=capture_legacy; request<=~request;
                        pending_bg_shift<=capture_legacy && bg_state==2 && bg_wait==0 && !fg_transition && !bg_transition;
                        pending_first_color<=first_color;
                        wr<=wr==2 ? 0 : wr+1'b1;
                    end
                    started<=1; bad<=0; count<=0; expected<=first_row+1'b1;
                    first_color<=color;
                    bg_state<=legacy ? (fg_transition ? 2'd3 : {1'b0,bg_linked}) : 2'd0;
                    bg_wait<=legacy && !fg_transition && bg_transition && !bg_linked ? 9'd511 : 9'd0;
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
    (* ASYNC_REG="TRUE" *) reg enable_p1, enable_p2, legacy_p1, legacy_p2;
    always @(posedge pix or negedge rst_n) begin
        if (!rst_n) begin enable_p1<=0; enable_p2<=0; legacy_p1<=0; legacy_p2<=0; end
        else begin enable_p1<=shr; enable_p2<=enable_p1; legacy_p1<=legacy; legacy_p2<=legacy_p1; end
    end
    wire [9:0] next_y = y==524 ? 10'd0 : y+1'b1;
    wire preline = x>=850 && next_y<480;
    wire active = y<480 && x<720;
    wire [7:0] raw_target_row = preline ? next_y[8:1] : y[8:1];
    // Empirical R2 alignment: Stripes advances two raw VGC counts per
    // color band, i.e. four native rows / eight HDMI rows. Delay only
    // coherent background-linked text frames. Keep capture coordinates,
    // viewport shape, SHR and foreground-only replay identical to R1.
    wire shift_bg = display_legacy && display_bg_shift && legacy_p2;
    // R4A trial: downward background-linked borders are one native row late.
    // Reduce the R2 delay from four to three native rows only.
    wire prefix = shift_bg && raw_target_row < 8'd3;
    wire [7:0] target_row = raw_target_row - {6'd0,shift_bg,shift_bg}; // prefix disables wrap
    wire [9:0] target_x = preline ? 10'd0 : (x<718 ? x+10'd1 : 10'd719);
    wire [17:0] target = {target_row,target_x};
    wire due = enable_p2 && valid && ready && cursor<display_count &&
               !prefix && (active || preline) && event_q[22:5]<=target;
    always @(posedge pix)
        if (enable_p2) event_q<=events[{display_bank,cursor[7:0]}];

    always @(posedge pix or negedge rst_n) begin
        if (!rst_n) begin
            req1<=0; req2<=0; ack<=0; valid<=0; display_bank<=2;
            display_count<=0; cursor<=0; saved_cursor<=0; display_legacy<=0;
            display_bg_shift<=0; display_first_color<=0;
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
                    ack<=req2; valid<=1; display_legacy<=pending_legacy;
                    display_bg_shift<=pending_bg_shift; display_first_color<=pending_first_color;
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
    assign sample = prefix ? display_first_color : pixel_state[3:0];
    // GSplus distinguishes border from legacy display. Until physical
    // mode decoding is calibrated, restrict forced border to the native
    // 192..199 transition area; earlier SHR-off can be legacy graphics.
    assign foreground = enable_p2 && valid && !legacy_p2 && !display_legacy && active && y>=424 && y<440 && pixel_state[4];
    wire [9:0] replay_x = x + 10'd1;
    assign replay = enable_p2 && valid && active && (display_legacy==legacy_p2) &&
                    (legacy_p2 ? (y<48 || y>=432 || replay_x<80 || replay_x>=640) :
                     (y<40 || y>=440 || replay_x<40 || replay_x>=680 || foreground));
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
