`timescale 1ns/1ps
module tb_phasor_slot_trace;
    logic clk=0;
    always #5 clk=~clk;
    logic sample_tick=0;
    logic rst_n=0, apple_reset_n=1, event_valid=0, reg_wr=0;
    logic [16:0] event_data=0;
    logic [4:0] wr_addr=0, rd_addr=0;
    logic [7:0] wr_data=0;
    wire [7:0] rd_data;
    phasor_slot_trace dut(
        .sample_tick_i(sample_tick),
        .clk_i(clk), .rst_n_i(rst_n), .apple_reset_n_i(apple_reset_n),
        .event_i(event_valid), .event_data_i(event_data),
        .reg_wr_i(reg_wr), .wr_addr_i(wr_addr), .wr_data_i(wr_data),
        .rd_addr_i(rd_addr), .rd_data_o(rd_data)
    );
    task automatic wr(input [4:0] address, input [7:0] value);
        @(negedge clk);
        reg_wr=1; wr_addr=address; wr_data=value;
        @(negedge clk);
        reg_wr=0;
    endtask
    task automatic ev(input [16:0] value);
        @(negedge clk);
        event_valid=1; event_data=value;
        @(negedge clk);
        event_valid=0;
    endtask
    task automatic check(input [4:0] address, input [7:0] expected);
        rd_addr=address; #1;
        if (rd_data!==expected)
            $fatal(1,"address %0d got %h expected %h",address,rd_data,expected);
    endtask
    task automatic record_at(input [8:0] index, output [31:0] word);
        wr(8,index[7:0]); wr(9,{7'd0,index[8]});
        repeat (2) @(negedge clk);
        for(integer j=0;j<4;j=j+1)begin
            rd_addr=5'd16+5'(j); #1; word[8*j+:8]=rd_data;
        end
    endtask
    logic [31:0] word0, word1;
    initial begin
        repeat (2) @(negedge clk); rst_n=1;
        check(0,8'h50); check(1,8'h53); check(2,8'h54); check(3,8'h31); check(7,8'h88);
        ev(17'h1CD00); check(5,0); // no unarmed data
        wr(4,8'hA8); check(4,1);
        repeat (20) @(negedge clk); // timestamp starts with first event
        ev(17'h1CD00);
        repeat (40) @(negedge clk); // elapsed FPGA cycles are not sample ticks
        sample_tick=1; repeat (32) @(negedge clk); sample_tick=0;
        ev(17'h0110F);
        check(5,2); check(16,0); // no read while armed
        wr(4,8'h5A); check(4,16);
        record_at(0,word0); record_at(1,word1);
        if(word0!==32'h0003CD00 || word1[16:0]!==17'h0110F ||
            word1[31:17] != 16) $fatal(1,"record mismatch %h %h",word0,word1);
        // A3.3 only MCU bounds-checks within the physical 256-word range.
        wr(4,8'hA8); wr(4,8'h5A); check(5,0); record_at(0,word1);
        if(word1!==0) $fatal(1,"stale record");
        wr(4,8'hA8); ev(17'h1CD00);
        @(negedge clk); apple_reset_n=0;
        repeat(2) @(negedge clk); check(4,8'h14);
        apple_reset_n=1;
        wr(4,8'hA8);
        for(integer j=0;j<256;j=j+1) ev(17'h01000 | 17'(j));
        check(4,8'h12); check(5,0); check(6,1);
        record_at(255,word1);
        if(word1[16:0]!==17'h010FF) $fatal(1,"last record wrong %h",word1);
        record_at(256,word1); if(word1!==0) $fatal(1,"high index alias");
        wr(4,8'hA8); ev(17'h1CD00);
        sample_tick=1; repeat (262135) @(negedge clk); sample_tick=0;
        check(4,8'h11); // last state before wrap
        ev(17'h01042);
        sample_tick=1; repeat (2) @(negedge clk); sample_tick=0;
        check(4,8'h18);
        record_at(1,word1);
        if(word1[31:17]!==15'h4000) $fatal(1,"last timestamp state wrong");
        $display("PASS PST1 recorder: arm/freeze, timestamps, invalid reset, bounds, full, timeout");
        $finish;
    end
endmodule
