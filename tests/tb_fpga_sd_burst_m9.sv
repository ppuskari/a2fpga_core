`timescale 1ns/1ps
module tb_fpga_sd_burst_m9;
    reg clk=0; always #5 clk=~clk;
    reg rst_n=0,start_i=0,start_write_i=0,abort_i=0,cs_n_i=1,sd_busy_i=0;
    reg [7:0] sd_rx_data_i=8'hFF;
    wire sd_tx_start_o,active_o,complete_o,error_o;
    wire [7:0] sd_tx_data_o,rd_data_o;
    reg rd_req_i=0,wr_req_i=0;
    reg [8:0] rd_addr_i=0,wr_addr_i=0;
    reg [7:0] wr_data_i=0;
    wire rd_valid_o;
    fpga_sd_burst dut(.*);
    integer n=0,delay_count=0;
    reg [7:0] captured [0:513];
    function automatic [7:0] pattern(input integer i);
        pattern=(i*31+(i>>8))&255;
    endfunction
    always @(posedge clk) begin
        if(!rst_n) begin sd_busy_i<=0; n<=0; delay_count<=0; end
        else if(!sd_busy_i && sd_tx_start_o) begin
            if(n>513) $fatal(1,"too many bytes");
            captured[n]<=sd_tx_data_o; sd_rx_data_i<=pattern(n);
            n<=n+1; sd_busy_i<=1; delay_count<=2;
        end else if(sd_busy_i) begin
            if(delay_count==0) sd_busy_i<=0;
            else delay_count<=delay_count-1;
        end
    end
    task reset_engine;
        begin
            @(negedge clk); rst_n=0; cs_n_i=1;
            repeat(3) @(negedge clk); rst_n=1;
        end
    endtask
    task wait_complete;
        integer k;
        begin
            k=0;
            while(!complete_o && k<10000) begin @(negedge clk); k=k+1; end
            if(!complete_o || error_o || active_o) $fatal(1,"completion failure");
        end
    endtask
    integer i;
    initial begin
        reset_engine();
        for(i=0;i<512;i++) begin
            @(negedge clk); wr_req_i=1; wr_addr_i=i; wr_data_i=pattern(i);
        end
        @(negedge clk); wr_req_i=0;
        for(i=0;i<512;i++) begin
            @(negedge clk); rd_req_i=1; rd_addr_i=i;
            @(negedge clk);
            if(!rd_valid_o || rd_data_o!==pattern(i)) $fatal(1,"stage %d",i);
            rd_req_i=0;
        end
        @(negedge clk); cs_n_i=0; start_write_i=1;
        @(negedge clk); start_write_i=0;
        @(negedge clk); wr_req_i=1; wr_addr_i=9'd511; wr_data_i=0;
        @(negedge clk); wr_req_i=0;
        wait_complete();
        if(n!=514) $fatal(1,"TX count %d",n);
        for(i=0;i<512;i++) if(captured[i]!==pattern(i)) $fatal(1,"TX byte %d",i);
        if({captured[512],captured[513]}!==16'hb760) $fatal(1,"CRC");
        reset_engine();
        @(negedge clk); cs_n_i=0; start_i=1;
        @(negedge clk); start_i=0; wait_complete();
        if(n!=512) $fatal(1,"RX count %d",n);
        for(i=0;i<512;i++) begin
            if(captured[i]!==8'hFF) $fatal(1,"RX dummy");
            @(negedge clk); rd_req_i=1; rd_addr_i=i;
            @(negedge clk);
            if(!rd_valid_o || rd_data_o!==pattern(i)) $fatal(1,"RX byte %d",i);
            rd_req_i=0;
        end
        reset_engine();
        @(negedge clk); start_write_i=1;
        @(negedge clk); start_write_i=0;
        if(!complete_o || !error_o || active_o || n!=0) $fatal(1,"CS high reject");
        @(negedge clk); abort_i=1;
        @(negedge clk); abort_i=0;
        if(complete_o || error_o || active_o) $fatal(1,"abort clear");
        $display("M9 burst RX/TX staging CRC and reject PASS");
        $finish;
    end
    initial begin #2000000; $fatal(1,"test timeout"); end
endmodule
