`timescale 1ns/1ps
module gs_text_history_tb;
    reg clk=0, pix=0, rst_n=0, hsync=0, vsync=0;
    reg shr=1, live_shr=1, legacy=1;
    reg [8:0] line=0;
    reg [3:0] color=0;
    reg [9:0] x=0, y=500;
    wire late_text_o;
    wire replay, foreground;
    wire [3:0] sample;
    reg [3:0] text_fg=15, text_bg=0;
    reg linked_bg=0, linked_fg=0;
    wire track_i = 0, pair_we_i = 0;
    wire [7:0] pair_row_i = 0, pair_data_i = 0;
    wire [17:0] fetched_pair_i = 0;
    gs_border_history dut(.*);
    always #5 clk=~clk;
    always #10 pix=~pix;

    function automatic [3:0] band(input integer n);
        // Distinct top, text/SHR, interior moving stripe and bottom colors.
        if (n>=238) band=2;
        else if (n>=192 && n<238) band=1;
        else if (n>=50 && n<56) band=15;
        else band=0;
    endfunction

    task automatic line_start(input integer n);
        @(negedge clk); line=n; hsync=1; vsync=(n==0);
        @(negedge clk); hsync=0; vsync=0;
    endtask

    task automatic send_line(input integer n);
        line_start(n);
        // Preserve the preceding line's color during the right-border window.
        repeat(200) @(negedge clk);
        color=band(n);
        repeat(2) @(negedge clk);
        if(linked_bg) text_bg=color;
        if(linked_fg) text_fg=color==0 ? 15 : color;
        repeat(3238) @(negedge clk);
    endtask

    task automatic capture_frame(input integer first);
        integer n;
        for(n=first;n<262;n=n+1) send_line(n);
        for(n=0;n<first;n=n+1) send_line(n);
        line_start(first);
        repeat(12) @(negedge pix);
        x=0; y=480;
        repeat(5) @(negedge pix);
    endtask

    task automatic check_viewport(input integer first,input integer top,input integer shift);
        integer i,j,n,r;
        reg [3:0] want;
        for(j=850;j<858;j=j+1) begin
            @(negedge pix); x=j; y=524;
        end
        for(i=0;i<480;i=i+1) begin
            r=i/2-shift;
            n=r<top ? first+r : r-top;
            want=r<0 ? dut.display_first_color : band(n);
            for(j=0;j<858;j=j+1) begin
                @(negedge pix); x=j; y=i; #1;
                if(j==10 || j==710) begin
                    if(!replay || sample!==want)
                        $fatal(1,"mode %d row %d x %d got %d expected %d replay %d",legacy,i,j,sample,want,replay);
                end
                if(j==50 && i==100 && replay!==legacy)
                    $fatal(1,"viewport side boundary");
                if(legacy && foreground)
                    $fatal(1,"unexpected text foreground override");
            end
        end
    endtask

    initial begin
        repeat(4) @(negedge clk); rst_n=1;
        repeat(4) @(negedge clk);
        capture_frame(238); check_viewport(238,24,0);
        @(negedge clk); linked_bg=1; text_bg=color;
        repeat(4) @(negedge clk);
        capture_frame(238); check_viewport(238,24,3);
        @(negedge clk); linked_bg=0; linked_fg=1; text_bg=0;
        repeat(4) @(negedge clk);
        capture_frame(238); check_viewport(238,24,0);
        @(negedge clk); legacy=0; linked_fg=0; linked_bg=1;
        repeat(4) @(negedge clk);
        capture_frame(242); check_viewport(242,20,0);
        $display("PASS: legacy/SHR viewport replay, full top/bottom, both side borders, mode switch");
        $finish;
    end
endmodule
