`timescale 1ns/1ps
module tb_lean_r4_audio;
reg clk=0; always #5 clk=~clk;
reg reset=1, audio_ce=0;
reg [15:0] l=0,r=0;
wire [15:0] al,ar,bl,br;
`define PORTS .reset(reset),.clk(clk),.flt_rate(32'd7056000),.cx(40'd4258969),.cx0(8'd3),.cx1(8'd3),.cx2(8'd1),.cy0(-24'd6216759),.cy1(24'd6143386),.cy2(-24'd2023767),.is_signed(1'b1),.core_l(l),.core_r(r),.audio_clk(audio_ce)
audio_out #(.CLK_RATE(27000000),.PIPELINE_IIR_X(0)) legacy(`PORTS,.audio_l(al),.audio_r(ar));
audio_out #(.CLK_RATE(27000000),.PIPELINE_IIR_X(1)) lean(`PORTS,.audio_l(bl),.audio_r(br));
integer k,n=0,min_gap=1000,last=-100,known=0;
reg [31:0] rng=32'h12345678;
initial begin
    // The legacy IIR input latch is intentionally not reset; model identical
    // power-up input values so the feedback test cannot pass on X values.
    legacy.IIR_filter.inp=0;lean.IIR_filter.inp=0;
    legacy.IIR_filter.inp_m=0;lean.IIR_filter.inp_m=0;
    repeat(8)@(negedge clk);reset=0;
    for(k=0;k<100000;k=k+1)begin
        @(negedge clk);
        rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};
        if(k%7==0)begin l=rng[15:0];r=rng[31:16];end
        if(k<1000)begin l=0;r=0;end
        if(k>=30000&&k<31000)begin l=16'h7fff;r=16'h8000;end
        reset=(k>=50000&&k<50008);
        audio_ce=(k%562==0);
        @(posedge clk);
        if(reset)last=-100;
        else if(legacy.flt_ce && legacy.a_en1)begin
            if(k-last<2)$fatal(1,"consecutive filter enables");
            if(last>=0&&k-last<min_gap)min_gap=k-last;
            last=k;n=n+1;
            if(lean.IIR_filter.x!==legacy.IIR_filter.x)
                $fatal(1,"scaled input mismatch at sample %d",n);
        end
        #1;
        if(lean.IIR_filter.iir_tap_0.intreg[0]!==legacy.IIR_filter.iir_tap_0.intreg[0]||
           lean.IIR_filter.iir_tap_0.intreg[1]!==legacy.IIR_filter.iir_tap_0.intreg[1]||
           lean.IIR_filter.iir_tap_1.intreg[0]!==legacy.IIR_filter.iir_tap_1.intreg[0]||
           lean.IIR_filter.iir_tap_1.intreg[1]!==legacy.IIR_filter.iir_tap_1.intreg[1]||
           lean.IIR_filter.iir_tap_2.intreg[0]!==legacy.IIR_filter.iir_tap_2.intreg[0]||
           lean.IIR_filter.iir_tap_2.intreg[1]!==legacy.IIR_filter.iir_tap_2.intreg[1]||
           {lean.acl,lean.acr}!=={legacy.acl,legacy.acr})
            $fatal(1,"IIR mismatch at cycle %d",k);
        if(audio_ce&&!reset&&(^ {legacy.acl,legacy.acr})!==1'bx)known=known+1;
    end
    if(n<20000||min_gap!=2||known<100)$fatal(1,"insufficient test coverage n=%d gap=%d known=%d",n,min_gap,known);
    $display("PASS exact stereo IIR state/output: %d updates, min gap %d, %d known output strobes",n,min_gap,known);
    $finish;
end
endmodule

module tb_lean_r4_bus;
reg [8:0] req;
reg [79:0] data;
wire [7:0] value;
a2_priority_read_mux dut(.*);
integer i,j,k;
reg [7:0] expected;
reg [31:0] rng=32'h98765432;
initial begin
for(i=0;i<512;i=i+1)begin
    req=i;
    for(k=0;k<32;k=k+1)begin
        for(j=0;j<10;j=j+1)begin
            rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};
            data[j*8+:8]=rng[7:0];
        end
        expected=data[79:72];
        for(j=8;j>=0;j=j-1)if(req[j])expected=data[j*8+:8];
        #1;if(value!==expected)$fatal(1,"priority mismatch req=%h",req);
    end
end
$display("PASS all 512 bus-request combinations, 32 data sets each");
$finish;
end
endmodule

module tb_lean_r4_spi;
reg clk=0; always #9 clk=~clk;
reg rst_n=0,spi_cs_n=1,spi_sclk=0,spi_mosi=0;
wire spi_miso,mem_wr_en;
wire [23:0] mem_wr_addr;
wire [2:0] mem_space;
wire [5:0] mem_wr_aperture;
wire [7:0] mem_wr_data;
bl616_spi_proto_proc dut(.clk(clk),.rst_n(rst_n),.spi_cs_n(spi_cs_n),.spi_sclk(spi_sclk),.spi_mosi(spi_mosi),.spi_miso(spi_miso),
.reg_rdata(8'd0),.mem_wr_en(mem_wr_en),.mem_space(mem_space),.mem_wr_addr(mem_wr_addr),.mem_wr_aperture(mem_wr_aperture),.mem_wr_data(mem_wr_data),.mem_rd_valid(1'b0),.mem_rd_data(8'd0));
integer writes=0;
reg [23:0] expect_addr;
reg [7:0] expect_data;
reg [2:0] expect_space;
reg inc;
always @(negedge clk) if(rst_n&&mem_wr_en)begin
    if(mem_wr_addr!==expect_addr||mem_wr_data!==expect_data||mem_space!==expect_space)
        $fatal(1,"SPI write alignment actual %h %h %h expected %h %h %h",mem_wr_addr,mem_wr_data,mem_space,expect_addr,expect_data,expect_space);
    if(mem_wr_aperture!=={mem_wr_addr[23:4]==20'h80050,mem_wr_addr[23:5]==19'h40021,mem_wr_addr[23:5]==19'h40020,mem_wr_addr[23:8]==16'h8003,mem_wr_addr[23:3]==21'h100040,mem_wr_addr[23:9]==15'h4000})
        $fatal(1,"predecode mismatch %h",mem_wr_addr);
    if(inc)expect_addr=expect_addr+1;
    expect_data=expect_data+1;
    writes=writes+1;
end
task send(input [7:0] v);
integer b;
begin for(b=7;b>=0;b=b-1)begin
    // Keep MOSI stable through the falling sampling edge; avoid a
    // simulator scheduling race with the next bit's assignment.
    spi_mosi=v[b];#24;spi_sclk=1;#25;spi_sclk=0;#1;
end end endtask
task transfer(input [23:0] base,input [2:0] space,input [15:0] count,input increment);
integer k,before_w;
begin
    expect_addr=base;expect_data=8'h30;expect_space=space;inc=increment;
    before_w=writes;
    spi_cs_n=0;#100;
    send(8'h7f);send({3'b000,increment,space,1'b0});
    send(base[7:0]);send(base[15:8]);send(base[23:16]);
    send(count[7:0]);send(count[15:8]);
    for(k=0;k<count;k=k+1)send(8'h30+k);
    #100;spi_cs_n=1;#150;
    if(writes-before_w!=count)$fatal(1,"lost writes base=%h got=%d expected=%d state=%d",base,writes-before_w,count,dut.st);
end endtask
initial begin
    // Existing toggle intentionally persists across CS. Initialize model
    // explicitly because the original design has no toggle reset.
    dut.spi_byte_toggle=0; #1;spi_cs_n=0;#1;spi_cs_n=1;
    #100;rst_n=1;#100;
    transfer(24'h7ffffe,0,4,1);
    transfer(24'h8001fe,0,4,1);
    transfer(24'h8001ff,0,12,1);
    transfer(24'h8002fe,0,4,1);
    transfer(24'h8003fe,0,68,1);
    transfer(24'h8004fe,0,20,1);
    transfer(24'h800506,0,9,0);
    transfer(24'h800205,1,6,1);
    $display("PASS SPI write predecode/byte alignment: %d writes",writes);$finish;
end
endmodule
