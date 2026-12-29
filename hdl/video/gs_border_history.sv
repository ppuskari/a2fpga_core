// R9 experimental event-driven perimeter. Capture in HDMI raster order,
// starting at native line 242; right border belongs to preceding native line.
// Three banks, each 256 entries. Reject incomplete or overflowing frames.
module gs_border_history #(
    parameter [11:0] FIRST_TICK = 12'd1194,
    parameter integer GS_VIEW = 0,
    parameter bit LEFT_DELAY = 0,
    parameter [7:0] BG_DELAY = 8'd3,
    parameter bit LOCK_LEGACY_FB = 0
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
    output wire [3:0] sample,
    // R64: legacy SDRAM and perimeter use the same bank lease.
    input wire fb_complete_i, fb_mixed_i,
    output wire [1:0] capture_bank_o, display_bank_o,
    output wire capture_write_o, display_locked_o, display_mixed_o
);
    // {native viewport row, HDMI x, SHR-disabled, color}
    reg [22:0] events [0:1023];
    reg [1:0] wr, pending, display_bank;
    reg [8:0] count, pending_count, display_count;
    reg request, ack, valid;
    (* ASYNC_REG="TRUE" *) reg ack1, ack2, req1, req2;
    reg started, bad;
    reg capture_legacy, pending_legacy, display_legacy;
    reg pending_mixed, display_mixed;
    reg mixed_clean, pending_mixed_clean, display_mixed_clean;
    // Capture begins during the preceding vertical blank. The writer
    // takes this lease at native vsync, and may publish only after the
    // complete 192-row image (including all FIFO writes) is available.
    assign capture_bank_o = wr;
    assign capture_write_o = LOCK_LEGACY_FB && shr && started && capture_legacy && legacy;
    assign display_bank_o = display_bank;
    assign display_locked_o = LOCK_LEGACY_FB && aligned && display_legacy;
    assign display_mixed_o = display_mixed;
    // R2: classify background-linked raster frames from actual palette
    // transitions, not demo identity, speed or fixed colors. Require two
    // matching changes; reject any independent background or foreground write.
    reg [3:0] prev_bg, prev_fg;
    reg [1:0] bg_state; // 0/1/2 matched transitions, 3 rejected
    reg pending_bg_shift, display_bg_shift;
    // R63: qualify blanking-only paired border/text palette changes in a
    // pure legacy frame. C034 precedes C022 in both Stripes directions.
    // Reject mixed SHR, independent writes and visible mid-line transitions.
    reg [3:0] prev_border;
    reg right_clean, right_pending;
    reg [1:0] right_pairs;
    reg pending_right_advance, display_right_advance;
    wire border_transition = color != prev_border;

    reg [3:0] first_color, pending_first_color, display_first_color;
    wire bg_transition = text_bg != prev_bg;
    wire fg_transition = text_fg != prev_fg;
    wire paired_text = (bg_transition && !fg_transition && text_bg == color) ||
                       (fg_transition && !bg_transition &&
                        (text_fg == color || (color == 0 && text_fg == 15)));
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
    always @(posedge clk)
        if (rst_n && write_event)
            events[{wr,write_index}] <= {pos,state_now};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wr<=0; pending<=2; count<=0; pending_count<=0;
            request<=0; ack1<=0; ack2<=0;
            started<=0; bad<=0; expected<=242; row<=0;
            capture_legacy<=0; pending_legacy<=0; pending_mixed<=0;
            mixed_clean<=0; pending_mixed_clean<=0;
            prev_bg<=0; prev_fg<=15;
            bg_state<=0; bg_wait<=0;
            pending_bg_shift<=0; first_color<=0; pending_first_color<=0;
            prev_border<=0; right_clean<=0; right_pending<=0;
            right_pairs<=0; pending_right_advance<=0;
            tick<=0; cap_x<=680; phase<=0; last_state<=0; last_pos<=0;
        end else begin
            ack1<=ack; ack2<=ack1;
            prev_bg<=text_bg; prev_fg<=text_fg; prev_border<=color;
            // Classify from the same capture bank as the perimeter. The
            // hidden interval between right and left is the only safe
            // place to advance a whole right edge (not an intra-edge dot).
            if (started && legacy) begin
                if (live_shr && border_transition && (hsync || right || left_active))
                    mixed_clean<=0;
                if (live_shr || (hsync && right_pending)) right_clean<=0;
                if (border_transition) begin
                    if (hsync || right || left_active || right_pending)
                        right_clean<=0;
                    right_pending<=1;
                end
                if (fg_transition || bg_transition) begin
                    if (right_pending && paired_text && !border_transition &&
                        (!LOCK_LEGACY_FB || (tick>=192 && tick<=2100))) begin
                        right_pending<=0;
                        if (right_pairs < 2) right_pairs<=right_pairs+1'b1;
                    end else right_clean<=0;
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
                capture_legacy<=legacy;
                started<=0; bad<=0; count<=0; expected<=first_row;
                bg_state<=0; bg_wait<=0;
                right_clean<=0; right_pending<=0; right_pairs<=0; mixed_clean<=0;
                tick<=0; cap_x<=680; phase<=0;
            end else if (hsync) begin
                row<=line; tick<=0; cap_x<=680; phase<=0;
                if (line==first_row) begin
                    if (started && !bad && expected==first_row && count!=0 &&
                        shr && ack2==request &&
                        (!LOCK_LEGACY_FB || !capture_legacy || fb_complete_i)) begin
                        pending<=wr; pending_count<=count; pending_legacy<=capture_legacy; request<=~request;
                        pending_bg_shift<=capture_legacy && bg_state==2 && bg_wait==0 && !fg_transition && !bg_transition;
                        pending_first_color<=first_color;
                        pending_mixed<=LOCK_LEGACY_FB && capture_legacy && fb_mixed_i;
                        pending_mixed_clean<=mixed_clean;
                        pending_right_advance<=capture_legacy && right_clean &&
                            right_pairs==2 && !right_pending && !live_shr &&
                            (!LOCK_LEGACY_FB || !fb_mixed_i) &&
                            !border_transition && !fg_transition && !bg_transition;
                        wr<=wr==2 ? 0 : wr+1'b1;
                    end
                    started<=1; bad<=0; count<=0; expected<=first_row+1'b1;
                    first_color<=color;
                    mixed_clean<=1;
                    right_clean<=legacy && !live_shr && !border_transition &&
                                 !fg_transition && !bg_transition;
                    right_pending<=0; right_pairs<=0;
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
    // With matching framebuffer generations the historical 3-row BG
    // shift and 1-row right advance no longer model this paired effect.
    // GS2+renderer trace: first text pixel at tick 62, final at 2298;
    // C022 commits at H19..25 (~1007..1325). Thus left sees PREVIOUS
    // palette on the transition row and right sees CURRENT palette.
    wire paired_lock = display_locked_o && display_right_advance && !display_mixed;
    wire shift_bg = display_legacy && display_bg_shift && legacy_p2 && !paired_lock;
    wire prefix = shift_bg && raw_target_row < BG_DELAY;
    wire [7:0] target_row = raw_target_row - (shift_bg ? BG_DELAY : 8'd0);
    wire [9:0] target_x = preline ? 10'd0 : narrow ? x-10'd179 :
                          (x<718 ? x+10'd1 : 10'd719);
    wire [17:0] target = {target_row,target_x};
    wire due = enable_p2 && valid && ready && cursor<display_count &&
               !prefix && (active || preline) && event_q[22:5]<=target;
    wire [7:0] read_index = due ? cursor[7:0] + 8'd1 : cursor[7:0];
    always @(posedge pix)
        if (enable_p2) event_q<=events[{display_bank,read_index}];

    always @(posedge pix or negedge rst_n) begin
        if (!rst_n) begin
            req1<=0; req2<=0; ack<=0; valid<=0; display_bank<=2;
            display_mixed<=0; display_mixed_clean<=0; display_count<=0; cursor<=0; saved_cursor<=0; display_legacy<=0;
            display_bg_shift<=0; display_first_color<=0; display_right_advance<=0;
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
                    display_mixed<=pending_mixed; display_mixed_clean<=pending_mixed_clean;
                    display_bg_shift<=pending_bg_shift; display_first_color<=pending_first_color;
                    display_right_advance<=pending_right_advance;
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
    wire aligned = enable_p2 && valid && display_legacy == legacy_p2;
    // Only advance a transition at x=0 of the following native row.
    // Peek at the existing read-ahead; do not advance the cursor or change
    // saved_state. Both HDMI copies therefore use exactly the same edge.
    // Keep the upper/lower borders, left side and all SHR/mixed paths intact.
    wire right_advance = !LOCK_LEGACY_FB && aligned && display_legacy && display_right_advance &&
                         active && !prefix && !due && ready && cursor<display_count &&
                         raw_target_row>=24 && raw_target_row<216 && target_x>=640 &&
                         target_row<239 && event_q[22:15]==target_row+8'd1 &&
                         event_q[14:5]==0;
    wire [3:0] replay_color = prefix ? display_first_color :
                               right_advance ? event_q[3:0] : pixel_state[3:0];
    // The last eight SHR lines may be intentionally blanked by NEWVIDEO.
    // R64: LowerPlanes blue rails are one native row early on hardware.
    // Delay ONLY interior mixed SHR rails. Capture after both copies of
    // the preceding native row, leave entry/exit masks and all text alone.
    // No shift of the SHR pixels, full SHR, Cyclo or the PLL displacement.
    reg [4:0] previous_native_state;
    reg previous_native_valid;
    always @(posedge pix or negedge rst_n) begin
        if (!rst_n) begin
            previous_native_state<=0; previous_native_valid<=0;
        end else if (!aligned || (x==0 && y==480)) begin
            previous_native_valid<=0;
        end else if (display_locked_o && x==720 && y<480 && y[0]) begin
            previous_native_state<=state; previous_native_valid<=1;
        end
    end
    // Include the preline dot zero on both duplicates; otherwise a
    // one-dot seam would show the uncorrected border at x=0.
    wire edge_dot = active || (!narrow && preline && x==857);
    wire active_text_row = raw_target_row>=24 && raw_target_row<216;
    wire previous_row = edge_dot && active_text_row && previous_native_valid;
    wire paired_left = paired_lock && previous_row && target_x<80;
    wire mixed_rail = display_locked_o && display_mixed && display_mixed_clean &&
                      previous_row && !pixel_state[4] && !previous_native_state[4] &&
                      (target_x<40 || target_x>=680);
    wire [3:0] current_color = (mixed_rail || paired_left) ? previous_native_state[3:0] : replay_color;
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
        assign sample = eligible && shr_window ? prior[target_x[5:0]] : current_color;
    end else begin : no_delay
        assign sample = current_color;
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

