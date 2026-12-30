`timescale 1ns/1ps
// Replay unmodified GS Squared C034/C022 trace events through the real
// R66/R69 history classifier. Negative tests perturb only the input.
module qualify_tb;
    reg clk=0,pix=0,rst_n=0,hsync=0,vsync=0;
    always #5 clk=~clk;
    always #10 pix=~pix;
    reg [8:0] line=0;
    reg [3:0] color=0,text_fg=15,text_bg=0;
    reg shr=1,legacy=1,live_shr=0,track_i=1;
    wire replay,foreground,late_text_o;
    wire [3:0] sample;
    wire [9:0] x=0,y=480;
    wire pair_we_i=0;
    wire [7:0] pair_row_i=0,pair_data_i=0;
    wire [17:0] fetched_pair_i=0;
    gs_border_history hist(.*);
    integer fd,en,et,eb,ev,n,t,mode=0,checks=0;
    reg launched=0;
    // Same native-vsync latch as top (normal mixed/overlay guards held).
    always @(posedge clk) if(!rst_n) launched<=0; else if(vsync) launched<=late_text_o;
    initial begin
        if(!$value$plusargs("mode=%d",mode)) mode=0;
        if(mode==3) track_i=0;
        fd=$fopen("events","r");
        if($fscanf(fd,"%d %d %d %d",en,et,eb,ev)!=4) $fatal(1,"events");
        repeat(6) @(negedge clk); rst_n=1;
        for(n=0;n<262*4;n=n+1) begin
            line=n%262; hsync=1; vsync=line==0;
            live_shr=mode==4 && line==80;
            @(negedge clk); hsync=0; vsync=0;
            if(line==0 && n>=524) begin
                checks=checks+1;
                $display("mode=%0d frame=%0d ready=%b launch=%b",mode,n/262,late_text_o,launched);
                if(launched !== (mode==0)) $fatal(1,"qualification");
            end
            for(t=0;t<3439;t=t+1) begin
                if(en==n && (mode==1 && !eb ? 1500 : mode==2 && eb ? 200 : et)==t) begin
                    if(eb) color=ev; else {text_fg,text_bg}=ev;
                    if($fscanf(fd,"%d %d %d %d",en,et,eb,ev)!=4) en=-1;
                end
                @(negedge clk);
            end
        end
        if(checks!=2) $fatal(1,"coverage");
        $display("PASS qualifier mode=%0d checks=%0d",mode,checks);
        $finish;
    end
endmodule
