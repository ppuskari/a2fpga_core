// Trace-derived test: two directions, both HDMI copies, active right only.
module paired_tb #(parameter ADVANCE=1, parameter MODE=0);
    reg clk=0,pix=0,rst_n=0,hsync=0,vsync=0;
    reg shr=1,live_shr=0,legacy=1;
    reg [8:0] line=0;
    reg [3:0] color=0,text_fg=15,text_bg=0;
    reg [9:0] x=0,y=500;
    wire replay,foreground;
    wire [3:0] sample;
    gs_border_history #(.LOCK_LEGACY_FB(1)) dut(.fb_complete_i(1'b1), .fb_mixed_i(MODE==1), .capture_bank_o(), .display_bank_o(), .capture_write_o(), .display_locked_o(), .display_mixed_o(), .*);
    always #5 clk=~clk;
    always #10 pix=~pix;
    integer rows[0:3],bh[0:3],th[0:3],bc[0:3],tc[0:3];
    integer fp,i,j,n,k,delay,expected_left,expected_right,rr,shift,qual;
    reg [3:0] c;
    reg [1023:0] trace;
    task automatic line_start(input integer nr);
        @(negedge clk); line=nr; hsync=1; vsync=(nr==0);
        @(negedge clk); hsync=0;vsync=0;
    endtask
    function automatic integer band(input integer a);
        integer b;
        begin
            band=0;
            for(b=0;b<4;b=b+1)
                if(a>=rows[b]) band=bc[b];
        end
    endfunction
    task automatic capture_line(input integer nr);
        integer q,u,v;
        begin
            line_start(nr);
            if(MODE==1 && nr==90) live_shr=1;
            if(MODE==1 && nr==91) live_shr=0;
            q=-1;
            for(u=0;u<4;u=u+1) if(nr==rows[u]) q=u;
            if(q<0) repeat(3440) @(negedge clk);
            else begin
                // +1 slow slot models the completion of the sampled I/O bus cycle.
                v=(bh[q]+1)*53;
                repeat(v) @(negedge clk);
                color=bc[q];
                repeat((th[q]+1)*53-v) @(negedge clk);
                if(MODE!=2) begin
                    text_fg=tc[q]>>4; text_bg=tc[q]&15;
                end
                repeat(3440-(th[q]+1)*53) @(negedge clk);
            end
        end
    endtask
    initial begin
        if(!$value$plusargs("trace=%s",trace)) $fatal(1,"trace required");
        fp=$fopen(trace,"r");
        if(!fp) $fatal(1,"trace file missing");
        for(i=0;i<4;i=i+1)
            if($fscanf(fp,"%d %d %d %d %d\n",rows[i],bh[i],th[i],bc[i],tc[i])!=5)
                $fatal(1,"trace parsing");
        $fclose(fp);
        if(MODE==3) begin legacy=0;live_shr=1; end
        qual=ADVANCE && MODE==0;
        shift=(MODE!=2 && MODE!=3 && (tc[0] & 15)==bc[0]) ? 3 : 0;
        repeat(5) @(negedge clk);rst_n=1;
        repeat(5) @(negedge clk);
        n=legacy ? 238 : 242;
        for(i=n;i<262;i=i+1) capture_line(i);
        for(i=0;i<n;i=i+1) capture_line(i);
        line_start(n);
        repeat(12) @(negedge pix);
        x=0;y=480;
        repeat(5) @(negedge pix);
        if(!dut.valid) $fatal(1,"no complete history");
        if(dut.display_bg_shift!==(shift!=0)) $fatal(1,"BG regression");
`ifdef R63
        if(dut.display_right_advance!==qual[0]) $fatal(1,"wrong qualification %d",dut.display_right_advance);
`endif
        // Full replay. Check both copies, both edges, including complete top/bottom.
        for(j=850;j<858;j=j+1) begin @(negedge pix);x=j;y=524;end
        for(i=0;i<480;i=i+1) begin
            rr=i/2-(legacy?24:20)-(qual?0:shift);
            expected_left=band(rr-(qual && i/2>=24 && i/2<216));
            expected_right=band(rr);
            for(j=0;j<858;j=j+1) begin
                @(negedge pix);x=j;y=i;#1;
                if(j==10 && (!replay || sample!==expected_left[3:0]))
                    $fatal(1,"left row=%d actual=%d expected=%d",i,sample,expected_left);
                if(j==710 && (!replay || sample!==expected_right[3:0]))
                    $fatal(1,"right row=%d actual=%d expected=%d",i,sample,expected_right);
            end
        end
        $display("PASS trace=%s mode=%d advance=%d left/right both HDMI copies",trace,MODE,qual);
        $finish;
    end
endmodule
