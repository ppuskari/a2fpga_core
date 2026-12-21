module gs_border_tb;
    reg clk=0,pix=0,rst_n=0,hs=0,vs=0,shr=1;
    reg [8:0] line=0;
    reg [9:0] x=0,y=0;
    reg [3:0] color=0;
    wire replay;
    wire [3:0] sample;
    always #5 clk=~clk;
    always #11 pix=~pix;
    gs_border_history dut(clk,pix,rst_n,hs,vs,line,color,shr,x,y,replay,sample);
    task pulse(input integer n);
        begin
            @(negedge clk); line=n; hs=1; vs=(n==0);
            @(negedge clk); hs=0; vs=0;
        end
    endtask
    task frame(input integer id,input integer skip);
        integer i,j;
        begin
            for(i=0;i<262;i=i+1) if(i!=skip) begin
                pulse(i);
                repeat(1200) @(negedge clk);
                for(j=0;j<23;j=j+1) begin
                    color=id+i+j;
                    repeat(96) @(negedge clk);
                end
            end
            pulse(0);
            repeat(5) @(negedge pix);
        end
    endtask
    task latch;
        begin
            @(negedge pix);x=0;y=480;
            @(negedge pix);y=0;
        end
    endtask
    task verify(input integer id);
        integer i,j;
        reg [3:0] expected;
        begin
            for(i=0;i<=479;i=i+1) begin
                @(negedge pix);x=857;y=(i==0)?524:i-1;
                for(j=0;j<=720;j=j+1) begin
                    @(negedge pix);x=j;y=i;#1;
                    if(i<40) expected=id+242+i/2+11;
                    else if(i<440) expected=id+i/2-20+(j>=680 ? 22 : 0);
                    else expected=id+(i/2)-20+(j/32);
                    if(replay !== ((i<40 || i>=440 || j<40 || j>=680) && j<720)) $fatal(1,"bounds x=%d y=%d valid=%d expected=%d",j,i,dut.valid,dut.expected);
                    if(replay && sample!==expected)
                        $fatal(1,"x=%d y=%d got %d expected %d",j,i,sample,expected);
                end
            end
        end
    endtask
    initial begin
        #60;rst_n=1;pulse(0);
        frame(1,208);latch();y=440;#1;if(replay) $fatal(1,"partial");
        frame(1,95);latch();if(replay) $fatal(1,"partial side");
        frame(1,250);latch();if(replay) $fatal(1,"partial top");
        frame(2,-1);frame(3,-1);latch();verify(2);
        frame(4,-1);verify(2);latch();verify(4);
        frame(5,-1);latch();verify(5);
        frame(6,-1);latch();verify(6);
        shr=0;frame(7,-1);latch();verify(6);
        rst_n=0;#30;x=0;y=440;#1;if(replay) $fatal(1,"reset");
        $display("PASS four edges, 6 sweeps, incomplete frame, stalled consumer, bank wrap, SHR gate, reset");
        $finish;
    end
endmodule
