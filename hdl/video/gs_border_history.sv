// R9 experimental event-driven perimeter. Capture in HDMI raster order,
// starting at native line 242; right border belongs to preceding native line.
// Three banks, each 256 entries. Reject incomplete or overflowing frames.
module gs_border_history #(
    parameter [11:0] FIRST_TICK = 12'd1194,
    parameter integer GS_VIEW = 0,
    parameter bit LEFT_DELAY = 0,
    parameter [7:0] BG_DELAY = 8'd3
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
    input wire track_i, pair_we_i,
    input wire [7:0] pair_row_i, pair_data_i,
    input wire [17:0] fetched_pair_i,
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
    reg [3:0] prev_border;
    reg clean_pair, awaiting_pair, pending_pair, display_pair;
    reg [1:0] pairs;
    wire border_change = color != prev_border;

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
    // Collapse duplicate 320-mode dots at capture. Same-coordinate
    // writes retain the last state, leaving at most one event per pixel.
    wire [9:0] event_x = (GS_VIEW == 320 && !legacy) ? {1'b0, cap_x[9:1]} : cap_x;
    wire [17:0] pos = {event_row,event_x};
    wire [4:0] state_now = {!live_shr,color};
    wire capture = shr && started && !bad && !hsync && (capture_legacy == legacy) &&
                   ((right && visible_right) || (left_active && visible_row));
    wire changed = count == 0 || state_now != last_state;
    wire replace_last = count != 0 && pos == last_pos;
    wire write_event = capture && changed && (replace_last || count < 256);
    wire [7:0] write_index = replace_last ? count[7:0]-8'd1 : count[7:0];
    // Use bank 3 only. One dual-clock memory, with ordinary event
    // traffic always taking precedence. Qualified transitions all end
    // before the final packed word. Unqualified frames use normal replay.
    wire store_pair = track_i && pair_we_i && !write_event;
    always @(posedge clk)
        if (rst_n && (write_event || store_pair))
            events[store_pair ? {2'b11,pair_row_i} : {wr,write_index}] <=
                store_pair ? {15'd0,pair_data_i} : {pos,state_now};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr<=0; pending<=2; count<=0; pending_count<=0;
            request<=0; ack1<=0; ack2<=0;
            started<=0; bad<=0; expected<=242; row<=0;
            capture_legacy<=0; pending_legacy<=0;
            prev_bg<=0; prev_fg<=15;
            prev_border<=0; clean_pair<=0; awaiting_pair<=0; pairs<=0; pending_pair<=0;
            bg_state<=0; bg_wait<=0;
            pending_bg_shift<=0; first_color<=0; pending_first_color<=0;
            tick<=0; cap_x<=680; phase<=0; last_state<=0; last_pos<=0;
        end else begin
            ack1<=ack; ack2<=ack1;
            prev_bg<=text_bg; prev_fg<=text_fg; prev_border<=color;
            if (started && legacy) begin
                if (live_shr || (hsync && awaiting_pair)) clean_pair<=0;
                if (border_change) begin
                    if (hsync || right || left_active || awaiting_pair) clean_pair<=0;
                    awaiting_pair<=1;
                end
                if (bg_transition || fg_transition) begin
                    if (awaiting_pair && !border_change && tick>=192 && tick<=2100 &&
                        ((bg_transition && !fg_transition && text_bg==color) ||
                         (fg_transition && !bg_transition && (text_fg==color || (color==0 && text_fg==15))))) begin
                        awaiting_pair<=0;
                        if (pairs<2) pairs<=pairs+1'b1;
                    end else clean_pair<=0;
                end
            end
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
                clean_pair<=0; awaiting_pair<=0; pairs<=0;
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
                        pending_pair<=capture_legacy && clean_pair && pairs==2 && !awaiting_pair && !live_shr && !border_change && !bg_transition && !fg_transition;
                        wr<=wr==2 ? 0 : wr+1'b1;
                    end
                    started<=1; bad<=0; count<=0; expected<=first_row+1'b1;
                    first_color<=color;
                    clean_pair<=legacy && !live_shr && !border_change && !bg_transition && !fg_transition;
                    awaiting_pair<=0; pairs<=0;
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
    // each native line. Look ahead on consumption to handle adjacent events without a gap.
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
    wire native_view = GS_VIEW != 0 && !legacy_p2;
    wire narrow = GS_VIEW == 320 && !legacy_p2;
    wire preline = x>=850 && (native_view ? (next_y>=120 && next_y<360) : next_y<480);
    wire [9:0] raster_y = preline ? next_y : y;
    wire active = (native_view ? (y>=120 && y<360) : y<480) &&
                  (narrow ? (x>=179 && x<539) : x<720);
    wire [7:0] raw_target_row = native_view ? raster_y[7:0]-8'd120 : raster_y[8:1];
    // Only completed, background-linked text frames use the calibrated
    // offset. Hold the initial color instead of wrapping at the top.
    wire shift_bg = display_legacy && display_bg_shift && legacy_p2;
    wire prefix = shift_bg && raw_target_row < BG_DELAY;
    wire [7:0] target_row = raw_target_row - (shift_bg ? BG_DELAY : 8'd0);
    wire [9:0] target_x = preline ? 10'd0 : narrow ? x-10'd179 :
                          (x<718 ? x+10'd1 : 10'd719);
    wire [17:0] target = {target_row,target_x};
    wire due = enable_p2 && valid && ready && cursor<display_count &&
               !prefix && (active || preline) && event_q[22:5]<=target;
    wire [7:0] read_index = due ? cursor[7:0] + 8'd1 : cursor[7:0];
    // Y=36 fetches row zero. Y=48,50,...,428 fetch rows 1..191.
    // Borrow one idle read at x=800 of the preceding blank. The normal
    // cursor is back in event_q well before preline at x=850.
    wire probe = x==800 && (y==35 || (y[0] && y>=47 && y<=427));
    wire [7:0] probe_y = y==35 ? 8'd0 : y[8:1]-8'd22;
    always @(posedge pix)
        if (enable_p2)
            event_q <= events[probe ? {2'b11,probe_y} : {display_bank,read_index}];

    reg [7:0] snapshot, sides;
    reg [3:0] side_color;
    reg [4:0] prev_left_rail, prev_right_rail;
    reg seen_text_rail;
    reg use_sides;
    (* ASYNC_REG="TRUE" *) reg [17:0] fetched_p1, fetched_p2;
    (* ASYNC_REG="TRUE" *) reg track_p1, track_p2;
    // The bundle changes only at final burst issue and is stable through
    // both synchronizers before the blanking latch on a timely fetch.
    // A stale row tag falls back to ordinary replay.
    always @(posedge pix) begin
        track_p1 <= track_i;
        track_p2 <= track_p1;
        fetched_p1 <= fetched_pair_i;
        fetched_p2 <= fetched_p1;
        if (x==801 && (y==35 || (y[0] && y>=47 && y<=427)))
            snapshot <= event_q[7:0];
        if (!rst_n || !enable_p2 || !track_p2)
            use_sides <= 0;
        else if (x==784 && y[0]) begin
            use_sides <= display_pair && display_legacy && valid &&
                y>=47 && y<=429 && fetched_p2[17:10] == y[8:1]-8'd23;
            sides <= {fetched_p2[9] ? fetched_p2[8:5] : snapshot[7:4],
                      fetched_p2[4] ? fetched_p2[3:0] : snapshot[3:0]};
        end
        // Preselect the mixed-SHR palette in the existing side register.
        // Legacy generation tracking always retains priority.
        if (x==848) side_color <= use_sides ? sides[7:4] : prev_left_rail[3:0];
        if (x==600) side_color <= use_sides ? sides[3:0] : prev_right_rail[3:0];
    end

    always @(posedge pix or negedge rst_n) begin
        if (!rst_n) begin
            req1<=0; req2<=0; ack<=0; valid<=0; display_bank<=2;
            display_count<=0; cursor<=0; saved_cursor<=0; display_legacy<=0;
            display_pair<=0;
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
                    display_pair<=pending_pair;
                    display_bg_shift<=pending_bg_shift; display_first_color<=pending_first_color;
                end
                cursor<=0; saved_cursor<=0; state<=0; saved_state<=0; ready<=0;
            end else if (x==720 && y<480 && !native_view) begin
                if (!y[0]) begin
                    cursor<=saved_cursor; state<=saved_state; ready<=0;
                end else begin
                    saved_cursor<=cursor; saved_state<=state;
                end
            end else if (due) begin
                state<=event_q[4:0]; cursor<=cursor+1'b1;
            end
        end
    end
    wire [4:0] pixel_state = due ? event_q[4:0] : state;
    wire [3:0] current_color = prefix ? display_first_color : pixel_state[3:0];
    // The last eight SHR lines may be intentionally blanked by NEWVIDEO.
    wire aligned = enable_p2 && valid && display_legacy == legacy_p2;
    wire shr_window = raw_target_row >= 20 && raw_target_row < 220;
    wire shr_left = target_x < (narrow ? 20 : 40);
    // Reuse the SHR-disabled bit for the legacy margins. It changes
    // between the previous right border and this line's left edge.
    wire text_margin = target_x<80 || target_x>=640;
    assign foreground = aligned && active && pixel_state[4] &&
                        (display_legacy ? text_margin : (raw_target_row>=212 && raw_target_row<220));
    // The first displayed pixel is supplied during the final blanking
    // clock. Bypassing replay there left a one-dot live-color seam.
    wire first_pixel = !narrow && preline && x==857;
    assign replay = aligned && (active || first_pixel) &&
                    (legacy_p2 ? (y<48 || y>=432 || target_x<80 || target_x>=640) :
                     (!shr_window || shr_left || target_x>=(narrow ? 340 : 680) || foreground));

    // R68: R66 was early and R67's full native-row delay was late.
    // Retain the R66 event coordinates and mode mask. For a flat inserted
    // SHR rail, use the preceding row's palette only on the first HDMI
    // copy; the second copy replays the current palette unchanged.
    // Sample the final dot of each rail on the second copy. The preline
    // first pixel uses raster_y (the next line), not the physical y.
    always @(posedge pix or negedge rst_n) begin
        if (!rst_n) begin
            prev_left_rail<=5'h10; prev_right_rail<=5'h10; seen_text_rail<=0;
        end else if (!aligned || !display_legacy || (x==0 && y==480)) begin
            prev_left_rail<=5'h10; prev_right_rail<=5'h10; seen_text_rail<=0;
        end else if (y<480 && y[0]) begin
            if (x==38) begin
                prev_left_rail<=pixel_state;
                if (pixel_state[4]) seen_text_rail<=1;
            end
            if (x==719) prev_right_rail<=pixel_state;
        end
    end
    wire prior_rail_text = shr_left ? prev_left_rail[4] : prev_right_rail[4];
    wire half_line_rail = aligned && display_legacy && seen_text_rail &&
                         !display_bg_shift && !raster_y[0] &&
                         raw_target_row>=24 && raw_target_row<216 &&
                         !pixel_state[4] && !prior_rail_text &&
                         (shr_left || target_x>=680);
    wire [3:0] perimeter = ((use_sides && text_margin) || half_line_rail) ? side_color : current_color;

    // Optional LowerPlanes comparison. Store an entire edge, including
    // intra-line changes. Read old data before writing the final copy.
    // Preline x=857 supplies dot zero to the HDMI input pipeline.
    generate if (LEFT_DELAY) begin : delay_left
        reg [3:0] prior [0:63];
        wire edge_tick = narrow ? active : ((preline && x==857) || (active && x<39));
        wire eligible = aligned && !display_legacy && shr_left && edge_tick;
        always @(posedge pix)
            if (eligible && (native_view || raster_y[0]))
                prior[target_x[5:0]] <= current_color;
        assign sample = eligible && shr_window ? prior[target_x[5:0]] : perimeter;
    end else begin : no_delay
        assign sample = perimeter;
    end endgenerate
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
