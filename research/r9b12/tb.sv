`timescale 1ns/1ps
module tb;
    bit clk=0, fast=0, rst_n=0;
    integer phase=0, sent=0, seen=0;
    mem_port_if #(21,32,4,32) cli(), ram();
    mem_port_cdc dut(.clk_client(clk),.clk_sdram(fast),.rst_n,
                     .client(cli),.sdram(ram));
    always #5 fast = ~fast;
    initial begin
        void'($value$plusargs("phase=%d",phase));
        if (phase>0) #(phase);
        forever #10 clk = ~clk;
    end
    always @(negedge clk) if (rst_n && cli.ready) begin
        if (cli.q !== seen || seen >= sent) $fatal(1,"wrong beat %d data %h",seen,cli.q);
        seen = seen+1;
    end
    initial begin
        cli.addr=0; cli.data=0; cli.byte_en=0; cli.wr=0; cli.rd=0; cli.burst=0;
        ram.ready=0; ram.q=0; ram.available=1;
        repeat(6) @(negedge fast);
        rst_n=1;
        for (int i=0;i<8192;i++) begin
            @(negedge fast);
            ram.ready=(i%8==0 || (i%8==1 && i%16==1));
            if (ram.ready) begin ram.q=sent; sent=sent+1; end
        end
        @(negedge fast); ram.ready=0;
        repeat(16) @(posedge clk);
        if (sent!=1536 || seen!=sent) $fatal(1,"missing beats %d/%d",seen,sent);
        $display("PASS phase %d beats %d",phase,seen);
        $finish;
    end
endmodule
