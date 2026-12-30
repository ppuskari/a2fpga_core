`timescale 1ns/1ps
module native_tb;
    reg clk=0,rst=0,launch=0,vsync=0;
    always #5 clk=~clk;
    reg [8:0] line=0;
    reg [7:0] colors=8'hf0,character=8'ha0;
    wire tick,active,video_rd,we,frame_start;
    wire [7:0] r,g,b,sr,sg,sb;
    wire [17:0] data;
    reg [15:0] video_delay=0;
    always @(posedge clk) video_delay<={video_delay[14:0],video_rd};
    apple_video_gen #(.GS_MOUSETEXT(1),.VRAM_READ_LATENCY(16),.PIXEL_START_TICK(10),.RASTER_TEXT_COLORS(1)) apple(
        .clk_i(clk),.reset_n_i(rst),.colors(colors),.shr(1'b0),.sw_gs_i(1'b1),
        .scanline(line),.hsync(launch),.vsync(vsync),.pixel_clk_en(tick),.active(active),.r(r),.g(g),.b(b),
        .video_data_i({4{character}}),.video_rd_o(video_rd),.video_ready_i(video_delay[15]));
    framebuffer_writer aw(.clk_i(clk),.reset_n_i(rst),.pixel_clk_en(tick),.active(active),
        .r(r),.g(g),.b(b),.scanline_i(line),.hsync_i(launch),.vsync_i(vsync),
        .apple_r_o(sr),.apple_g_o(sg),.apple_b_o(sb),.fb_vsync_o(frame_start),
        .ssp_active_i(1'b1),.ssp_r_i(sr),.ssp_g_i(sg),.ssp_b_i(sb),.fb_we_o(we),.fb_data_o(data));
    integer t,delay,h,up,px=0,step_x=-1, first_t,last_t;
    reg [17:0] first,last;
    always @(posedge clk) if(rst && we) begin
        if(px==0) begin first=data; last=data; first_t=t; end
        if(px>0 && data!==last) begin if(step_x<0) step_x=px; last=data; end
        if(px==559) last_t=t;
        px=px+1;
    end
    initial begin
        if(!$value$plusargs("delay=%d",delay) || !$value$plusargs("h=%d",h) || !$value$plusargs("up=%d",up)) $fatal(1,"args");
        character=up ? 8'h20 : 8'ha0;
        repeat(4) @(negedge clk);rst=1; vsync=1;
        @(negedge clk);vsync=0;
        line=75;
        for(t=0;t<4000;t=t+1) begin
            launch=t==delay;
            if(t==(h+1)*53) colors=up ? 8'h10 : 8'hf1;
            @(negedge clk);
        end
        $display("delay=%0d C022_H=%0d direction=%0d pixels=%0d first=%h last=%h first_t=%0d last_t=%0d seam_x=%0d HDMI_x=%0d",delay,h,up,px,first,last,first_t,last_t,step_x,step_x+80);
        if(px!=560 || (delay==0 ? step_x<0 : step_x>=0)) $fatal(1,"unexpected source row");
        $finish;
    end
endmodule
