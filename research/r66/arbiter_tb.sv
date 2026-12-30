`timescale 1ns/1ps
module arbiter_tb;
    reg fast=0,reset=1;
    integer phase;
    initial begin
        if(!$value$plusargs("phase=%d",phase)) phase=0;
        #(phase);
        forever #5 fast=~fast;
    end
    wire init,avail[6:0],ready[6:0];
    wire [31:0] data[6:0],q[6:0];
    wire [20:0] addr[6:0];
    wire [3:0] be[6:0];
    wire [31:0] dq;
    reg clk=0,wr_req=0,rd_req=0;
    always #10 clk=~clk;
    wire rst_n=!reset;
    wire wr[6:0],rd[6:0],burst[6:0];
    wire ack[1:0],open_port[1:0];
    mem_port_cdc cdc0(.clk_client(clk),.clk_sdram(fast),.rst_n(rst_n),
        .client_addr(21'd0),.client_data(32'd0),.client_byte_en(4'hf),
        .client_wr(1'b0),.client_rd(rd_req),
        .client_burst(1'b1),.client_available(open_port[0]),.client_ready(ack[0]),
        .sdram_addr(addr[0]),.sdram_data(data[0]),.sdram_byte_en(be[0]),
        .sdram_wr(wr[0]),.sdram_rd(rd[0]),.sdram_burst(burst[0]),
        .sdram_available(avail[0]),.sdram_ready(ready[0]),.sdram_q(q[0]));
    mem_port_cdc cdc1(.clk_client(clk),.clk_sdram(fast),.rst_n(rst_n),
        .client_addr(21'd0),.client_data(32'd0),.client_byte_en(4'hf),
        .client_wr(wr_req),.client_rd(1'b0),
        .client_burst(1'b0),.client_available(open_port[1]),.client_ready(ack[1]),
        .sdram_addr(addr[1]),.sdram_data(data[1]),.sdram_byte_en(be[1]),
        .sdram_wr(wr[1]),.sdram_rd(rd[1]),.sdram_burst(burst[1]),
        .sdram_available(avail[1]),.sdram_ready(ready[1]),.sdram_q(q[1]));
    for(genvar p=2;p<7;p=p+1) begin : unused
        assign wr[p]=0;
        assign rd[p]=0;
        assign burst[p]=0;
        assign addr[p]=0;
        assign be[p]=0;
        assign data[p]=0;
    end
    sdram #(.CLOCK_SPEED_MHZ(108),.NUM_PORTS(7),.PORT_ADDR_WIDTH(21),
        .PORT_OUTPUT_WIDTH(32),.CAS_LATENCY(2),.SETTING_REFRESH_TIMER_NANO_SEC(15000),
        .SETTING_T_WR_MIN_WRITE_AUTO_PRECHARGE_RECOVERY_NANO_SEC(16),
        .SETTING_USE_FAST_INPUT_REGISTER(1),.BURST_LENGTH(2),.READ_BURST_LENGTH(8),
        .PORT_BURST_LENGTH(1),.DATA_WIDTH(32),.ROW_WIDTH(11),.COL_WIDTH(8),
        .PRECHARGE_BIT(10),.DQM_WIDTH(4)) dut(.clk(fast),.sdram_clk(fast),.reset(reset),
        .init_complete(init),.port_addr(addr),.port_data(data),.port_byte_en(be),.port_q(q),
        .port_wr(wr),.port_rd(rd),.port_burst(burst),.port_available(avail),.port_ready(ready),.SDRAM_DQ(dq));
    reg track_i=1,wr_drop_w=0,fb_we_r=0;
    reg [3:0] border_index_i=2;
    reg [8:0] fifo_wr_ptr_r=0,last_fetched_line_r=0;
    reg [9:0] wr_y_r=0;
    reg [10:0] wr_width_r=560,wr_x_r=0,fetch_word_r=0;
    reg pad_text=0,frame_pending_r=0,frame_start_w=0;
    reg pair_we_o;
    reg [7:0] pair_row_o,pair_data_o;
    reg [17:0] fetched_pair_o;
    wire lb_wr_w=ack[0],write_ack=ack[1];
    `include "observer.svh"
    integer i,j,k,wt,rt,errors=0,trials=0;
    always @(posedge fast) begin
        if(ready[0] && rt<0) rt=$time;
        if(ready[1]) wt=$time;
    end
    always @(posedge clk) if(lb_wr_w) fetch_word_r<=fetch_word_r+1'b1;
    initial begin
        repeat(4) @(negedge clk);reset=0;
        wait(init);
        for(j=0;j<=6;j=j+1) begin
            for(i=0;i<300;i=i+1) begin
                // Seed one edge ticket. Vary idle time to cross refresh.
                repeat(1+i%11) @(negedge clk);
                wt=-1;rt=-1;
                wr_y_r=i%192;
                last_fetched_line_r=wr_y_r;
                fetch_word_r=i%2 ? 278:0;
                if(i%2) newest_left_y=wr_y_r;
                wr_x_r=0;fb_we_r=1;
                @(negedge clk);wr_x_r=i%2 ? 559:1;
                @(negedge clk);fb_we_r=0;
                while(!open_port[1]) @(negedge clk);
                for(k=0;k<28;k=k+1) begin
                    wr_req=k==0;
                    rd_req=k==j;
                    @(negedge clk);
                end
                if(wt<0 || rt<0 || completed!==fifo_wr_ptr_r+9'd1)
                    $fatal(1,"lost response");
                if((i%2 ? fetched_pair_o[4] : first_override[4]) !== (wt<rt))
                    $fatal(1,"reordered observer row=%d delay=%d wr=%d rd=%d",i,j,wt,rt);
                if(j>0 && rt<wt) errors=errors+1;
                trials=trials+1;
                fifo_wr_ptr_r=fifo_wr_ptr_r+1'b1;
            end
        end
        if(!phase && !errors) $fatal(1,"no overtakes exercised");
        $display("PASS phase=%0d pairs=%0d issue-order errors=%0d response-order errors=0",phase,trials,errors);
        $finish;
    end
endmodule
