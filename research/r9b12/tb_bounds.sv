`timescale 1ns/1ps
module tb_bounds;
    bit clk=0, px=0, rst_n=0, we=0, vs=0;
    integer width=640, height=200, words=0;
    mem_port_if #(21,32,4,32) wr(), rd();
    always #10 clk = ~clk;
    always #20 px = ~px;
    assign wr.available = 1;
    assign wr.ready = 0;
    assign wr.q = 0;
    assign rd.available = 1;
    assign rd.ready = 0;
    assign rd.q = 0;
    sdram_framebuffer #(.RASTER_FOREGROUND(1),.CYCLO_SIDES(1)) dut(
        .clk, .clk_pixel(px), .rst_n, .fb_we(we), .fb_vsync(vs),
        .fb_data(18'h3ffff), .fb_width(width[10:0]), .fb_height(height[9:0]),
        .fb_write_port(wr), .fb_read_port(rd), .hdmi_cx(11'd0), .hdmi_cy(10'd0),
        .border_color('0), .raster_foreground(0), .cyclo_i(0), .cyclo_live_i(0),
        .scanline_en(0), .sleep_i(0));
    always @(posedge clk) if (rst_n && wr.wr) begin
        if (wr.addr !== words || wr.addr >= 131072 || wr.data !== 32'hffffffff)
            $fatal(1,"bad word %d addr %h data %h",words,wr.addr,wr.data);
        words=words+1;
    end
    task automatic send_words(input integer n);
        repeat (2*n) begin
            @(negedge clk); we=1;
            @(negedge clk); we=0;
            repeat(2) @(negedge clk);
        end
        repeat(16) @(negedge clk);
    endtask
    initial begin
        void'($value$plusargs("width=%d",width));
        void'($value$plusargs("height=%d",height));
        repeat(4) @(negedge clk);
        rst_n=1; vs=1;
        @(negedge clk); vs=0;
        send_words(width*height/2);
        if(words!=width*height/2) $fatal(1,"normal frame count %d",words);
        // Omit VSYNC well past both the framebuffer and DOC wrap points.
        send_words(340000);
        if(words!=131072) $fatal(1,"limit count %d",words);
        vs=1; words=0;
        @(negedge clk); vs=0;
        send_words(640);
        if(words!=640) $fatal(1,"recovery count %d",words);
        $display("PASS geometry %dx%d, bounded writes, VSYNC recovery",width,height);
        $finish;
    end
endmodule
