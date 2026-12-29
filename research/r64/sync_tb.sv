`timescale 1ns/1ps
module sync_tb #(parameter PHASE=0, parameter MIXED=0);
    reg clk=0,pix=0,rst_n=0;
    always #5 clk=~clk;
    always #10 pix=~pix;
    reg hsync=0,vsync=0,live_shr=0;
    reg [8:0] line=238;
    reg [3:0] color=0,text_fg=15,text_bg=0;
    reg [9:0] x=0,y=0;
    wire replay,foreground,cap_write,display_locked,display_mixed,complete,wide;
    wire [1:0] cap_bank,display_bank;
    wire [3:0] sample;
    gs_border_history #(.LOCK_LEGACY_FB(1)) hist(.clk(clk),.pix(pix),.rst_n(rst_n),
        .hsync(hsync),.vsync(vsync),.line(line),.color(color),.shr(1'b1),.live_shr(live_shr),.legacy(1'b1),
        .text_fg(text_fg),.text_bg(text_bg),.x(x),.y(y),.replay(replay),.foreground(foreground),.sample(sample),
        .fb_complete_i(complete),.fb_mixed_i(wide),.capture_write_o(cap_write),.capture_bank_o(cap_bank),
        .display_locked_o(display_locked),.display_bank_o(display_bank),.display_mixed_o(display_mixed));
    reg we=0;
    reg [17:0] data=0;
    wire rd,wr, burst;
    wire [20:0] rd_addr,wr_addr;
    wire [31:0] wr_data;
    integer own[0:3][0:215];
    localparam WORDS=MIXED?320:280;
    integer gen=0, bank_gen[0:2];
    integer reads=0,writes=0,old_request=0,publications=0,display_frames=0;
    reg [3:0] expected[0:11][0:261];
    reg [3:0] left_expected[0:11][0:261];
    integer expected_row, dg, b, cnt;
    integer pending=0, address=0;
    reg tail=0;
    function automatic integer addr_bank(input integer a);
        addr_bank = a<'h11000 ? 3 : (a-'h11000)/'h10000;
    endfunction
    function automatic integer addr_row(input integer a);
        addr_row = (a-(addr_bank(a)==3?0:base(addr_bank(a))))/WORDS;
    endfunction
    wire [17:0] mem_rgb=18'(own[addr_bank(address)][addr_row(address)]*64+addr_row(address));
    wire [15:0] mem565={mem_rgb[17:13],mem_rgb[11:6],mem_rgb[5:1]};
    wire [31:0] mem_data={mem565,mem565};
    wire ready=pending==2 || tail;
    always @(posedge clk) begin
        tail<=pending==2;
        if(rd) begin
            if(!burst || pending!=0) $fatal(1,"unexpected request");
            pending<=8; address<=rd_addr;
        end else if(pending>0) begin pending<=pending-1; if(ready) address<=address+1; end
        if(ready) begin
            reads<=reads+1;
            if(display_locked && own[addr_bank(address)][addr_row(address)]!==bank_gen[display_bank])
                $fatal(1,"frame ownership: addr %h owner %d display %d bank %d",address,own[addr_bank(address)][addr_row(address)],bank_gen[display_bank],display_bank);
        end
        if(wr) begin
            if(wr_addr>=262144) $fatal(1,"SDRAM region overflow");
            if(display_locked && wr_addr>=base(display_bank) && wr_addr<base(display_bank)+61440)
                $fatal(1,"write into displayed bank");
            own[addr_bank(wr_addr)][addr_row(wr_addr)]<=gen; writes<=writes+1;
        end
        if(hist.request!=old_request) begin
            old_request<=hist.request; publications<=publications+1;
            bank_gen[hist.pending]<=gen;
            $display("published gen %d bank %d mixed %b pairs %b",gen,hist.pending,hist.pending_mixed,hist.pending_right_advance);
        end
    end
    function automatic integer base(input integer bank);
        base='h11000+bank*'h10000;
    endfunction
    wire [7:0] miss;
    sdram_framebuffer #(.MIXED_ROWS(1),.LOCK_LEGACY_FB(1)) fb(
        .clk(clk),.clk_pixel(pix),.rst_n(rst_n),.fb_vsync(vsync),.fb_we(we),.fb_data(data),
        .fb_width(MIXED?11'd640:11'd560),.fb_height(10'd192),.pad_text_i(MIXED && !live_shr),
        .text_shift_words_i(4'd0),.text_bg_i(18'd0),.capture_write_i(cap_write),.capture_bank_i(cap_bank),
        .display_locked_i(display_locked),.display_bank_i(display_bank),.display_mixed_i(display_mixed),
        .capture_complete_o(complete),.capture_mixed_o(wide),
        .fb_write_port_available(1'b1),.fb_write_port_wr(wr),.fb_write_port_addr(wr_addr),.fb_write_port_data(wr_data),
        .fb_read_port_rd(rd),.fb_read_port_addr(rd_addr),.fb_read_port_burst(burst),
        .fb_read_port_ready(ready),.fb_read_port_q(mem_data),.fb_read_port_available(1'b1),
        .hdmi_cx({1'b0,x}),.hdmi_cy(y),.border_color(18'd0),.raster_foreground(foreground),
        .cyclo_i(1'b0),.cyclo_live_i(1'b0),.scanline_en(1'b0),.sleep_i(1'b0),.dbg_line_not_ready_o(miss));
    integer n,t,k,band_start,sp,ep, width;
    reg [3:0] target_color, oldcolor;
    // Actual trace is 4 changes four native lines apart, moves 2 per frame.
    // Alternate BG and FG linkage to test both directions, and drop the
    // final pixels on gen 3 (whole-pair rejection, not an isolated border).
    task automatic native_line(input integer nr);
        begin
            @(negedge clk);line=nr;hsync=1;vsync=nr==0;
            if(nr==0) gen=gen+1;
            @(negedge clk);hsync=0;vsync=0;
            band_start=52+2*gen;
            oldcolor=color;
            target_color=color;
            if(MIXED) begin
                if(nr==60) target_color=0;
                if(nr==86 || nr==104) target_color=2;
                if(nr==88 || nr==106) target_color=0;
                if(nr==132) target_color=4;
                if(nr==134) target_color=0;
            end else begin
                if(nr==band_start) target_color=1;
                if(nr==band_start+4) target_color=15;
                if(nr==band_start+8) target_color=2;
                if(nr==band_start+12) target_color=0;
            end
            expected[gen][nr]=target_color; left_expected[gen][nr]=oldcolor;
            if(MIXED && nr>60 && nr<132) left_expected[gen][nr]=oldcolor;
            if(MIXED && nr==60) left_expected[gen][nr]=target_color;
            if(MIXED && nr>=132) left_expected[gen][nr]=target_color;
            if(MIXED && nr<60) left_expected[gen][nr]=target_color;
            width=MIXED && nr>=60 && nr<132 ? 640:560;
            sp=MIXED ? 1000:62; ep=sp+4*width;
            // Mixed SHR starts earlier than delayed text. Keep the start
            // below the next native line; its H12 selection is explicit.
            if(MIXED && width==640) begin sp=700;ep=sp+4*width;end
            for(t=0;t<3439;t=t+1) begin
                if(t==636 && MIXED) live_shr=(nr>=60 && nr<132);
                if(t==690) color=target_color;
                if(t==1166 && color!=oldcolor && !(MIXED && live_shr)) begin
                    if(gen%2==1 || MIXED) begin text_bg=color; if(MIXED) text_fg=color==4?8:15; end
                    else text_fg=color==0?15:color;
                end
                we=nr<192 && t>=sp && t<ep && ((t-sp)%4)==0 && !(gen==3 && nr==191);
                data=18'(gen*64+nr);
                @(negedge clk);
            end
            we=0;
        end
    endtask
    initial begin
        repeat(5) @(negedge clk);rst_n=1;
        for(n=238;n<262;n=n+1) native_line(n);
        repeat(5) begin for(n=0;n<262;n=n+1) native_line(n);end
        if(publications<3 || display_frames<2 || miss!=0) $fatal(1,"coverage/publication/fetch failure");
        $display("PASS phase=%d mixed=%d generations=%d publications=%d read words=%d write words=%d checked HDMI frames=%d",PHASE,MIXED,gen,publications,reads,writes,display_frames);
        $display("native-frame diagnostic line-not-ready counter %d",miss);
        $finish;
    end
    initial begin
        wait(rst_n);repeat(PHASE) @(negedge pix);
        // Sequential HDMI raster, not a forced acknowledgement per native
        // frame. Shift the raster start to exercise different phase order.
        forever begin
            @(negedge pix);
            if(x==857) begin x=0;y=y==524?0:y+1;end else x=x+1;
            #1;
            if(x==0 && y==480 && display_locked) display_frames=display_frames+1;
            if(display_locked && y>=48 && y<432 && x==400) begin
                dg=bank_gen[display_bank]; expected_row=(y/2)-24;
                if(fb.lb_rd_data_r!==fb.rgb565_to_666(fb.rgb666_to_565(18'(dg*64+expected_row))))
                    $fatal(1,"center line does not match leased generation: gen=%d row=%d data=%h",dg,expected_row,fb.lb_rd_data_r);
            end
            if(display_locked && y>=48 && y<432 && (x==10 || x==710)) begin
                dg=bank_gen[display_bank]; expected_row=(y/2)-24;
                // Mixed rails both follow the preceding SHR row, all text normal.
                if(!MIXED && hist.paired_lock) begin
                    if(sample!==(x==10?left_expected[dg][expected_row]:expected[dg][expected_row]))
                        $fatal(1,"paired edge gen %d row %d x %d got %d want %d",dg,expected_row,x,sample,(x==10?left_expected[dg][expected_row]:expected[dg][expected_row]));
                end else if(MIXED && expected_row>=61 && expected_row<132) begin
                    if(sample!==left_expected[dg][expected_row]) $fatal(1,"mixed rails gen %d row %d got %d want %d",dg,expected_row,sample,left_expected[dg][expected_row]);
                end
            end
        end
    end
endmodule
