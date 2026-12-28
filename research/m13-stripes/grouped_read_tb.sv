`timescale 1ns/1ps
module grouped_read_tb;
    reg clk=0, rst_n=0;
    reg [8:0] req=0;
    reg [79:0] data=0;
    wire [7:0] value;
    a2_grouped_read_mux dut(.*);
    always #5 clk=~clk;
    integer m,j,k;
    reg [7:0] want;
    initial begin
        repeat(2) @(negedge clk);
        rst_n=1;
        for(m=0;m<512;m=m+1) begin
            for(k=0;k<16;k=k+1) begin
                @(negedge clk);
                req=m;
                for(j=0;j<10;j=j+1) data[j*8 +: 8]=$random;
                want=data[79:72];
                for(j=8;j>=0;j=j-1) if(req[j]) want=data[j*8+:8];
                @(posedge clk); #1;
                if(value!==want) $fatal(1,"req=%h got=%h want=%h",req,value,want);
            end
        end
        $display("PASS 8192 grouped mux cases");
        $finish;
    end
endmodule
