`timescale 1ns/1ps
// Simulate the actual reader and both line banks against a controllable
// burst responder. LATENCY counts client clocks to the first returned word.
module r5_fb_tb #(parameter VIEW=0, LATENCY=7);
    localparam WIDTH = VIEW==320 ? 320 : 640;
    localparam LEFT = (720-WIDTH)/2;
    localparam TOP = VIEW ? 140 : 40;
    localparam SCALE = VIEW ? 1 : 2;
    reg clk=0, pix=0, rst_n=0;
    reg [10:0] x=0;
    reg [9:0] y=0;
    wire [7:0] r,g,b,miss;
    wire rd, burst;
    wire [20:0] addr;
    integer pending=0, word_addr=0, requests=0;
    reg tail=0;
    wire ready = pending==2 || tail;
    wire [31:0] data = ((word_addr/(WIDTH/2)) % 2) ? 32'h001ff800 : 32'hf800001f;
    always #5 clk=~clk;
    always #10 pix=~pix;
    always @(posedge clk) begin
        tail <= pending==2;
        if (rd) begin
            if (!burst || (pending!=0 && pending!=2) || addr!==requests*2)
                $fatal(1,"bad burst addr=%0d expected=%0d",addr,requests*2);
            pending <= LATENCY+1;
            // At early issue, keep the current tail on the bus for one cycle.
            word_addr <= ready ? word_addr+1 : addr;
            requests <= requests+1;
        end else if (pending>0) begin
            pending <= pending-1;
            if (ready) word_addr <= word_addr+1;
        end
    end
    sdram_framebuffer #(.GS_VIEW(VIEW)) dut (
        .clk(clk), .clk_pixel(pix), .rst_n(rst_n), .fb_vsync(1'b0), .fb_we(1'b0),
        .fb_data(18'd0), .fb_width(11'(WIDTH)), .fb_height(10'd200),
        .fb_read_port_rd(rd), .fb_read_port_addr(addr), .fb_read_port_burst(burst),
        .fb_read_port_ready(ready), .fb_read_port_q(data), .fb_read_port_available(1'b1),
        .fb_write_port_available(1'b1), .fb_write_port_ready(1'b0), .fb_write_port_q(32'd0),
        .hdmi_cx(x), .hdmi_cy(y), .r_o(r), .g_o(g), .b_o(b),
        .border_color(18'h3ffff), .raster_foreground(1'b0), .cyclo_i(1'b0),
        .cyclo_live_i(1'b0), .scanline_en(1'b0), .sleep_i(1'b0),
        .dbg_line_not_ready_o(miss));
    integer i,j,xx,yy,row;
    reg [23:0] want;
    initial begin
        repeat(12) @(negedge pix);
        rst_n=1;
        for(i=TOP-22; i<TOP+200*SCALE+22; i=i+1)
            for(j=0; j<858; j=j+1) begin
                @(negedge pix); x=j; y=i; #1;
                xx=(j+1)%858; yy=i+(j==857); row=(yy-TOP)/SCALE;
                if(xx<720) begin
                    want=24'hffffff;
                    if(VIEW && (yy<120 || yy>=360 || (VIEW==320 && (xx<180 || xx>=540))))
                        want=0;
                    if(yy>=TOP && yy<TOP+200*SCALE && xx>=LEFT && xx<LEFT+WIDTH)
                        want=(xx[0]^row[0]) ? 24'hff0000 : 24'h0000ff;
                    if({r,g,b}!==want)
                        $fatal(1,"view %0d (%0d,%0d) got %h expected %h",VIEW,xx,yy,{r,g,b},want);
                end
            end
        if(miss!==0 || requests!=WIDTH*50) $fatal(1,"miss=%d bursts=%d",miss,requests);
        $display("PASS view=%0d complete active image, borders, matte, %0d bursts, latency=%0d",VIEW,requests,LATENCY);
        $finish;
    end
endmodule
