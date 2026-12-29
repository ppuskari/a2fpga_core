`timescale 1ns/1ps
module renderer_tb;
    reg clk=0,rst=0,hsync=0,vsync=0;
    reg [8:0] line=0;
    reg [7:0] colors=8'hf0;
    reg [7:0] character=8'ha0;
    wire tick,active,rd,we;
    wire [7:0] r,g,b,sr,sg,sb;
    wire [17:0] data;
    reg [15:0] delay_rd=0;
    always #5 clk=~clk;
    always @(posedge clk) delay_rd<={delay_rd[14:0],rd};
    apple_video_gen #(.GS_MOUSETEXT(1),.PIXEL_START_TICK(10),.RASTER_TEXT_COLORS(1)) apple(
        .clk_i(clk),.reset_n_i(rst),.colors(colors),.shr(1'b0),.sw_gs_i(1'b1),
        .scanline(line),.hsync(hsync),.vsync(vsync),.pixel_clk_en(tick),
        .active(active),.r(r),.g(g),.b(b),.video_data_i({4{character}}),
        .video_rd_o(rd),.video_ready_i(delay_rd[15]));
    framebuffer_writer aw(.clk_i(clk),.reset_n_i(rst),.pixel_clk_en(tick),.active(active),
        .r(r),.g(g),.b(b),.scanline_i(line),.hsync_i(hsync),.vsync_i(vsync),
        .apple_r_o(sr),.apple_g_o(sg),.apple_b_o(sb),
        .ssp_active_i(1'b1),.ssp_r_i(sr),.ssp_g_i(sg),.ssp_b_i(sb),
        .fb_we_o(we),.fb_data_o(data));
    integer count=0, t=0;
    reg [17:0] first,last;
    always @(posedge clk) if(hsync) begin count<=0;t<=0;end else begin
        t<=t+1;
        if(we) begin
            if(count==0) begin first<=data; if(t!=62) $fatal(1,"first-pixel phase %d",t); $display("start row %d tick %d color %h",line,t,data);end
            if(count==559) begin last<=data; if(t!=2298) $fatal(1,"last-pixel phase %d",t); $display("end row %d tick %d color %h",line,t,data);end
            count<=count+1;
        end
    end
    task automatic row(input integer n,input [7:0] newcol,input integer h);
       @(negedge clk);line=n;vsync=n==0;hsync=1;
       @(negedge clk);hsync=0;vsync=0;
       repeat(h*53) @(negedge clk);colors=newcol;
       repeat(3440-h*53) @(negedge clk);
       if(count!=560) $fatal(1,"count %d",count);
       case(n)
           0: if(first!==18'h00000 || last!==18'h00000) $fatal(1,"initial palette");
           1: if(first!==18'h00000 || last!==18'h3400c) $fatal(1,"background transition");
           2: if(first!==18'h3400c || last!==18'h00024) $fatal(1,"latest background transition");
           3: if(first!==18'h3cf3c || last!==18'h3400c) $fatal(1,"foreground transition");
           4: if(first!==18'h3400c || last!==18'h00024) $fatal(1,"latest foreground transition");
           5: if(first!==18'h00024 || last!==18'h3cf3c) $fatal(1,"foreground restore");
       endcase
    endtask
    initial begin
        repeat(5) @(negedge clk);rst=1;
        row(0,8'hf0,20);row(1,8'hf1,20);row(2,8'hf2,25);
        character=8'h20; // inverse space
        row(3,8'h10,20);row(4,8'h20,25);row(5,8'hf0,19);
        $display("PASS actual renderer edge palette and timing");$finish;
    end
endmodule
