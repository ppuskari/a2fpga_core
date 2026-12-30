`timescale 1ns/1ps
module compare_tb;
    reg clk=0,pix=0,rst=0,hsync=0,vsync=0;
    always #5 clk=~clk;
    always #10 pix=~pix;
    reg [9:0] x=0,y=0;
    reg [8:0] line=0;
    reg [7:0] colors=8'hf0;
    reg [3:0] border=0;
    wire tick,active,video_rd,we,frame_start;
    wire [7:0] r,g,b,sr,sg,sb;
    wire [17:0] data;
    reg [15:0] video_delay=0;
    always @(posedge clk) video_delay<={video_delay[14:0],video_rd};
    // Expose the animated palette component on probe rows, vary actual
    // glyphs on the first 16 rows outside the moving band.
    reg [7:0] character;
    apple_video_gen #(.GS_MOUSETEXT(1),.VRAM_READ_LATENCY(16),
        .PIXEL_START_TICK(10),.RASTER_TEXT_COLORS(1)) apple(
        .clk_i(clk),.reset_n_i(rst),.colors(colors),.shr(1'b0),.sw_gs_i(1'b1),
        .scanline(line),.hsync(hsync),.vsync(vsync),.pixel_clk_en(tick),
        .active(active),.r(r),.g(g),.b(b),.video_data_i({4{character}}),
        .video_rd_o(video_rd),.video_ready_i(video_delay[15]));
    framebuffer_writer aw(.clk_i(clk),.reset_n_i(rst),.pixel_clk_en(tick),.active(active),
        .r(r),.g(g),.b(b),.scanline_i(line),.hsync_i(hsync),.vsync_i(vsync),
        .apple_r_o(sr),.apple_g_o(sg),.apple_b_o(sb),.fb_vsync_o(frame_start),
        .ssp_active_i(1'b1),.ssp_r_i(sr),.ssp_g_i(sg),.ssp_b_i(sb),
        .fb_we_o(we),.fb_data_o(data));

    wire pair_we;
    wire [7:0] pair_row,pair_data;
    wire [17:0] fetched;
    wire replay,fg,replay0,fg0;
    wire [3:0] sample,sample0;
`define HISTORY .clk(clk),.pix(pix),.rst_n(rst),.hsync(hsync),.vsync(vsync), \
        .line(line),.color(border),.shr(1'b1),.legacy(1'b1),.live_shr(1'b0), \
        .text_fg(colors[7:4]),.text_bg(colors[3:0]),.x(x),.y(y)
    ref_gs_border_history hist0(`HISTORY,.replay(replay0),.foreground(fg0),.sample(sample0));
    gs_border_history hist(`HISTORY,.replay(replay),.foreground(fg),.sample(sample),
        .track_i(1'b1),.pair_we_i(pair_we),.pair_row_i(pair_row),
        .pair_data_i(pair_data),.fetched_pair_i(fetched));

    wire rd,wr,burst,rd0,wr0,burst0;
    wire [20:0] ra,wa,ra0,wa0;
    wire [31:0] wd,wd0;
    wire [23:0] rgb,rgb0;
    reg [31:0] mem[0:53759],q0,q1;
    integer delay=0,cycle=0;
    // Match the seven-cycle read-to-first-beat latency here. Controller
    // priority reversals are checked separately with the SDRAM arbiter.
    reg [6:0] write_ack=0;
    always @(posedge clk) if(rst) write_ack<={write_ack[5:0],wr};
    wire ready=delay==2 || delay==1;
    wire available=cycle%17>2;
    wire [31:0] q=delay==2?q0:q1;
`define FB .clk(clk),.clk_pixel(pix),.rst_n(rst),.fb_vsync(frame_start),.fb_we(we),.fb_data(data), \
        .fb_width(11'd560),.fb_height(10'd192),.pad_text_i(1'b0),.text_shift_words_i(4'd0),.text_bg_i(18'd0), \
        .fb_write_port_available(available),.fb_write_port_ready(write_ack[6]),.fb_read_port_ready(ready),.fb_read_port_q(q),.fb_read_port_available(1'b1), \
        .hdmi_cx({1'b0,x}),.hdmi_cy(y),.cyclo_i(1'b0),.cyclo_live_i(1'b0),.scanline_en(1'b0),.sleep_i(1'b0)
    ref_sdram_framebuffer #(.MIXED_ROWS(1),.RASTER_FOREGROUND(1),.CYCLO_SIDES(1)) fb0(
        `FB,.fb_write_port_wr(wr0),.fb_write_port_addr(wa0),.fb_write_port_data(wd0),
        .fb_read_port_rd(rd0),.fb_read_port_addr(ra0),.fb_read_port_burst(burst0),
        .r_o(rgb0[23:16]),.g_o(rgb0[15:8]),.b_o(rgb0[7:0]),
        .border_color({sample0,14'd0}),.raster_foreground(fg0));
    sdram_framebuffer #(.MIXED_ROWS(1),.RASTER_FOREGROUND(1),.CYCLO_SIDES(1)) fb(
        `FB,.fb_write_port_wr(wr),.fb_write_port_addr(wa),.fb_write_port_data(wd),
        .fb_read_port_rd(rd),.fb_read_port_addr(ra),.fb_read_port_burst(burst),
        .r_o(rgb[23:16]),.g_o(rgb[15:8]),.b_o(rgb[7:0]),
        .border_color({sample,14'd0}),.raster_foreground(fg),
        .track_i(1'b1),.border_index_i(border),.pair_we_o(pair_we),.pair_row_o(pair_row),
        .pair_data_o(pair_data),.fetched_pair_o(fetched));

    integer reads=0,writes=0,n=0,offset,fd,en,et,eb,ev,t,k;
    integer owner[0:53759],side_gen[0:191][0:1];
    reg [3:0] index_mem[0:53759],expected[0:191][0:1];
    integer upward;
    integer frame=0,old_miss=0,new_miss=0,split=0,pixels=0,sides_checked=0;
    integer side,row,word,px=0;
    reg [3:0] want;
    function automatic [15:0] probe565(input [3:0] index);
        case(index)
            0: probe565=upward ? 16'hf79e : 0;
            1: probe565=16'hd006;
            2: probe565=16'h0012;
            15: probe565=16'hf79e;
            default: probe565='x;
        endcase
    endfunction
    always @(posedge clk) if(rst) begin
        cycle<=cycle+1;
        if({rd,wr}!=={rd0,wr0} || (rd && {ra,burst}!=={ra0,burst0}) ||
            (wr && {wa,wd}!=={wa0,wd0})) $fatal(1,"changed SDRAM stream");
        if(hsync) px=0;
        if(we) begin
            if((px==0 && t!=62) || (px==559 && t!=2298)) $fatal(1,"phase %d/%d",px,t);
            px=px+1;
        end
        if(wr) begin
            if(wa!=writes%53760 || ^wd===1'bx) $fatal(1,"write order/data %d %h",wa,wd);
            if (wa/280>=16 && wa%280==0 && wd[15:0]!==probe565(border))
                $fatal(1,"actual first word %h color %d row %d",wd,border,wa/280);
            if (wa/280>=16 && wa%280==279 && wd[31:16]!==probe565(border))
                $fatal(1,"actual last word %h color %d row %d",wd,border,wa/280);
            mem[wa]<=wd; owner[wa]<=n/262; writes=writes+1;
            // Separate scoreboard at memory acceptance, never reads DUT metadata.
            if(wa%280==0 || wa%280==279) index_mem[wa]<=border;
        end
        if(rd) begin
            if(delay!=0 || !burst) $fatal(1,"bad read");
            delay<=8; q0<=mem[ra]; q1<=mem[ra+1]; reads=reads+2;
            if(ra%280==0 || ra%280==278) begin
                word=ra+(ra%280!=0);
                expected[ra/280][ra%280!=0]<=index_mem[word];
                side_gen[ra/280][ra%280!=0]<=owner[word];
            end
        end else if(delay>0) delay<=delay-1;
    end
    always @(posedge pix) if(rst) begin
        if(x==857) begin x<=0;y<=y==524?0:y+1;end else x<=x+1;
        if(x==0 && y==480 && hist0.valid) frame=frame+1;
        if(hist0.valid && y<480 && x<719) begin
            if({fg,replay}!=={fg0,replay0}) $fatal(1,"mask change");
            if(y>=48 && y<432 && (x<79 || x>=639)) begin
                side=x>=639;
                row=(y-48)/2;
                want=expected[row][side];
                if(x==10 || x==710) begin
                    sides_checked=sides_checked+1;
                    if(side==0 && side_gen[row][0]!=side_gen[row][1]) split=split+1;
                    if(want!==sample0) old_miss=old_miss+1;
                    if(want!==sample || ^want===1'bx) begin
                        if(new_miss<8) $display("bad row=%d copy=%d side=%d expected=%h got=%h forward=%h snapshot=%h flag=%b",row,y[0],side,want,sample,fetched,hist.snapshot,hist.use_sides);
                        new_miss=new_miss+1;
                    end
                end
            end else begin
                if(rgb!==rgb0) $fatal(1,"non-side pixel %d %d",x,y);
                if(x>=79 && x<639 && y>=48 && y<432) begin
                    if(^rgb===1'bx) $fatal(1,"undefined pixel");
                    pixels=pixels+1;
                end
            end
        end
        if(x==0 && y==480 && frame==1) begin
            $display("pixels=%d sides=%d R62B misses=%d R66 misses=%d split copies=%d reads=%d writes=%d",pixels,sides_checked,old_miss,new_miss,split,reads,writes);
            if(pixels!=215040 || sides_checked!=768 || new_miss || !old_miss) $fatal(1,"coverage");
            $finish;
        end
    end
    initial begin
        if(!$value$plusargs("offset=%d",offset)) $fatal(1,"offset");
        if(!$value$plusargs("fg=%d",upward)) $fatal(1,"fg");
        fd=$fopen("events","r");
        if($fscanf(fd,"%d %d %d %d",en,et,eb,ev)!=4) $fatal(1,"no events");
        repeat(6) @(negedge clk);
        k=((900900-offset)%900900)/2;
        x=k%858; y=k/858; rst=1;
        for(n=0;n<262*5;n=n+1) begin
            line=n%262; vsync=line==0; hsync=1;
            character=line<16 ? (8'hc1+line) : (upward ? 8'h20 : 8'ha0);
            @(negedge clk); hsync=0;vsync=0;
            if(line==0) begin
                $display("native frame %d HDMI y %d x %d",n/262,y,x);
                $fflush();
            end
            for(t=0;t<3438+(n%2);t=t+1) begin
                if(en==n && et==t) begin
                    if(eb) border=ev; else colors=ev;
                    if($fscanf(fd,"%d %d %d %d",en,et,eb,ev)!=4) en=-1;
                end
                @(negedge clk);
            end
            if(line<192 && px!=560) $fatal(1,"pixel count %d",px);
        end
        $fatal(1,"timeout");
    end
endmodule
