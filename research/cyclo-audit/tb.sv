`timescale 1ns/1ps
module tb;
    bit clk,pix,rst_n,hsync,vsync,shr=1,live_shr=1;
    bit [8:0] line;
    bit [9:0] x=10,y=500;
    bit [3:0] color;
    wire replay,foreground,rb,fb;
    wire [3:0] sample,sb;
    gs_border_history d(.*);
    baseline b(.sample(sb),.replay(rb),.foreground(fb),.*);
    reg [7:0] scb[0:199];
    reg [11:0] pal=0;
    reg [11:0] fetched[0:199], reconstructed[0:199];
    bit synthetic;
    integer probe_count=0;
    integer hi_at=-1, lo_at=-1, tap_row=-1, taps=0, compared=0;
    wire [11:0] stream_color = rgb(color);
    wire [12:0] va;
    wire vr,active;
    wire [7:0] missed,starved,red,green,blue;
    bit ready;
    integer cyc=0, pixels=0, fill_pixels=0;
    wire enable=cyc%4==0;
    reg [31:0] scb_word;
    always @* begin
        scb_word=0;
        if(line<200) scb_word=scb[line]*32'h01010101;
    end
    wire [31:0] vd=va>=8064 ? {16'h0abc,4'b0,(va==8128 ? 12'h009 : pal)} :
                     va>=8000 ? scb_word : va%40==0 ? 32'h10 : 0;
    vgc_gen g(.clk_i(clk),.reset_n_i(rst_n),.live_shr(live_shr),
        .ps_pixel_clk_en(enable),.ps_hsync(hsync),.ps_vsync(vsync),.ps_scanline(line),
        .ps_active(active),.ps_r(red),.ps_g(green),.ps_b(blue),
        .vgc_address_o(va),.vgc_rd_o(vr),.vgc_data_i(vd),.vgc_ready_i(ready),
        .dbg_missed_hsync_o(missed),.dbg_starved_o(starved));
    always @(posedge clk) begin
        ready<=vr;
        cyc<=cyc+1;
        // Tap the actual response, then sample C034 only. This is a
        // simulation scoreboard, with no fanout on production circuitry.
        if(ready && (va==8064 || va==8128) && line<200) begin
            fetched[line]<=vd[11:0];
            if(va==8128) reconstructed[line]<=12'h009;
            else begin
                tap_row<=line;
                hi_at<=cyc+2482+((synthetic && line>=179) ? 105 : 0); // 47 * 52.8 clocks
                lo_at<=cyc+2693+((synthetic && line>=179) ? 105 : 0); // 51 * 52.8 clocks
            end
        end
        if(cyc==hi_at) reconstructed[tap_row][11:8]<=stream_color[11:8];
        if(cyc==lo_at) begin
            reconstructed[tap_row][7:0]<=stream_color[7:0];
            taps<=taps+1;
        end
        if(active && enable) begin
            pixels<=pixels+1;
            if(scb[line]==8'h20) begin
                fill_pixels<=fill_pixels+1;
                if({red,green,blue}!==24'ha0b0c0) $fatal(1,"bad fill %d %h",line,{red,green,blue});
            end
        end
    end
    function [11:0] rgb(input [3:0] idx);
        reg [191:0] lut;
        begin
            lut=192'hfff4f9ff01d0f98aaaf608506af22f555072d2d009d03000;
            rgb=lut[idx*12+:12];
        end
    endfunction
    integer fd,t,a,v,n,i,j,h,r,l,mode,phase;
    integer left0=0,right0=0,left1=0,right1=0,eligible=0,checked=0;
    reg [3:0] copy[0:719];
    task pixel; begin #1;pix=1;#1;pix=0;end endtask
    task logic_edge; begin #1;clk=1;#1;clk=0;end endtask
    initial begin
        if(!$value$plusargs("mode=%d",mode)) $fatal;
        if(!$value$plusargs("phase=%d",phase)) phase=0;
        synthetic=$test$plusargs("stretch");
        fd=$fopen("stim","r");
        if(!fd) $fatal;
        for(i=0;i<200;i=i+1) begin
            n=$fscanf(fd,"%d",v);
            if(n!=1) $fatal;
            scb[i]=v;
        end
        n=$fscanf(fd,"%d%d%d",t,a,v);
        logic_edge;pixel;rst_n=1;vsync=1;logic_edge;vsync=0;
        for(i=-20;i<=242;i=i+1) begin
            line=(i+262)%262;
            for(j=0;j<3432;j=j+1) begin
                while(n==3 && i*3432+j>=t+phase) begin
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
        if(missed || starved || pixels!=128000 || !fill_pixels) $fatal(1,"VGC %d %d %d %d",missed,starved,pixels,fill_pixels);
        repeat(5)pixel;
        x=0;y=480;pixel;
        if(!d.valid || !b.valid || d.display_count!=b.display_count) $fatal;
        for(i=0;i<d.display_count;i=i+1)
            if(d.events[{d.display_bank,i[7:0]}]!==b.events[{b.display_bank,i[7:0]}]) $fatal;
        y=524;
        for(x=850;x<858;x=x+1)pixel;
        for(y=0;y<480;y=y+1) begin
            r=y/2-20;
            for(x=0;x<858;x=x+1) begin
                #1;h=x+1;
                if({replay,foreground}!=={rb,fb}) $fatal(1,"mask %d %d",y,h);
                if(h<720 && replay) begin
                    if(^sample===1'bx) $fatal;
                    if(!y[0]) copy[h]=sample;
                    else if(sample!==copy[h]) $fatal;
                    checked=checked+1;
                    if(mode==1 || r<0 || r>=200) begin
                        if(sample!==sb) $fatal(1,"changed protected pixel row=%d x=%d",r,h);
                    end else if((r<56 || r>=179) && (h<40 || h>=680)) begin
                        if(synthetic && (r==180 || r==193 || r==194)) begin
                            // Both copies. Pale blue at 180 remains aligned.
                            // At 193 only the left side still shows medium blue.
                            if(r==180 && (sample!==7 || fetched[r]!==12'h6af)) $fatal(1,"top");
                            if(r==193 && (sample!==(h<40 ? 6 : 7) || fetched[r]!==12'h6af)) $fatal(1,"bottom");
                            if(r==194 && (sample!==(h<40 ? 7 : 0) || fetched[r]!==0)) $fatal(1,"late");
                            probe_count=probe_count+1;
                        end
                        if(^fetched[r]===1'bx || reconstructed[r]!==fetched[r])
                            $fatal(1,"row %d ref=%h got=%h",r,fetched[r],reconstructed[r]);
                        compared=compared+1;
                        eligible=eligible+1;
                        if(h<40) begin
                            left0=left0+(rgb(sb)!=fetched[r]);
                            left1=left1+(rgb(sample)!=fetched[r]);
                        end else begin
                            right0=right0+(rgb(sb)!=fetched[r]);
                            right1=right1+(rgb(sample)!=fetched[r]);
                        end
                    end
                end
                pixel;
            end
        end
        if(synthetic) begin
            if(probe_count!=474) $fatal(1,"probe coverage");
            $display("SYNTHETIC ONLY: 60-cycle loop reproduced left-only lag across %0d samples",probe_count);
        end
        if(!mode && compared!=77*79*2) $fatal(1,"coverage %d",compared);
        $display("matched=%0d taps=%0d",compared,taps);
        shr=0;repeat(5)pixel;x=2;y=45;#1;
        if(replay || foreground) $fatal;
        $display("PASS mode=%0d phase=%0d checked=%0d fill=%0d eligible=%0d L=%0d->%0d R=%0d->%0d",mode,phase,checked,fill_pixels,eligible,left0,left1,right0,right1);
    end
endmodule
