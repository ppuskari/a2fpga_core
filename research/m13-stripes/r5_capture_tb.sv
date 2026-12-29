// Native capture tests with a shortened blank interval. Pulse hsync for
// every line, only spending the extra capture ticks on the top two rows.
module r5_capture_tb;
    reg clk=0, pix=0, rst_n=0, hsync=0, vsync=0;
    reg shr=1, live_shr=1, legacy=0;
    reg [8:0] line=0;
    reg [3:0] color=0, text_fg=15, text_bg=0;
    reg [9:0] x=0, y=490;
    wire replay, foreground;
    wire [3:0] sample;
    always #5 clk=~clk;
    always #9 pix=~pix;
    gs_border_history #(.GS_VIEW(320)) dut(.fb_complete_i(1'b0), .fb_mixed_i(1'b0), .capture_bank_o(), .display_bank_o(),
        .capture_write_o(), .display_locked_o(), .display_mixed_o(), .*);

    task automatic pulse(input integer n);
        @(negedge clk); line=n; hsync=1;
        @(negedge clk); hsync=0;
    endtask

    task automatic finish_frame(input integer skip);
        integer n;
        for(n=243;n<262;n=n+1) if(n!=skip) pulse(n);
        for(n=0;n<=242;n=n+1) if(n!=skip) pulse(n);
        repeat(6) @(negedge pix);
    endtask

    task automatic start_events;
        while (dut.tick < 1194) @(negedge clk);
        color=1; repeat(4) @(negedge clk);
        color=2; repeat(3) @(negedge clk); // x=1 collapses into slot zero
        color=3; repeat(7) @(negedge clk);
        color=4; repeat(2) @(negedge clk);
    endtask

    integer n;
    initial begin
        repeat(4) @(negedge clk); rst_n=1;
        pulse(242); start_events(); finish_frame(254);
        if(dut.request!==0) $fatal(1,"accepted missing line");
        start_events(); finish_frame(-1);
        // The right border belongs to the previous row. No extra event
        // should be emitted for the held color at the next hsync.
        if(dut.request!==1 || dut.pending_count!==3) $fatal(1,"bad event count %d",dut.pending_count);
        if(dut.events[0]!==23'd2 || dut.events[1]!==23'd35 || dut.events[2]!==23'd68)
            $fatal(1,"incorrect compact coordinates");
        start_events(); finish_frame(-1);
        if(dut.pending!==0 || dut.request!==1) $fatal(1,"overwrote pending bank");
        y=480; repeat(3) @(negedge pix); y=490;
        repeat(5) @(negedge clk);
        if(!dut.valid || dut.display_bank!==0) $fatal(1,"handoff");
        while (dut.tick < 1194) @(negedge clk);
        for(n=0;n<257;n=n+1) begin
            color=n[3:0]; repeat(7) @(negedge clk);
        end
        if(!dut.bad || dut.count!==256) $fatal(1,"overflow");
        finish_frame(-1);
        if(dut.request!==1) $fatal(1,"published overflow");
        start_events(); finish_frame(-1);
        if(dut.request!==0 || dut.pending!==1) $fatal(1,"lost recovery");
        $display("PASS compact capture, skipped line, pending protection, overflow and recovery");
        $finish;
    end
endmodule
