`timescale 1ns/1ps
module video_doc_diag_tb;
    reg clk=0;
    always #5 clk=~clk;
    reg rst_n=0, frame=0, chunk_miss=0, ar=0, ad=0, dr=0, dd=0, avail=1;
    reg [4:0] fault=0, mode=5'b10101;
    reg wr=0, rd=0;
    reg [23:0] wa=0, ra=0;
    reg [7:0] wd=0;
    wire valid;
    wire [7:0] data;
    reg [7:0] b[0:39];
    integer k;
    video_doc_diag dut(.clk(clk),.rst_n(rst_n),.frame_i(frame),.fb_fault_i(fault),
        .apple_chunk_miss_i(chunk_miss),.apple_req_i(ar),.apple_ready_i(ad),
        .doc_req_i(dr),.doc_ready_i(dd),.doc_available_i(avail),.mode_i(mode),
        .spi_wr_i(wr),.spi_rd_i(rd),.spi_wr_addr_i(wa),.spi_rd_addr_i(ra),
        .spi_wr_data_i(wd),.spi_rd_valid_o(valid),.spi_rd_data_o(data));
    task step; begin @(posedge clk); #1; @(negedge clk); end endtask
    task snap(input integer inject); begin
        for(k=0;k<40;k=k+1) begin
            ra=24'ha00000+k; rd=1;
            // Live errors arriving during a bytewise read cannot tear snapshot.
            fault=(inject && k>0)?5'b00010:5'b0;
            @(posedge clk); #1;
            if (!valid) $fatal(1,"snapshot missing ready");
            b[k]=data;
            @(negedge clk);
        end
        fault=0; rd=0; step;
        if ({b[0],b[1],b[2]} !== 24'h564401) $fatal(1,"bad signature");
    end endtask
    function automatic [15:0] u16(input integer i); u16={b[i+1],b[i]}; endfunction
    function automatic [31:0] u32(input integer i); u32={b[i+3],b[i+2],b[i+1],b[i]}; endfunction
    initial begin
        step; rst_n=1;
        // All faults except RDDROP; inject RDDROP during snapshot read.
        frame=1; fault=5'b11101; chunk_miss=1; dr=1; ar=1; avail=0;
        step;
        frame=0; fault=0; chunk_miss=0; ar=0; avail=1;
        step; dr=0;
        repeat(15) step;
        dd=1; ad=1; step;
        step; dd=0; ad=0;
        snap(1);
        if (u16(4)!=1 || u16(6)!=1 || u16(8)!=0 || u16(10)!=1 ||
            u16(12)!=1 || u16(14)!=1 || u16(32)!=1) $fatal(1,"fault latches/snapshot");
        if (u32(16)!=1 || u32(20)!=1 || u16(26)!=1 ||
            u16(28)!=1 || u16(30)!=1 || u16(38)!=1 || u16(36)!=0)
            $fatal(1,"ownership/activity latches");
        if (u16(24)!=8 || u16(34)!=8 || b[3][4:0]!=mode || !b[3][7])
            $fatal(1,"latency bucket/micro marker");
        snap(0);
        if (u16(8)!=1) $fatal(1,"live fault missing");
        wa=24'ha00000; wd=8'ha5; wr=1; step; wr=0;
        snap(0);
        for(k=4;k<40;k=k+1) if (b[k]!=0) $fatal(1,"clear byte %0d",k);
        fault=5'b00010; repeat(260) step; fault=0;
        snap(0);
        if (u16(8)!=1) $fatal(1,"sticky fault did not saturate at 1");
        ar=1; dr=1; step; ar=0; dr=0;
        repeat(4100) step;
        snap(0);
        if (u16(24)!=4095 || u16(34)!=4095 || b[3][6:5]!=2'b11)
            $fatal(1,"long age bucket/pending");
        wr=1; step; wr=0; step;
        snap(0);
        if (u16(24)!=4095 || u16(34)!=4095 || b[3][6:5]!=2'b11)
            $fatal(1,"clear must retain in-flight ownership");
        dd=1; ad=1; step; dd=0; ad=0;
        snap(0);
        if (u16(24)!=4095 || u16(34)!=4095 || b[3][6:5]!=0)
            $fatal(1,"history/pending completion");
        $display("PASS VDIAG MICRO sticky faults, atomic snapshot, ownership, age buckets and clear");
        $finish;
    end
endmodule
