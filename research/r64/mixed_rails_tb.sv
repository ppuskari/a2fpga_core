`timescale 1ns/1ps
module mixed_rails_tb;
    reg clk=0,pix=0,rst_n=0,hsync=0,vsync=0,live_shr=0;
    reg [8:0] line=238;
    reg [3:0] color=0,text_fg=1,text_bg=0;
    reg [9:0] x=0,y=500;
    wire replay,foreground,locked;
    wire [3:0] sample;
    gs_border_history #(.LOCK_LEGACY_FB(1)) dut (.clk(clk),.pix(pix),.rst_n(rst_n),
        .hsync(hsync),.vsync(vsync),.line(line),.color(color),.shr(1'b1),.legacy(1'b1),.live_shr(live_shr),
        .text_fg(text_fg),.text_bg(text_bg),.x(x),.y(y),.replay(replay),.foreground(foreground),.sample(sample),
        .fb_complete_i(1'b1),.fb_mixed_i(1'b1),.display_locked_o(locked));
    always #5 clk=~clk;
    always #10 pix=~pix;
    integer fd,n,h,value,kind,next_line,i,j,last,native_row;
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
        if(!locked || !dut.display_mixed || dut.display_right_advance || dut.display_bg_shift || !dut.display_mixed_clean)
            $fatal(1,"mixed qualification");
        for(j=850;j<858;j=j+1) begin @(negedge pix);x=j;y=524;end
        for(i=0;i<480;i=i+1) begin
            native_row=(i/2+238)%262;
            for(j=0;j<858;j=j+1) begin
                @(negedge pix);x=j;y=i;#1;
                if(j==10 || j==710) begin
                    if(!replay || sample!==expected[(native_row>60 && native_row<132)?native_row-1:native_row])
                        $fatal(1,"mixed color row %d x %d actual %d expected %d",native_row,j,sample,expected[(native_row>60 && native_row<132)?native_row-1:native_row]);
                end
                if(i>=48 && i<432 && (j==39 || j==78 || j==79 || j==638 || j==639 || j==678))
                    if(foreground!==((native_row<60 || native_row>=132) && (j<79 || j>=639)))
                        $fatal(1,"mask row %d x %d",native_row,j);
            end
        end
        $display("PASS actual TLP writes, both SHR rails delayed one line, all text/top/bottom and masks unchanged");$finish;
    end
endmodule
