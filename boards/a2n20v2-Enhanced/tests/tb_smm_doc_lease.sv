module tb_smm_doc_lease;
reg clk=0,rst_n=0,drained=0,wr=0;always #5 clk=~clk;
reg [3:0] offset=0;reg [7:0] data=0;
wire lease,range_ok;wire [22:0] base,size;
smm_doc_lease dut(.*);
task put(input [3:0] a,input [7:0] d);
begin @(negedge clk);offset=a;data=d;wr=1;@(negedge clk);wr=0;end endtask
task cfg(input [22:0] b,n);
begin put(4,b[7:0]);put(5,b[15:8]);put(6,{1'b0,b[22:16]});
put(7,n[7:0]);put(8,n[15:8]);put(9,{1'b0,n[22:16]});end endtask
initial begin
repeat(2)@(negedge clk);rst_n=1;
cfg(23'h240000,23'h480000);put(10,8'ha5);if(lease||base!=0)$fatal(1,"not drained");
drained=1;cfg(23'h23fe00,23'h10000);put(10,8'ha5);if(lease)$fatal(1,"reserved memory");
cfg(23'h240001,23'h10000);put(10,8'ha5);if(lease)$fatal(1,"unaligned");
cfg(23'h240000,23'h4c0001);put(10,8'ha5);if(lease)$fatal(1,"framebuffer overlap");
cfg(23'h260000,23'h440000);put(10,8'ha5);if(!lease||!range_ok)$fatal(1,"valid range");
cfg(23'h400000,23'h10000);if(base!=23'h260000||size!=23'h440000)$fatal(1,"live mutation");
drained=0;put(10,8'h5a);if(lease)$fatal(1,"stop gate");
cfg(23'h400000,23'h10000);put(10,8'ha5);if(lease||base!=23'h260000)$fatal(1,"premature reuse");
drained=1;cfg(23'h400000,23'h10000);put(10,8'ha5);if(!lease)$fatal(1,"rebind");
rst_n=0;@(negedge clk);if(lease||base||size)$fatal(1,"reset");
$display("PASS SMM DOC lease range, immutable active window, drain interlock, reset");$finish;
end
endmodule
