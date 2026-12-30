`timescale 1ns/1ps
module tb #(parameter SIDES=1);
    bit clk,pix,rst_n,hsync,vsync,shr=1,live_shr=1,legacy=0;
    bit [8:0] line;
    bit [9:0] x=10,y=500;
    bit [3:0] color;
    wire replay,foreground;
    wire [3:0] sample;
    reg [3:0] text_fg=15, text_bg=0;
    wire track_i = 0, pair_we_i = 0;
    wire [7:0] pair_row_i = 0, pair_data_i = 0;
    wire [17:0] fetched_pair_i = 0;
    gs_border_history history(.*);
    wire locked;
    gs_cyclo_detect detector(.shr(shr && live_shr),.*);
    reg p1,p2;
    always @(posedge pix) begin p1<=locked; p2<=p1; end

    reg [7:0] scb[0:199];
    reg [11:0] pal=0;
    reg [11:0] fetched[0:199];
    wire [12:0] va;
    wire vr,active;
    wire [7:0] missed,starved,red,green,blue;
    bit ready;
    integer cyc=0, pixels=0, fill_pixels=0, words=0;
    wire enable=cyc%4==0;
    wire glyph=line>=185 && line<=191;
    wire [31:0] vd=va>=8064 ? {16'h0abc,4'b0,(va==8128 ? 12'h009 : pal)} :
                     va>=8000 ? (line<200 ? {4{scb[line]}} : 0) :
                     glyph ? 32'h11111111 : (line>=110 && line<=113 && va%40==0 ? 32'h10 : 0);
    vgc_gen g(.clk_i(clk),.reset_n_i(rst_n),.live_shr(live_shr),
        .ps_pixel_clk_en(enable),.ps_hsync(hsync),.ps_vsync(vsync),.ps_scanline(line),
        .ps_active(active),.ps_r(red),.ps_g(green),.ps_b(blue),
        .vgc_address_o(va),.vgc_rd_o(vr),.vgc_data_i(vd),.vgc_ready_i(ready),
        .dbg_missed_hsync_o(missed),.dbg_starved_o(starved));
    always @(posedge clk) begin
        ready<=vr;
        cyc<=cyc+1;
        // Record entry zero for every selected bank, including interior artwork.
        if(ready && va>=8064 && va[2:0]==0 && line<200) fetched[line]<=vd[11:0];
        if(active && enable) begin
            pixels<=pixels+1;
            if(scb[line]==8'h20) begin
                fill_pixels<=fill_pixels+1;
                if({red,green,blue}!==24'ha0b0c0) $fatal(1,"fill");
            end
        end
    end
    function automatic [17:0] expand(input [11:0] c);
        expand={c[11:8],2'b0,c[7:4],2'b0,c[3:0],2'b0};
    endfunction
    function automatic [23:0] hdmi(input [11:0] c);
        reg [17:0] z;
        begin
            z=expand(c);
            z[12]=z[17]; z[0]=z[5];
            hdmi={z[17:12],z[17:16],z[11:6],z[11:10],z[5:0],z[5:4]};
        end
    endfunction
    function automatic [11:0] rgb(input [3:0] idx);
        reg [191:0] lut;
        begin
            lut=192'hfff4f9ff01d0f98aaaf608506af22f555072d2d009d03000;
            rgb=lut[idx*12+:12];
        end
    endfunction
    // Two-beat SDRAM responder. Store the packed writes from the real
    // framebuffer, then replay the same image through the read FIFO.
    reg [31:0] mem[0:63999];
    wire [20:0] ra,wa;
    wire rd,we;
    wire [31:0] wd;
    reg [31:0] q;
    bit valid,beat,play;
    bit [4:0] response_delay;
    wire [4:0] faults;
    reg [20:0] second;
    wire [23:0] out_rgb;
    wire fb_clk=clk;
    wire [7:0] late;
    always @(posedge fb_clk) begin
        if(we) begin
            if(wa!==words) $fatal(1,"bad write %d %d",wa,words);
            mem[wa]<=wd;
            words<=words+1;
        end
        // Allow CDC/service latency before two consecutive returns.
        // A zero-wait mock can overrun the 3-tick/word unpacker.
        response_delay<={response_delay[3:0],rd};
        valid<=response_delay[4]||beat;
        beat<=response_delay[4];
        if(rst_n && (faults[1] || faults[0])) $fatal(1,"FIFO drop");
        if(response_delay[4]) begin q<=mem[ra]; second<=ra+1; end
        else if(beat) q<=mem[second];
    end
    sdram_framebuffer #(.CYCLO_SIDES(SIDES),.RASTER_FOREGROUND(1)) fb (
        .clk(fb_clk),.clk_pixel(pix),.rst_n(rst_n),
        .fb_vsync(vsync && !play),.fb_we(enable && active && !play),
        .fb_data({red[7:2],green[7:2],blue[7:2]}),
        .fb_width(11'd640),.fb_height(10'd200),
        .fb_write_port_available(1'b1),.fb_write_port_wr(we),.fb_write_port_addr(wa),.fb_write_port_data(wd),
        .fb_read_port_available(1'b1),.fb_read_port_addr(ra),.fb_read_port_rd(rd),
        .fb_read_port_q(q),.fb_read_port_ready(valid),
        .hdmi_cx({1'b0,x}),.hdmi_cy(y),.r_o(out_rgb[23:16]),.g_o(out_rgb[15:8]),.b_o(out_rgb[7:0]),
        .border_color(expand(rgb(sample))),.cyclo_i(p2),.cyclo_live_i(shr),
        .raster_foreground(foreground),.scanline_en(1'b0),.sleep_i(1'b0),
        .dbg_fault_event_o(faults),.dbg_line_not_ready_o(late));
    integer marks=0;
    integer fd,t,a,v,n,i,j,h,r,mode,expect_lock,side=0,checked=0,untouched=0;
    task logic_edge; begin #1;clk=1;#1;clk=0;end endtask
    task pixel; begin
        if(play) begin logic_edge;logic_edge;end
        #1;pix=1;#1;pix=0;
    end endtask
    initial begin
        if(!$value$plusargs("mode=%d",mode) || !$value$plusargs("expect_lock=%d",expect_lock)) $fatal;
        fd=$fopen("stim","r");
        for(i=0;i<200;i=i+1) begin
            n=$fscanf(fd,"%d",v);
            if(n!=1) $fatal;
            scb[i]=v;
        end
        n=$fscanf(fd,"%d%d%d",t,a,v);
        logic_edge;pixel;rst_n=1;
        // Prime the VGC mode latch before row 0, without starting the writer.
        play=1;vsync=1;logic_edge;vsync=0;play=0;
        for(i=-20;i<=242;i=i+1) begin
            line=(i+262)%262;
            for(j=0;j<3432;j=j+1) begin
                while(n==3 && i*3432+j>=t) begin
                    case(a)
                        52:color=v[3:0];
                        41:live_shr=v[7];
                        60:pal[7:0]=v;
                        61:pal[11:8]=v[3:0];
                        default:$fatal;
                    endcase
                    n=$fscanf(fd,"%d%d%d",t,a,v);
                end
                hsync=j==0;vsync=i==0&&hsync;
                logic_edge;
                if(j%2==0)pixel;
            end
        end
        if(missed || starved || pixels!=128000 || fill_pixels!=2560 || words!=64000)
            $fatal(1,"pipeline %d %d %d %d %d",missed,starved,pixels,fill_pixels,words);
        play=1;vsync=1;logic_edge;vsync=0;
        repeat(5)pixel;
        if(p2!==expect_lock[0]) $fatal(1,"lock %d expected %d",p2,expect_lock);
        x=0;y=480;pixel;x=1;
        if(!history.valid || fb.cyclo_frame !== (expect_lock[0] || SIDES==2)) $fatal;
        // An Apple vsync without a match must not drop the active HDMI selection.
        vsync=1;logic_edge;vsync=0;repeat(5)pixel;
        if(p2 || fb.cyclo_frame !== (expect_lock[0] || SIDES==2)) $fatal(1,"frame hold");
        y=524;
        for(x=850;x<858;x=x+1)pixel;
        for(y=0;y<480;y=y+1) begin
            r=y/2-20;
            for(x=0;x<858;x=x+1) begin
                #1;h=x+1;
                if(h<720) begin
                    if(r>=0 && r<200 && h>=40 && h<680 && !foreground) begin
                        if(out_rgb!==hdmi((r>=185 && r<=191)||(r>=110 && r<=113) ? 12'habc : fetched[r]))
                            $fatal(1,"active r=%d x=%d out=%h ref=%h",r,h,out_rgb,fetched[r]);
                        checked=checked+1;
                    end else if(h>=18 && h<26 && y>=96 && y<104) begin
                        if(out_rgb!==(SIDES==2 ? 24'h00ffff : expect_lock ? 24'h00ff00 : 24'hff00ff))
                            $fatal(1,"marker %h x=%d y=%d",out_rgb,h,y);
                        marks=marks+1;
                    end else if((expect_lock || SIDES==2) && ((r>=0 && r<56)||(r>=179 && r<200))) begin
                        if(out_rgb!==hdmi(fetched[r]) || ^out_rgb===1'bx)
                            $fatal(1,"side r=%d x=%d out=%h ref=%h",r,h,out_rgb,fetched[r]);
                        side=side+1;
                    end else begin
                        if(out_rgb!==hdmi(rgb(sample))) $fatal(1,"fallback r=%d x=%d",r,h);
                        untouched=untouched+1;
                    end
                end
                pixel;
            end
        end
        if(late || marks!=64 || ((expect_lock || SIDES==2) && side!=12102) || (!mode && checked!=256000)) $fatal(1,"coverage %d %d %d",side,checked,late);
        vsync=1;logic_edge;vsync=0;repeat(4)pixel;
        if(p2) $fatal(1,"stale lock");
        x=0;y=480;pixel;
        if(fb.cyclo_frame !== (SIDES==2)) $fatal(1,"stale HDMI selection");
        shr=0;repeat(5)pixel;
        if(fb.cyclo_frame || fb.diagnostic || fb.use_side) $fatal(1,"SHR exit");
        if(replay || foreground) $fatal;
        $display("PASS lock=%d active=%d side=%d fallback=%d",expect_lock,checked,side,untouched);
    end
endmodule
