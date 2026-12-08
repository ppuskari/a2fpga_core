module tb_native_doc_pool_transport;
reg clk=0,rst_n=0,push_write=0,push_read=0,clear=0,port_available=1,port_ready=0;
always #5 clk=~clk;
reg [21:0] byte_addr=0;reg [7:0] byte_data=0;
reg [31:0] port_q=32'h44332211;
wire busy,port_wr,port_rd;wire [7:0] status,read_data,drops;wire [15:0] completed;
wire [20:0] port_addr;wire [31:0] port_data;wire [3:0] port_be;
native_doc_transport #(.ADDR_WIDTH(22)) dut(.*);
task job(input [21:0] a,input [7:0] v,input bit rd);
begin
@(negedge clk);byte_addr=a;byte_data=v;push_read=rd;push_write=!rd;
@(negedge clk);push_read=0;push_write=0;byte_addr=0;byte_data=0;
wait(port_rd||port_wr);
#1;if(port_addr!=={1'b0,a[21:2]}||port_be!==(4'b1<<a[1:0])||port_rd!==rd||(!rd&&port_data!=={4{v}}))$fatal(1,"address/lane payload");
// A memory completion follows the ISSUE edge, while FIFO waits for ACK.
repeat(2) @(negedge clk);port_ready=1;@(negedge clk);port_ready=0;wait(!busy);
if(rd && read_data!==(8'h11*(a[1:0]+1)))$fatal(1,"read lane");
end endtask
initial begin
repeat(3)@(negedge clk);rst_n=1;
job(22'h000001,8'h12,0);job(22'h010002,8'h34,0);
job(22'h300000,8'h56,0);job(22'h30ffff,8'h78,0);job(22'h310000,8'h9a,0);job(22'h37ffff,8'hbc,0);
job(22'h300002,0,1);job(22'h37ffff,0,1);
if(drops||completed!=8)$fatal(1,"transport counts");
$display("PASS expanded transport: legacy and 512K pool addresses, bank crossing, readback lanes");$finish;
end
initial begin #100000;$fatal(1,"timeout");end
endmodule
