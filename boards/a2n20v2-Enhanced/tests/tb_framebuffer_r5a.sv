`timescale 1ns/1ps
module tb_framebuffer_r5a;
  reg clk=0, clk_pixel=0, rst_n=0;
  always #5 clk=~clk;
  always #10 clk_pixel=~clk_pixel;
  reg [9:0] cy=0;
  mem_port_if #(.PORT_ADDR_WIDTH(21),.DATA_WIDTH(32),.DQM_WIDTH(4),.PORT_OUTPUT_WIDTH(32)) wr();
  mem_port_if #(.PORT_ADDR_WIDTH(21),.DATA_WIDTH(32),.DQM_WIDTH(4),.PORT_OUTPUT_WIDTH(32)) rd();
  assign wr.available=1; assign wr.ready=0; assign wr.q=0;
  assign rd.available=1;
  sdram_framebuffer dut(.clk(clk),.clk_pixel(clk_pixel),.rst_n(rst_n),
    .fb_vsync(1'b0),.fb_we(1'b0),.fb_data(18'd0),.fb_width(11'd8),.fb_height(10'd192),
    .fb_write_port(wr),.fb_read_port(rd),.hdmi_cx(11'd0),.hdmi_cy(cy),
    .border_color(18'd0),.scanline_en(1'b0),.sleep_i(1'b0));
  integer requests=0, drain_waits=0;
  always @(posedge clk) if(rst_n && dut.fetch_state_r==0 && !dut.px_empty) begin
    if(dut.fetch_start_pulse_w) $fatal(1,"new line started before old pixels drained");
    drain_waits=drain_waits+1;
  end
  always @(posedge clk) if(rst_n && rd.rd) requests=requests+1;
  task automatic request(input [20:0] address);
    begin
      do @(negedge clk); while(!rd.rd);
      if(rd.addr!==address || !rd.burst) $fatal(1,"request expected %d got %d burst %b",address,rd.addr,rd.burst);
      @(negedge clk);
    end
  endtask
  task automatic reply_pair(input [31:0] word0,word1);
    begin
      rd.q=word0;rd.ready=1;
      @(negedge clk);rd.q=word1;
      @(negedge clk);rd.ready=0;
    end
  endtask
  task automatic check_bank(input integer bank);
    integer x;
    begin
      for(x=0;x<8;x=x+1)
        if(dut.line_buf[bank*1024+x] !== (x%2==0?18'h3f000:18'h00fc0))
          $fatal(1,"line buffer bank %d pixel %d mismatch %h",bank,x,dut.line_buf[bank*1024+x]);
    end
  endtask
  initial begin
    rd.ready=0;rd.q=0;
    repeat(5) @(negedge clk);rst_n=1;
    repeat(5) @(negedge clk);
    cy=40; // prefetch row zero, border begins at 48
    request(0);
    cy=48; // next row becomes eligible before row zero is drained
    repeat(12) @(negedge clk);
    reply_pair(32'h07e0f800,32'h07e0f800);
    request(2);reply_pair(32'h07e0f800,32'h07e0f800);
    request(4);check_bank(0);
    cy=56; // raster jumped to source line 4; next fetch must be line 5
    repeat(12) @(negedge clk);
    reply_pair(32'h07e0f800,32'h07e0f800);
    request(6);reply_pair(32'h07e0f800,32'h07e0f800);
    request(20);check_bank(1);
    if(drain_waits==0 || requests!=5) $fatal(1,"insufficient exercise waits=%d requests=%d",drain_waits,requests);
    $display("PASS R5a drained prior line, retained pixels, rebased skipped line; waits=%d requests=%d",drain_waits,requests);
    $finish;
  end
  initial begin #100000; $fatal(1,"timeout");end
endmodule
