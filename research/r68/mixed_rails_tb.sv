`timescale 1ns/1ps
module mixed_rails_tb;
    reg clk=0,pix=0,rst_n=0,hsync=0,vsync=0,live_shr=0;
    reg [8:0] line=238;
    reg [3:0] color=0,text_fg=1,text_bg=0;
    reg [9:0] x=0,y=500;
    wire replay,foreground;
    wire [3:0] sample;
    gs_border_history dut (.clk(clk),.pix(pix),.rst_n(rst_n),
        .hsync(hsync),.vsync(vsync),.line(line),.color(color),.shr(1'b1),.legacy(1'b1),.live_shr(live_shr),
        .text_fg(text_fg),.text_bg(text_bg),.x(x),.y(y),.replay(replay),.foreground(foreground),.sample(sample),
        .track_i(1'b0),.pair_we_i(1'b0),.pair_row_i(8'd0),.pair_data_i(8'd0),.fetched_pair_i(18'd0));
    wire base_replay,base_foreground;
    wire [3:0] base_sample;
    gs_border_history_r66 base (.clk(clk),.pix(pix),.rst_n(rst_n),
        .hsync(hsync),.vsync(vsync),.line(line),.color(color),.shr(1'b1),.legacy(1'b1),.live_shr(live_shr),
        .text_fg(text_fg),.text_bg(text_bg),.x(x),.y(y),.replay(base_replay),.foreground(base_foreground),.sample(base_sample),
        .track_i(1'b0),.pair_we_i(1'b0),.pair_row_i(8'd0),.pair_data_i(8'd0),.fetched_pair_i(18'd0));
    wire late_replay,late_foreground;
    wire [3:0] late_sample;
    gs_border_history_r67 late (.clk(clk),.pix(pix),.rst_n(rst_n),
        .hsync(hsync),.vsync(vsync),.line(line),.color(color),.shr(1'b1),.legacy(1'b1),.live_shr(live_shr),
        .text_fg(text_fg),.text_bg(text_bg),.x(x),.y(y),.replay(late_replay),.foreground(late_foreground),.sample(late_sample),
        .track_i(1'b0),.pair_we_i(1'b0),.pair_row_i(8'd0),.pair_data_i(8'd0),.fetched_pair_i(18'd0));
    always #5 clk=~clk;
    always #10 pix=~pix;
    integer fd,n,h,value,kind,next_line,i,j,last,native_row,want_row,changed=0;
    reg [3:0] expected[0:261];
    reg [1023:0] trace;
    task automatic capture_line(input integer nr);
        begin
            @(negedge clk);line=nr;hsync=1;vsync=nr==0;
            @(negedge clk);hsync=0;vsync=0;
            last=0;
            while(next_line==nr && !$feof(fd)) begin
                repeat(h*53-last) @(negedge clk);last=h*53;
                if(kind==0) color=value;
                else if(kind==1) begin text_fg=value>>4;text_bg=value&15;end
                else live_shr=value;
                if($fscanf(fd,"%d %d %d %d\n",next_line,h,kind,value)!=4) next_line=-1;
            end
            repeat(3440-last) @(negedge clk);expected[nr]=color;
        end
    endtask
    initial begin
        if(!$value$plusargs("trace=%s",trace)) $fatal(1,"missing trace");
        fd=$fopen(trace,"r"); if($fscanf(fd,"%d %d %d %d\n",next_line,h,kind,value)!=4) $fatal(1,"fixture");
        repeat(5) @(negedge clk);rst_n=1;
        for(n=238;n<262;n=n+1) capture_line(n);
        for(n=0;n<238;n=n+1) capture_line(n);
        @(negedge clk);line=238;hsync=1;
        @(negedge clk);hsync=0;repeat(12) @(negedge pix);x=0;y=480;
        repeat(5) @(negedge pix);
        if(!dut.valid || dut.display_pair || dut.display_bg_shift)
            $fatal(1,"mixed qualification");
        for(j=850;j<858;j=j+1) begin @(negedge pix);x=j;y=524;end
        for(i=0;i<480;i=i+1) begin
            native_row=(i/2+238)%262;
            for(j=0;j<858;j=j+1) begin
                @(negedge pix);x=j;y=i;#1;
                if(replay!==base_replay || foreground!==base_foreground ||
                   replay!==late_replay || foreground!==late_foreground)
                    $fatal(1,"mask changed row %d x %d",native_row,j);
                if(j<39 || (j>=679 && j<719)) begin
                    want_row=(native_row>60 && native_row<132 && !i[0]) ? native_row-1 : native_row;
                    if(!replay || sample!==expected[want_row])
                        $fatal(1,"mixed color row %d x %d actual %d expected %d",native_row,j,sample,expected[want_row]);
                    if(sample!==(i[0] ? base_sample : late_sample))
                        $fatal(1,"midpoint mismatch row %d copy %d x %d",native_row,i[0],j);
                    if(base_sample!==expected[native_row])
                        $fatal(1,"R66 oracle row %d x %d",native_row,j);
                    if(sample!==base_sample) changed=changed+1;
                end else if(j==719) begin
                    want_row=(native_row>60 && native_row<132 && !i[0]) ? native_row-1 : native_row;
                    if(!replay || sample!==expected[want_row])
                        $fatal(1,"last dot row %d",native_row);
                end else if(j==857 && i<479) begin
                    want_row=((i+1)/2+238)%262;
                    if(want_row>60 && want_row<132 && i[0]) want_row=want_row-1;
                    if(!replay || sample!==expected[want_row])
                        $fatal(1,"first dot of next row %d",want_row);
                end else if(replay && (native_row<60 || native_row>=132) && sample!==base_sample)
                    $fatal(1,"non-SHR replay changed row %d x %d",native_row,j);
                if(i>=48 && i<432 && (j==39 || j==78 || j==79 || j==638 || j==639 || j==678))
                    if(foreground!==((native_row<60 || native_row>=132) && (j<79 || j>=639)))
                        $fatal(1,"mask row %d x %d",native_row,j);
            end
        end
        if(changed!=316) $fatal(1,"unexpected changed rail pixel count %d",changed);
        $display("PASS actual TLP writes: both rails one HDMI row later, %0d changed exterior pixels; all masks and other replay unchanged",changed);$finish;
    end
endmodule
