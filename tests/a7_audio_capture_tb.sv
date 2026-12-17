`timescale 1ns/1ps
module a7_audio_capture_tb;
    reg pixel_clk=0, logic_clk=0, rst_n=0;
    always #10 pixel_clk=~pixel_clk;
    always #5 logic_clk=~logic_clk;
    reg sample_valid=0;
    reg [15:0] l=0,r=0;
    reg wr=0,rd=0;
    reg [23:0] wa=0,ra=0;
    reg [7:0] wd=0;
    wire valid;wire [7:0] data;
    mcu_audio_capture dut(pixel_clk,logic_clk,rst_n,sample_valid,l,r,wr,wa,wd,rd,ra,valid,data);
    reg [7:0] status [0:9];
    reg [7:0] got;
    integer i,j,k;
    reg [15:0] expect_crc;
    reg [31:0] sample_pair;
    task write_reg(input [23:0] a,input [7:0] v);
        begin
            @(negedge logic_clk);wa=a;wd=v;wr=1;
            @(negedge logic_clk);wr=0;
        end
    endtask
    task read_reg(input [23:0] a,output reg [7:0] v);
        begin
            @(negedge logic_clk);ra=a;rd=1;
            @(posedge logic_clk);#1;
            if(!valid)$fatal(1,"read valid missing");
            v=data;
            @(negedge logic_clk);rd=0;
        end
    endtask
    task snap;
        integer n;
        begin
            for(n=0;n<10;n=n+1)read_reg(24'h900000+n,status[n]);
            if({status[0],status[1],status[2],status[9]}!==32'h41430104)
                $fatal(1,"bad signature");
        end
    endtask
    task sample(input integer n);
        begin
            @(negedge pixel_clk);l=16'h1000+n;r=16'h8000-n;sample_valid=1;
            @(negedge pixel_clk);sample_valid=0;
            repeat(3)@(negedge pixel_clk);
        end
    endtask
    function automatic [15:0] crc_byte(input [15:0] old,input [7:0] v);
        integer b;reg [15:0] c;
        begin
            c=old^{v,8'b0};
            for(b=0;b<8;b=b+1)c=c[15]?((c<<1)^16'h1021):(c<<1);
            crc_byte=c;
        end
    endfunction
    initial begin
        repeat(5)@(negedge logic_clk);rst_n=1;
        snap();if(status[3]!==0||status[8]!==0)$fatal(1,"not idle");
        // No captures while disabled.
        sample(9000);snap();if(status[8]!==0)$fatal(1,"idle capture");
        write_reg(24'h900000,1);repeat(8)@(negedge pixel_clk);
        for(i=0;i<255;i=i+1)sample(i);
        snap();if(status[8]!==0)$fatal(1,"partial published");
        sample(255);repeat(6)@(negedge logic_clk);
        // Queue three more blocks without touching the first bank.
        for(i=256;i<1024;i=i+1)sample(i);
        for(i=0;i<20;i=i+1)sample(7000+i);
        snap();
        if(status[8]!==4 || {status[5],status[4]}!==16'd20)
            $fatal(1,"full/drop mismatch depth=%d drop=%d",status[8],{status[5],status[4]});
        for(k=0;k<4;k=k+1)begin
            snap();
            if(status[8]!==4-k)$fatal(1,"wrong depth");
            expect_crc=16'hffff;
            for(i=0;i<256;i=i+1)begin
                sample_pair={16'(16'h8000-(k*256+i)),16'(16'h1000+(k*256+i))};
                for(j=0;j<4;j=j+1)begin
                    read_reg(24'h901000+i*4+j,got);
                    if(got!==sample_pair[j*8+:8])
                        $fatal(1,"PCM bank=%d frame=%d byte=%d expected=%h got=%h",k,i,j,sample_pair[j*8+:8],got);
                    expect_crc=crc_byte(expect_crc,got);
                end
            end
            if({status[7],status[6]}!==expect_crc)$fatal(1,"CRC mismatch");
            // Repeat first byte before POP proves non-destructive portal.
            read_reg(24'h901000,got);if(got!==8'h00)$fatal(1,"destructive read");
            write_reg(24'h900001,8'ha5);
        end
        snap();if(status[8]!==0)$fatal(1,"queue not drained");
        for(i=0;i<100;i=i+1)sample(8000+i);
        write_reg(24'h900000,0);repeat(8)@(negedge pixel_clk);
        snap();if(status[3]!==0||status[8]!==0)$fatal(1,"stop/partial discard");
        write_reg(24'h900000,1);repeat(8)@(negedge pixel_clk);
        for(i=0;i<256;i=i+1)sample(i);
        snap();if(status[8]!==1)$fatal(1,"restart broken");
        read_reg(24'h901000,got);if(got!==0)$fatal(1,"restart first frame");
        $display("PASS A7 capture: endian, immutable banks, CRC16, full/drop, POP and stop/restart");
        $finish;
    end
endmodule
