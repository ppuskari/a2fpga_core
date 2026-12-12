module tb_native_doc_stream_cursor;
reg clk=0,rst_n=0,enable=0,wr=0,advance=0;
always #5 clk=~clk;
reg [7:0] reg_addr=0,data=0,step=0;
reg [2:0] query_track=0,advance_track=0;
wire [7:0] status;wire [22:0] lease_size=23'h480000;
wire active,at_end;wire [22:0] addr;
native_doc_stream_cursor dut(.*);
task write_reg(input [7:0] r,input [7:0] v);
begin @(negedge clk);reg_addr=r;data=v;wr=1;@(negedge clk);wr=0;end
endtask
task field(input [7:0] r,input [22:0] v);
begin write_reg(r,v[7:0]);write_reg(r+1,v[15:8]);write_reg(r+2,{1'b0,v[22:16]});end
endtask
task cfg(input [2:0] t,input [22:0] p,e,l,input [7:0] mode);
begin write_reg(8'he7,{5'b0,t});write_reg(8'hf1,0);field(8'he8,p);field(8'heb,e);field(8'hee,l);write_reg(8'hf1,mode);end
endtask
task adv(input [2:0] t,input [7:0] n);
begin @(negedge clk);advance_track=t;step=n;advance=1;@(negedge clk);advance=0;@(negedge clk);end
endtask
initial begin
repeat(4) @(negedge clk);rst_n=1;enable=1;
cfg(0,23'h1fffc,23'h20004,0,1);
query_track=0;#1;if(!active||at_end||addr!=23'h1fffc)$fatal(1,"one-shot start");
adv(0,5);#1;if(addr!=23'h20001||at_end)$fatal(1,"cross 128K");
adv(0,4);#1;if(!at_end)$fatal(1,"one-shot end");
cfg(1,23'h6fffd,23'h70000,23'h6ff82,3); // Conrad's 126-byte loop
query_track=1;#1;if(!active||at_end||status!=3)$fatal(1,"loop start");
adv(1,5);#1;if(addr!=23'h6ff84||at_end)$fatal(1,"exact overshoot");
query_track=0;#1;if(!at_end)$fatal(1,"track isolation");
cfg(2,23'h47fff9,23'h480000,0,1);query_track=2;adv(2,7);#1;if(!at_end)$fatal(1,"pool boundary");
cfg(3,23'h100,23'h107,23'h102,3);query_track=3;#1;if(active||!status[7])$fatal(1,"reject short loop");
cfg(3,23'h100,23'h200,23'h180,3);adv(3,9);#1;if(!at_end||!status[7])$fatal(1,"excess advance");
// A partially written descriptor must not inherit bytes from another track.
write_reg(8'he7,3);write_reg(8'hf1,0);field(8'he8,23'h100);write_reg(8'hf1,3);
query_track=3;#1;if(active||!status[7])$fatal(1,"incomplete descriptor");
// Host install and another track's oscillator advance can coincide.
cfg(1,23'h1000,23'h2000,23'h1800,3);
write_reg(8'he7,3);write_reg(8'hf1,0);field(8'he8,23'h300000);field(8'heb,23'h300100);field(8'hee,0);
@(negedge clk);advance_track=1;step=5;advance=1;reg_addr=8'hf1;data=1;wr=1;
@(negedge clk);advance=0;wr=0;
@(negedge clk);query_track=1;#1;if(addr!=23'h1005||!active)$fatal(1,"concurrent move");
query_track=3;#1;if(addr!=23'h300000||!active)$fatal(1,"concurrent install");
// A disarm must cancel a pending cursor update before it can affect
// a later note on the same track.
cfg(0,23'h100,23'h200,0,1);query_track=0;
@(negedge clk);advance_track=0;step=3;advance=1;
@(negedge clk);advance=0;reg_addr=8'hf1;data=0;wr=1;
@(negedge clk);wr=0;#1;if(active||addr!=23'h100)$fatal(1,"disarm cancels in-flight advance");
cfg(0,23'h500,23'h600,0,1);#1;if(!active||addr!=23'h500)$fatal(1,"reinstall after cancel");
// Consecutive requests, including the same track, cannot lose steps.
@(negedge clk);advance_track=0;step=2;advance=1;
@(negedge clk);step=3;
@(negedge clk);advance=0;
@(negedge clk);#1;if(addr!=23'h505)$fatal(1,"consecutive advances");
// Install every track simultaneously. Distinct positions/loops ensure no
// truncation of the third descriptor address bit and no cross-track alias.
for(integer t=0;t<8;t=t+1)cfg(t,23'h10000+t*256,23'h10080+t*256,23'h10040+t*256,3);
for(integer t=0;t<8;t=t+1)begin query_track=t;#1;if(!active||at_end||addr!=23'h10000+t*256)$fatal(1,"all eight armed t=%d",t);end
for(integer t=0;t<8;t=t+1)adv(t,t+1);
for(integer t=0;t<8;t=t+1)begin query_track=t;#1;if(!active||at_end||addr!=23'h10000+t*256+t+1)$fatal(1,"all eight isolation t=%d",t);end
cfg(7,23'h37fffc,23'h380004,23'h37fff8,3);query_track=7;
adv(7,8);#1;if(addr!=23'h37fff8||at_end)$fatal(1,"track 7 exact loop");
query_track=3;#1;if(addr!=23'h10304)$fatal(1,"track 7 must not alias track 3");
write_reg(8'he7,7);write_reg(8'hf1,0);query_track=7;#1;if(active)$fatal(1,"track 7 disarm");
query_track=3;#1;if(!active)$fatal(1,"track 3 unaffected");
enable=0;@(negedge clk);query_track=1;#1;if(active||status!=0)$fatal(1,"gate reset");
$display("PASS native stream cursor: 23-bit range, EOF, loop overshoot, isolation, incomplete config, concurrent install/advance, gate reset");$finish;
end
initial begin #100000;$fatal(1,"timeout");end
endmodule
