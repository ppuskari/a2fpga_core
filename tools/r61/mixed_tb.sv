`timescale 1ns/1ps
module mixed_tb #(parameter LATENCY=18, LINE_TICKS=3441);
    localparam GS_VIEW=0;
    reg clk=0,pix=0,rst=0,hsync_w=0,vsync_w=0,shr=0;
    reg gs=1,console=0,txt=1,videx_mode_w=0;
    reg [8:0] scanline_w=0;
    reg [7:0] colors=8'h10;
    reg [3:0] border=0,expected[0:261];
    reg [9:0] x=0,y=500;
    wire clk_logic_w=clk,device_reset_n_w=rst;
    always #5 clk=~clk;
    always #10 pix=~pix;
    wire fb_we_w,fb_vsync_w,vgc_fb_we_w,vgc_fb_vsync_w;
    wire [17:0] fb_data_w,vgc_fb_data_w;
    `include "control.svh"
    wire atick,vtick,aa,va,ard,vrd,late;
    wire [7:0] ar,ag,ab,vr,vg,vb,miss,starved;
    wire [12:0] vaddr;
    reg [31:0] aux[0:8191],reference[0:23039];
    reg snapshot;
    initial begin
        snapshot=$test$plusargs("snapshot");
        if(snapshot) begin
            $readmemh("aux.hex",aux);
            $readmemh("pixels.hex",reference);
        end
    end
    reg [LATENCY-1:0] adel=0,vdel=0;
    always @(posedge clk) begin
        adel<={adel[LATENCY-2:0],ard};
        vdel<={vdel[LATENCY-2:0],vrd};
    end
    apple_video_gen #(.GS_MOUSETEXT(1),.PIXEL_START_TICK(10),.RASTER_TEXT_COLORS(1)) apple(
        .clk_i(clk),.reset_n_i(rst),.colors(colors),.shr(shr),.sw_gs_i(gs),
        .scanline(scanline_w),.hsync(apple_start),.vsync(vsync_w),.pixel_clk_en(atick),
        .active(aa),.r(ar),.g(ag),.b(ab),.video_data_i(32'ha0a0a0a0),
        .video_rd_o(ard),.video_ready_i(adel[LATENCY-1]),.dbg_chunk_not_ready_o(late));
    vgc_gen #(.LINE_INSERT(1)) vgc(
        .clk_i(clk),.reset_n_i(rst),.colors(colors),.shr(shr),.insert_i(mixed_frame),
        .scanline(scanline_w),.hsync(wide_start),.vsync(vsync_w),.pixel_clk_en(vtick),
        .active(va),.r(vr),.g(vg),.b(vb),.vgc_address_o(vaddr),
        .vgc_rd_o(vrd),.vgc_ready_i(vdel[LATENCY-1]),.vgc_data_i(snapshot?aux[vaddr]:(vaddr>=8064?32'h0f000f00:32'd0)),
        .dbg_missed_hsync_o(miss),.dbg_starved_o(starved));
    wire [7:0] sr,sg,sb;
    framebuffer_writer aw(.clk_i(clk),.reset_n_i(rst),.pixel_clk_en(atick),.active(aa),
        .r(ar),.g(ag),.b(ab),.scanline_i(scanline_w),.hsync_i(apple_start),.vsync_i(vsync_w),
        .apple_r_o(sr),.apple_g_o(sg),.apple_b_o(sb),
        .ssp_active_i(1'b1),.ssp_r_i(sr),.ssp_g_i(sg),.ssp_b_i(sb),
        .fb_we_o(fb_we_w),.fb_data_o(fb_data_w),.fb_vsync_o(fb_vsync_w));
    framebuffer_writer vw(.clk_i(clk),.reset_n_i(rst),.pixel_clk_en(vtick),.active(va),
        .r(vr),.g(vg),.b(vb),.scanline_i(scanline_w),.hsync_i(wide_start),.vsync_i(vsync_w),
        .ssp_active_i(1'b0),.fb_we_o(vgc_fb_we_w),.fb_data_o(vgc_fb_data_w),.fb_vsync_o(vgc_fb_vsync_w));
    wire wr,replay,foreground;
    wire [20:0] addr;
    wire [31:0] data;
    wire [3:0] sample;
    sdram_framebuffer #(.MIXED_ROWS(1)) fb(
        .clk(clk),.clk_pixel(pix),.rst_n(rst),.fb_vsync(fb_vsync_mux_w),.fb_we(fb_we_mux_w),
        .fb_width(fb_width_w),.fb_height(fb_height_w),.fb_data(fb_data_mux_w),
        .pad_text_i(mixed_frame && !insert_line),.fb_write_port_available(1'b1),
        .fb_write_port_wr(wr),.fb_write_port_addr(addr),.fb_write_port_data(data),
        .hdmi_cx(11'd0),.hdmi_cy(10'd500),.fb_read_port_ready(1'b0));
    gs_border_history hist(.clk(clk),.pix(pix),.rst_n(rst),.hsync(hsync_w),.vsync(vsync_w),
        .line(scanline_w),.color(border),.shr(1'b1),.live_shr(insert_line),.legacy(1'b1),
        .text_fg(colors[7:4]),.text_bg(colors[3:0]),.x(x),.y(y),
        .foreground(foreground),.sample(sample),.replay(replay));
    integer row=0,col=0,words=0,i,j,n;
    wire wide_row=row>=60 && row<132;
    always @(posedge clk) if (mixed_frame) begin
        if(late || miss || starved || (fb_we_w && vgc_fb_we_w)) $fatal(1,"renderer collision or stall");
        if(wr) begin
            if(addr!==row*320+col+(wide_row?0:20)) $fatal(1,"row %d col %d addr %d",row,col,addr);
            if(wide_row && data!==(snapshot?reference[(row-60)*320+col]:32'hf000f000))
                $fatal(1,"SHR row %d word %d data %h",row,col,data);
            words=words+1;
            col=col+1;
            if(col==(wide_row?320:280)) begin col=0; row=row+1; end
        end
    end
    task automatic line_start(input integer l);
        @(negedge clk); hsync_w=1; vsync_w=l==0; scanline_w=l;
        @(negedge clk); hsync_w=0; vsync_w=0;
    endtask
    initial begin
        use_videx_r=0; use_vgc_r=0;
        repeat(4) @(negedge clk); rst=1;
        // Discover a mid-frame pulse without changing the original pitch.
        shr=1; line_start(60); repeat(LINE_TICKS-2) @(negedge clk);
        if(!saw_insert || fb_width_w!=560) $fatal(1,"qualification");
        shr=0;
        `include "events.svh"
        line_start(238);
        if(row!=192 || col!=0 || words!=56640) $fatal(1,"wrong length %d",words);
        repeat(12) @(negedge pix); y=480;
        repeat(5) @(negedge pix);
        for(j=850;j<858;j=j+1) begin @(negedge pix); x=j; y=524; end
        for(i=0;i<480;i=i+1) begin
            n=(i/2+238)%262;
            for(j=0;j<858;j=j+1) begin
                @(negedge pix); x=j; y=i; #1;
                if(j==10 || j==710)
                    if(!replay || sample!==expected[n]) $fatal(1,"border %d %d %h",n,j,sample);
                if(i>=48 && i<432 && (j==39 || j==78 || j==79 || j==638 || j==639 || j==678))
                    if(foreground!==((n<60 || n>=132) && (j<79 || j>=639))) $fatal(1,"mask %d %d",i,j);
            end
        end
        line_start(0); repeat(2) @(negedge clk);
        if(!mixed_frame) $fatal(1,"dropped repeated split");
        line_start(0); repeat(2) @(negedge clk);
        if(mixed_frame || fb_width_w!=560) $fatal(1,"text restore");
        $display("PASS 120 text rows, 72 SHR rows, 56640 packed addresses, both margins and border copies");
        $finish;
    end
endmodule
