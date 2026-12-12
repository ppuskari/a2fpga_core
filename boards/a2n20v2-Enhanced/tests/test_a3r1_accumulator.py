#!/usr/bin/env python3
"""Compare actual old/new accumulator RTL, including masked partial writes.
Run from repository root, with Icarus Verilog installed. Only the isolated
write accumulator is exercised; full connector/SDRAM timing is not modeled.
"""
import pathlib, subprocess, tempfile
PATH="boards/a2n20v2-Enhanced/hdl/bl616/bl616_spi_connector.sv"
def extract(s):
    a=s.index("            if (mem_wr_en && (mem_space == 3'd1) &&")
    z=s.index("            // ---- 3) Accept a read request",a)
    return s[a:z]
def module(name,body):
    return """module %s(input clk,rst_n,mem_wr_en,input [23:0] mem_wr_addr,input [7:0] mem_wr_data,input [2:0] mem_space,input [1:0] instrument_bank_r,input rd_pending_r);
reg [31:0] acc_word_r;
reg [3:0] acc_be_r;
reg [20:0] acc_waddr_r;
reg acc_valid_r;
reg [7:0] acc_idle_r;
localparam ACC_IDLE_FLUSH=200,WF_AW=5;
reg [5:0] wf_wptr_r;
reg [20:0] wf_addr_m[0:31];
reg [31:0] wf_data_m[0:31];
reg [3:0] wf_be_m[0:31];
reg rdc_valid_r[0:1];
reg [20:0] rdc_waddr_r[0:1];
always @(posedge clk) begin
if(!rst_n) begin acc_word_r<=0;acc_be_r<=0;acc_waddr_r<=0;acc_valid_r<=0;acc_idle_r<=0;wf_wptr_r<=0;rdc_valid_r[0]<=0;rdc_valid_r[1]<=0;end
else begin
%s
end end
endmodule
"""%(name,body)
old=subprocess.check_output(["git","show","dcea39456c2fea7bd58f0d5a60d92d3cd6785ede:"+PATH],text=True)
new=pathlib.Path(PATH).read_text()
tb="""module tb;
reg clk=0,rst_n=0,mem_wr_en=0,rd_pending_r=0;
reg [23:0] mem_wr_addr=0;reg [7:0] mem_wr_data=0;
reg [2:0] mem_space=1;reg [1:0] instrument_bank_r=0;
reference a(.*);candidate b(.*);
always #5 clk=~clk;
integer i,k,j;reg [5:0] last=0;reg [31:0] rng=32'h7543b20a;
task compare;
begin
if(a.wf_wptr_r!==b.wf_wptr_r || a.acc_valid_r!==b.acc_valid_r ||
 a.acc_be_r!==b.acc_be_r || a.acc_waddr_r!==b.acc_waddr_r ||
 a.acc_idle_r!==b.acc_idle_r) $fatal(1,"state mismatch");
for(j=0;j<4;j=j+1)if(a.acc_be_r[j] && a.acc_word_r[8*j+:8]!==b.acc_word_r[8*j+:8]) $fatal(1,"active lane");
if(last!=a.wf_wptr_r)begin
k=last[4:0];
if(a.wf_be_m[k]!==b.wf_be_m[k] || a.wf_addr_m[k]!==b.wf_addr_m[k]) $fatal(1,"FIFO header");
for(j=0;j<4;j=j+1)if(a.wf_be_m[k][j] && a.wf_data_m[k][8*j+:8]!==b.wf_data_m[k][8*j+:8]) $fatal(1,"FIFO lane");
last=a.wf_wptr_r;
end
end endtask
initial begin
repeat(3)@(negedge clk);rst_n=1;
for(i=0;i<30000;i=i+1)begin
rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};
mem_wr_en=rng[0]|rng[1];mem_wr_data=rng[15:8];rd_pending_r=&rng[5:3];
mem_space=(&rng[18:16])?0:1;
instrument_bank_r=rng[21:20];
if(rng[2])mem_wr_addr=mem_wr_addr+1;
else mem_wr_addr={1'b0,rng[23:1]};
@(negedge clk);compare;
end
mem_wr_en=0;rd_pending_r=0;
repeat(205)begin @(negedge clk);compare;end
$display("PASS A3R1 30000-cycle SPI accumulator equivalence: byte masks, payloads, FIFO order, read and idle flush");$finish;
end endmodule
"""
with tempfile.TemporaryDirectory() as d:
    p=pathlib.Path(d)/"test.sv";p.write_text(module("reference",extract(old))+module("candidate",extract(new))+tb)
    subprocess.run(["iverilog","-g2012","-s","tb","-o",str(p)+".vvp",str(p)],check=True)
    subprocess.run(["vvp",str(p)+".vvp"],check=True)
