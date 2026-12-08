module tb_native_doc_transport;
reg clk=0,rst_n=0,wr=0,rd=0,clear=0,available=1,ready=0;
always #5 clk=~clk;
reg [16:0] addr=0;
reg [7:0] data=0;
wire busy,pwr,prd;
wire [7:0] status,read_data,drops;
wire [15:0] completed;
wire [20:0] pa;
wire [31:0] pd;
wire [3:0] be;
reg [31:0] q=0;
native_doc_transport dut(.clk(clk),.rst_n(rst_n),.push_write(wr),.push_read(rd),.clear(clear),.byte_addr(addr),.byte_data(data),.busy(busy),.status(status),.read_data(read_data),.drops(drops),.completed(completed),.port_available(available),.port_ready(ready),.port_q(q),.port_wr(pwr),.port_rd(prd),.port_addr(pa),.port_data(pd),.port_be(be));
reg [7:0] mem[0:131071];
integer delay_left=0,issued=0,finished=0,j;
reg [20:0] hold_addr;
reg [31:0] hold_data;
reg [3:0] hold_be;
reg hold_read;
always @(posedge clk) begin
    ready<=0;
    if(rst_n) begin
        if(pwr||prd) begin
            if(delay_left!=0) $fatal(1,"overlap");
            hold_addr<=pa;hold_data<=pd;hold_be<=be;hold_read<=prd;
            delay_left<=7+(issued%11);issued<=issued+1;
        end else if(delay_left!=0) begin
            if(pa!==hold_addr || pd!==hold_data || be!==hold_be) $fatal(1,"unstable payload");
            delay_left<=delay_left-1;
            if(delay_left==1) begin
                for(j=0;j<4;j=j+1) begin
                    if(!hold_read&&hold_be[j]) mem[hold_addr*4+j]<=hold_data[j*8+:8];
                    q[j*8+:8]<=mem[hold_addr*4+j];
                end
                ready<=1;finished<=finished+1;
            end
        end
    end
end
task send(input [16:0] a,input [7:0] d,input bit readop);
begin
    @(negedge clk);addr=a;data=d;wr=!readop;rd=readop;
    @(negedge clk);wr=0;rd=0;addr=17'h1ffff;data=8'hff;
end
endtask
task drain;
begin wait(!busy); @(negedge clk);end
endtask
integer k;
initial begin
    repeat(3) @(negedge clk);rst_n=1;
    available=0;
    for(k=0;k<8;k=k+1)send(17'h0fffc+k,8'h30+k,0);
    if(!status[6]||issued!=0)$fatal(1,"full/available");
    send(17'h12345,8'h99,0);
    if(drops!=1)$fatal(1,"overflow not visible");
    available=1;drain();
    if(completed!=8||issued!=8||finished!=8)$fatal(1,"missing or duplicate ack");
    for(k=0;k<8;k=k+1)begin
        if(mem[17'h0fffc+k]!==8'h30+k)$fatal(1,"wrong byte/bank/lane");
        send(17'h0fffc+k,0,1);drain();
        if(!status[4]||read_data!==8'h30+k)$fatal(1,"physical readback");
    end
    @(negedge clk);clear=1;@(negedge clk);clear=0;
    if(drops||completed||status[4])$fatal(1,"clear");
    for(k=0;k<256;k=k+1)begin
        while(status[6])@(negedge clk);
        send(17'h02000+k,k^8'ha5,0);
    end
    drain();
    if(completed!=256||drops!=0)$fatal(1,"paced queue");
    for(k=0;k<256;k=k+1)if(mem[17'h02000+k]!==((k^8'ha5)&255))$fatal(1,"page content");
    $display("PASS native transport: held payload, byte lanes, bank crossing, readback, overflow, 256 byte page");
    $finish;
end
initial begin #1000000;$fatal(1,"timeout");end
endmodule
