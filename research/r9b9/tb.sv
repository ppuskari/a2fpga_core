`timescale 1ns/1ps
module tb;
bit fast=0,clk=0,px=0,rst_n=0,vs=0,we=0;
integer phase=5; integer data_skew=0,strobe_skew=0,addr_skew=-1; initial begin void'($value$plusargs("data_skew=%d",data_skew)); void'($value$plusargs("strobe_skew=%d",strobe_skew)); void'($value$plusargs("addr_skew=%d",addr_skew)); if(addr_skew<0)addr_skew=data_skew; end initial begin void'($value$plusargs("phase=%d",phase)); #(phase); forever #5 fast=~fast;end
always #10 clk=~clk;
always #20 px=~px;
wire done;
logic [10:0] x=0;
// For each word the first pixel stores its address and the second its complement.
logic [15:0] sample;
wire [17:0] rgb={sample[15:11],1'b0,sample[10:5],sample[4:0],1'b0};
integer wrong=0;
logic [9:0] y=0;
bit run=0;
integer lines=200;
integer width=640;
integer start=0;
integer pace=4;
integer traffic=1;
mem_port_if #(21,32,4,32) cli[2:0](),mem[2:0]();
for(genvar j=0;j<3;j++)begin
if(j==1) begin
  mem_port_if #(21,32,4,32) skewed();
  always @(cli[j].addr) skewed.addr <= #(addr_skew) cli[j].addr;
  always @(cli[j].data) skewed.data <= #(data_skew) cli[j].data;
  always @(cli[j].wr) skewed.wr <= #(strobe_skew) cli[j].wr;
  assign skewed.rd=cli[j].rd;
  assign skewed.burst=cli[j].burst;
  assign skewed.byte_en=cli[j].byte_en;
  assign cli[j].available=skewed.available;
  assign cli[j].ready=skewed.ready;
  assign cli[j].q=skewed.q;
  mem_port_cdc c(.clk_client(clk),.clk_sdram(fast),.rst_n,.client(skewed),.sdram(mem[j]));
end else begin
  mem_port_cdc c(.clk_client(clk),.clk_sdram(fast),.rst_n,.client(cli[j]),.sdram(mem[j]));
end
end
wire [31:0] dq;
wire [10:0] a;
wire [1:0] ba;
wire cs,ras,cas,nwe;
sdram_ports #(.CLOCK_SPEED_MHZ(108),.NUM_PORTS(3),.PORT_ADDR_WIDTH(21),.PORT_OUTPUT_WIDTH(32),.CAS_LATENCY(2),
 .SETTING_REFRESH_TIMER_NANO_SEC(15000),.SETTING_T_WR_MIN_WRITE_AUTO_PRECHARGE_RECOVERY_NANO_SEC(16),
 .SETTING_USE_FAST_INPUT_REGISTER(1),.BURST_LENGTH(2),.READ_BURST_LENGTH(8),.PORT_BURST_LENGTH(1),
 .DATA_WIDTH(32),.ROW_WIDTH(11),.COL_WIDTH(8),.PRECHARGE_BIT(10),.DQM_WIDTH(4)) ram(
 .clk(fast),.sdram_clk(fast),.ports(mem),.reset(!rst_n),.init_complete(done),.SDRAM_DQ(dq),.SDRAM_A(a),.SDRAM_BA(ba),.SDRAM_nCS(cs),.SDRAM_nRAS(ras),.SDRAM_nCAS(cas),.SDRAM_nWE(nwe));
sdram_framebuffer #(.CYCLO_SIDES(1),.RASTER_FOREGROUND(1)) fb(.clk,.clk_pixel(px),.rst_n,
 .fb_vsync(vs),.fb_we(we),.fb_data(rgb),.fb_width(width[10:0]),.fb_height(lines[9:0]),.fb_write_port(cli[1]),.fb_read_port(cli[0]),
 .hdmi_cx(x),.hdmi_cy(y),.border_color('0),.raster_foreground(0),.cyclo_i(1),.cyclo_live_i(1),.scanline_en(0),.sleep_i(0));
always @(posedge px) if(run && traffic!=0)begin
 if(x==857)begin x<=0;y<=y==524?0:y+1;end else x<=x+1;
end
assign cli[2].wr=0;
assign cli[2].burst=0;
assign cli[2].byte_en=15;
assign cli[2].data=0;
assign cli[2].addr=21'h110000;
integer pops=0,accepted=0,issued=0,repeated=0,over=0,dup=0,rd=0,miss=0,completed=0,missing=0,outside=0,highwater=0;
bit prev=0;
bit seen[0:63999];
integer pitch[0:31];
always @(posedge clk)begin
 if(cli[1].wr)begin
  pops++;
  if(prev)begin
   if(repeated<4)$display("Consecutive pop at word %d",cli[1].addr);
   repeated++;
  end
 end
 prev<=cli[1].wr;
 if(fb.wr_drop_w)over++;
 if(fb.fifo_count_w>highwater)highwater=fb.fifo_count_w;
 if(cli[1].ready)completed++;
 if(fb.display_line_step_w && !fb.line_ready_w)begin miss++; $display("Unready row %d",fb.display_fb_line_w);end
 if(cli[0].rd)rd++;
end
integer addr; logic [10:0] row;
always @(posedge fast)begin
 if(ram.sdram_inst.port_wr_req[1])accepted++;
 if(done && {cs,ras,cas,nwe}==4'b0011)row=a;
 if(done && {cs,ras,cas,nwe}==4'b0100)begin
  issued++;
  addr={ba,row,a[7:0]};
  if(addr>=lines*width/2)begin outside++; end else begin
  if(dq!=={~addr[15:0],addr[15:0]})wrong++;
  if(seen[addr])dup++;
  seen[addr]=1; end
 end
end
initial begin
 void'($value$plusargs("traffic=%d",traffic));
 void'($value$plusargs("start=%d",start));
 void'($value$plusargs("width=%d",width));
 void'($value$plusargs("lines=%d",lines));
 void'($value$plusargs("pace=%d",pace));
 cli[2].rd=0;
 repeat(10)@(negedge clk);rst_n=1;
 wait(done);
 repeat(20)@(negedge clk);
 run=1;
 vs=1;@(negedge clk);vs=0;
 repeat(start)@(negedge clk);
 for(int l=0;l<lines;l++)begin
  for(int i=0;i<3432;i++)begin
   we=(i>=220 && i<220+width*pace && (i-220)%pace==0);
   if(we)begin
    sample=(l*width+(i-220)/pace)/2;
    if(((i-220)/pace)%2)sample=~sample;
   end
   cli[2].rd=traffic>1 && ((i<200 && i%22==0) || (i>=200 && i<2760 && (i-200)%64==0));
   @(negedge clk);
  end
 end
 repeat(6000)@(negedge clk);
 $display("wrong_data=%d",wrong);
 $display("width=%d traffic=%d start=%d target=%d pops=%d consecutive=%d accepted=%d WRITE=%d dup=%d full=%d readreq=%d late=%d",width,traffic,start,lines*width/2,pops,repeated,accepted,issued,dup,over,rd,miss);
 for(int k=0;k<lines*width/2;k++)if(!seen[k])begin pitch[k%32]++;missing++;end
 $display("SUMMARY missing=%0d outside=%0d complete=%0d highwater=%0d",missing,outside,completed,highwater);
 $write("Missing by word mod 32 ");
 for(int j=0;j<32;j++)$write("%d ",pitch[j]);
 $display("");
 if($test$plusargs("strict") && (issued!=lines*width/2 || pops!=issued || accepted!=issued || repeated || dup || wrong || over || miss || outside || missing || completed!=issued))$fatal(1,"Framebuffer write or line availability failure");
 $finish;
end
endmodule
