module tb_native_doc_stream_fetch;
reg clk=0,reset_n=0;always #5 clk=~clk;
reg [2:0] div=0;always @(posedge clk)div<=div+1'b1;
wire ready,wave_rd,wave_bank,stream_wave;
wire [15:0] wave_addr;
wire [22:0] stream_addr;
reg wave_ready=0;reg [7:0] wave_byte=8'h90;
reg gate=0,wr=0;reg [7:0] ra=0,dat=0;wire [7:0] status;
doc5503 #(.ENABLE_NATIVE_STREAM(1'b1)) dut(
.clk_i(clk),.reset_n_i(reset_n),.clk_en_i(div==0),
.mb_half_loop_enable_i(1'b0),.mb_sustain_only_i(1'b0),.ntp_loop_assist_i(1'b0),
.native_stream_enable_i(gate),.native_stream_size_i(23'h480000),.native_stream_wr_i(wr),.native_stream_reg_i(ra),.native_stream_data_i(dat),
.native_stream_status_o(status),.native_stream_wave_o(stream_wave),.native_stream_addr_o(stream_addr),
.cs_n_i(1'b1),.we_n_i(1'b1),.addr_i(8'h0),.data_i(8'h0),
.wave_address_o(wave_addr),.wave_bank_o(wave_bank),.wave_rd_o(wave_rd),
.wave_data_ready_i(wave_ready),.wave_data_i(wave_byte),.ready_o(ready));
always @(posedge clk) begin wave_ready<=wave_rd;wave_byte<=8'h90;end
task write_reg(input [7:0] r,input [7:0] v);
begin @(negedge clk);ra=r;dat=v;wr=1;@(negedge clk);wr=0;end endtask
task field(input [7:0] r,input [22:0] v);
begin write_reg(r,v[7:0]);write_reg(r+1,v[15:8]);write_reg(r+2,{1'b0,v[22:16]});end endtask
integer seen[0:7];
integer total=0;
integer t,got;
always @(negedge clk) if(wave_rd && stream_wave)begin
    got=(stream_addr-23'h36fffc)/256;
    if(got<0||got>7)$fatal(1,"out of range %h",stream_addr);
    if(stream_addr!==23'h36fffc+got*256+seen[got])$fatal(1,"unexpected stream addr %h track %d count %d",stream_addr,got,seen[got]);
    seen[got]=seen[got]+1;total=total+1;
end
initial begin
for(t=0;t<8;t=t+1)seen[t]=0;
#30;reset_n=1;wait(ready);repeat(250)@(negedge clk);
gate=1;
for(t=0;t<8;t=t+1)begin
    write_reg(8'he7,t);field(8'he8,23'h36fffc+t*256);
    field(8'heb,23'h370004+t*256);field(8'hee,0);write_reg(8'hf1,1);
    if(status!=1)$fatal(1,"descriptor %d",t);
end
dut.osc_en_r=8'h3e;
@(negedge clk);
for(t=0;t<8;t=t+1)begin
    dut.fl_ram.osc_reg_r[2*t+1]=0;dut.fh_ram.osc_reg_r[2*t+1]=2;
    dut.vol_ram.osc_reg_r[2*t+1]=8'h40;dut.rts_ram.osc_reg_r[2*t+1]=8'h09;
    dut.wtp_ram.osc_reg_r[2*t+1]=8'h02;dut.acc_ram.osc_reg_r[2*t+1]=0;
    dut.control_ram.osc_reg_r[2*t+1]=8'h10;
end
begin: await_end
integer i;
for(i=0;i<100000;i=i+1)begin @(negedge clk);
if(total==64 && dut.control_ram.osc_reg_r[15][0])disable await_end;
end
$fatal(1,"no EOF stop total=%d",total);
end
repeat(10000)@(negedge clk);
for(t=0;t<8;t=t+1)begin
    if(seen[t]!=8 || !dut.control_ram.osc_reg_r[2*t+1][0])
        $fatal(1,"incorrect EOF t=%d count=%d",t,seen[t]);
end
if(total!=64)$fatal(1,"extra reads");
$display("PASS native DOC eight actual oscillator fetches: isolated addresses, extended address progression, all EOF halts");$finish;
end
initial begin #2000000;$fatal(1,"timeout");end
endmodule
