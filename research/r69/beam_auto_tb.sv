`timescale 1ns/1ps
module beam_auto_tb;
    reg clk=0,pix=0,rst=0,hsync=0,vsync=0,launch=0;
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
        .scanline(line),.hsync(launch),.vsync(vsync),.pixel_clk_en(tick),
        .active(active),.r(r),.g(g),.b(b),.video_data_i({4{character}}),
        .video_rd_o(video_rd),.video_ready_i(video_delay[15]));
    framebuffer_writer aw(.clk_i(clk),.reset_n_i(rst),.pixel_clk_en(tick),.active(active),
        .r(r),.g(g),.b(b),.scanline_i(line),.hsync_i(launch),.vsync_i(vsync),
        .apple_r_o(sr),.apple_g_o(sg),.apple_b_o(sb),.fb_vsync_o(frame_start),
        .ssp_active_i(1'b1),.ssp_r_i(sr),.ssp_g_i(sg),.ssp_b_i(sb),
        .fb_we_o(we),.fb_data_o(data));

    wire pair_we;
    wire [7:0] pair_row,pair_data;
    wire [17:0] fetched;
    wire replay,fg,replay0,fg0,late_ready;
    reg auto_late=0;
    wire [3:0] sample,sample0;
`define HISTORY .clk(clk),.pix(pix),.rst_n(rst),.hsync(hsync),.vsync(vsync), \
        .line(line),.color(border),.shr(1'b1),.legacy(1'b1),.live_shr(1'b0), \
        .text_fg(colors[7:4]),.text_bg(colors[3:0]),.x(x),.y(y)
    gs_border_history hist(`HISTORY,.replay(replay),.foreground(fg),.sample(sample),
        .late_text_o(late_ready),.track_i(1'b1),.pair_we_i(pair_we),.pair_row_i(pair_row),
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
    integer frame=0,split=0,pixels=0,sides_checked=0;
    integer source_split=0,source_rows=0,source_steps=0,display_split=0,display_rows=0,gen_split=0,side_miss=0,late=0;
    integer rendered_row=0,step_x=0,print_count=0;
    reg [15:0] first_native,last_native,first_display,last_display,left_display,right_display;
    wire [15:0] native565={data[17:13],data[11:6],data[5:1]};
    wire [15:0] display565={rgb[23:19],rgb[15:10],rgb[7:3]};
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
        if(launch) begin px=0; rendered_row=line; step_x=-1; end
        if(we) begin
            if(px==0) begin first_native=native565; last_native=native565; end
            if(px>0 && native565!==last_native) begin
                if(step_x<0) step_x=px;
                last_native=native565;
            end
            if(px==559 && auto_late && rendered_row>=16 && rendered_row<192) begin
                source_rows=source_rows+1;
                if(step_x>=0) begin
                    source_split=source_split+1; source_steps=source_steps+step_x;
                    if(source_split<=8) $display("source split row=%0d first=%h last=%h split_x=%0d HDMI_x=%0d",rendered_row,first_native,last_native,step_x,step_x+80);
                end
            end
            px=px+1;
        end
        if(wr) begin
            if(wa!=writes%53760 || ^wd===1'bx) $fatal(1,"write order/data %d %h",wa,wd);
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
        if(x==0 && y==480 && hist.valid) frame=frame+1;
        if(frame==3 && y>=80 && y<432) begin
            row=(y-48)/2;
            if(x==10) left_display=probe565(sample);
            if(x==710) begin
                right_display=probe565(sample);
                display_rows=display_rows+1;
                if(first_display!==last_display) begin
                    display_split=display_split+1;
                    if(side_gen[row][0]!=side_gen[row][1]) gen_split=gen_split+1;
                    if(print_count<12) begin
                        $display("display split row=%0d copy=%0d colors=%h/%h border=%h/%h owners=%0d/%0d",row,y[0],first_display,last_display,left_display,right_display,side_gen[row][0],side_gen[row][1]);
                        print_count=print_count+1;
                    end
                end
                if(left_display!==first_display || right_display!==last_display) side_miss=side_miss+1;
            end
            if(x==79) first_display=display565;
            if(x==638) last_display=display565;
        end
        if(x==0 && y==480 && frame==4) begin
            $display("RESULT late=%0d source_rows=%0d source_split=%0d split_x_sum=%0d display_rows=%0d display_split=%0d generation_split=%0d border_mismatch=%0d reads=%0d writes=%0d",late,source_rows,source_split,source_steps,display_rows,display_split,gen_split,side_miss,reads,writes);
            if(source_rows!=704 || display_rows!=352 || source_split!=0 || display_split!=0 || side_miss!=0) $fatal(1,"steady-state raster regression");
            $finish;
        end
    end
    initial begin
        if(!$value$plusargs("late=%d",late)) late=0;
        if(!$value$plusargs("offset=%d",offset)) $fatal(1,"offset");
        if(!$value$plusargs("fg=%d",upward)) $fatal(1,"fg");
        fd=$fopen("events","r");
        if($fscanf(fd,"%d %d %d %d",en,et,eb,ev)!=4) $fatal(1,"no events");
        repeat(6) @(negedge clk);
        k=((900900-offset)%900900)/2;
        x=k%858; y=k/858; rst=1;
        for(n=0;n<262*7;n=n+1) begin
            line=n%262; vsync=line==0; hsync=1; if(vsync) auto_late=late_ready; launch=!auto_late;
            character=line<16 ? (8'hc1+line) : (upward ? 8'h20 : 8'ha0);
            @(negedge clk); hsync=0;vsync=0;launch=0;
            if(line==0) begin
                $display("native frame %d HDMI y %d x %d",n/262,y,x);
                $fflush();
            end
            for(t=0;t<3438+(n%2);t=t+1) begin
                launch=auto_late && t==1376;
                if(en==n && et==t) begin
                    if(eb) border=ev; else colors=ev;
                    if($fscanf(fd,"%d %d %d %d",en,et,eb,ev)!=4) en=-1;
                end
                @(negedge clk);
            end
            if(!auto_late && line<192 && px!=560) $fatal(1,"pixel count %d",px);
        end
        $fatal(1,"timeout");
    end
endmodule

