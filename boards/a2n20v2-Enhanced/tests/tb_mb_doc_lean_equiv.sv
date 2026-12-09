// Cycle-exact comparison against the frozen R2 implementation.
module tb_mb_doc_lean_equiv;
reg clk=0; always #5 clk=~clk;
reg rst=0,lr=0,rr=0,lw=0,rw=0,sw=0,external_bank=1,a2_bank=1;
reg [3:0] la=0,ra=0;
reg [7:0] ld=0,rd=0,sd=0;
reg [4:0] sa=0,le=0,re=0;
reg [1:0] profile=0;
reg [63:0] desc=64'h0201000009040fff;
reg mcs=1;
`define PARAMS .HOST_SPACING_CYCLES(2),.SCAN_PAUSE_CYCLES(3),.PIANO_PER_VOICE_ENABLE(1),.EXTERNAL_INSTRUMENT_ENABLE(1),.A2_INSTRUMENT_ENABLE(1),.MCS_RAM_SNOOP_ENABLE(1),.DECLICK_ENABLE(1),.COHERENT_PUBLISH_ENABLE(1),.COHERENT_IDLE_CYCLES(30),.HYBRID_VOICE_ENABLE(1),.INSTRUMENT_PROFILES_ENABLE(1),.BASS_SUSTAIN_ENABLE(1),.FX_GLIDE_HOLD_CYCLES(50)
`define PORTS .clk_i(clk),.reset_n_i(rst),.sdram_ready_i(1'b1),.external_instrument_i(external_bank),.instrument_a2_i(a2_bank),.instrument_profile_i(profile),.instrument_desc_i(desc),.phi_tick_i(1'b1),.mcs_driver_i(mcs),.mcs_shadow_wr_i(sw),.mcs_shadow_addr_i(sa),.mcs_shadow_data_i(sd),.ay_l_wr_i(lw),.ay_l_reg_i(la),.ay_l_data_i(ld),.ay_r_wr_i(rw),.ay_r_reg_i(ra),.ay_r_data_i(rd),.ay_l_env_level_i(le),.ay_r_env_level_i(re),.ay_l_reset_n_i(lr),.ay_r_reset_n_i(rr),.ram_ready_i(1'b1)
mb_doc_bridge #(`PARAMS) dut(`PORTS);
mb_doc_bridge_ref #(`PARAMS) ref_dut(`PORTS);
integer cycles=0,cmds=0,pubs=0;
integer i,j;
always @(negedge clk) if(rst) begin
    cycles=cycles+1;
    for(i=0;i<2;i=i+1) for(j=0;j<16;j=j+1) begin
        if(dut.ay_regs[i][j]!==ref_dut.ay_regs[i][j] ||
           dut.doc_regs[i][j]!==ref_dut.doc_regs[i][j])
            $fatal(1,"shadow mismatch cycle %d chip %d reg %d",cycles,i,j);
    end
    if({dut.state_r,dut.voice_r,dut.ready_o,dut.doc_wr_o,dut.doc_addr_o,dut.doc_data_o,
        dut.ram_wr_o,dut.ram_addr_o,dut.ram_data_o,dut.instrument_zone_o,
        dut.fx_voice_mask_o,dut.fx_ay_l_o,dut.fx_ay_r_o,
        dut.trace_publish_o,dut.trace_hidden_o,dut.trace_voice_valid_o,
        dut.diag_ram_attack_o,dut.diag_hidden_count_o,dut.diag_restart_request_o,dut.diag_restart_delay_o}
       !==
       {ref_dut.state_r,ref_dut.voice_r,ref_dut.ready_o,ref_dut.doc_wr_o,ref_dut.doc_addr_o,ref_dut.doc_data_o,
        ref_dut.ram_wr_o,ref_dut.ram_addr_o,ref_dut.ram_data_o,ref_dut.instrument_zone_o,
        ref_dut.fx_voice_mask_o,ref_dut.fx_ay_l_o,ref_dut.fx_ay_r_o,
        ref_dut.trace_publish_o,ref_dut.trace_hidden_o,ref_dut.trace_voice_valid_o,
        ref_dut.diag_ram_attack_o,ref_dut.diag_hidden_count_o,ref_dut.diag_restart_request_o,ref_dut.diag_restart_delay_o})
            $fatal(1,"cycle-exact output mismatch %d",cycles);
    if(dut.trace_voice_valid_o && dut.trace_voice_data_o!==ref_dut.trace_voice_data_o)
        $fatal(1,"trace mismatch %d",cycles);
    if(dut.doc_wr_o)cmds=cmds+1;
    if(|dut.trace_publish_o)pubs=pubs+1;
end
task write_pair(input [3:0] r,input [7:0] l,v);
begin @(posedge clk); #1;lw=1;rw=1;la=r;ra=r;ld=l;rd=v;
@(posedge clk); #1;lw=0;rw=0;end endtask
integer k,n; reg [31:0] rng=32'h12345678;
initial begin
repeat(5)@(posedge clk); #1;rst=1;lr=1;rr=1;
// Ordered bursts including final R14; varied tones, amplitude and mute.
for(k=0;k<24;k=k+1)begin
    for(n=0;n<15;n=n+1)begin
        if(n==7)write_pair(n,8'h38,8'h38);
        else if(n>=8&&n<=10)write_pair(n,8'(k%16),8'((k+5)%16));
        else write_pair(n,8'(k*13+n),8'(k*7+n));
    end
    repeat(200)@(posedge clk);
end
// Partial writes, asynchronous AY resets, independent tokens, idle publish.
for(k=0;k<20000;k=k+1)begin
    @(posedge clk);#1;
    rng={rng[30:0],rng[31]^rng[21]^rng[1]^rng[0]};
    lw=(rng[3:0]==0);rw=(rng[7:4]==0);
    la=rng[11:8];ra=rng[15:12];ld=rng[23:16];rd=rng[31:24];
    le=rng[4:0];re=rng[9:5];
    lr=(k%1301!=0);rr=(k%1409!=0);
    sw=(rng[10:8]==0);sa=rng[15:11];sd=rng[0]?8'h0a:0;
    a2_bank=(k%1000<800);profile=2'(k/2000);mcs=(k%1500<1200);
end
@(posedge clk);#1;lw=0;rw=0;sw=0;lr=1;rr=1;
repeat(1000)@(posedge clk);
if(cmds<100||pubs<20)$fatal(1,"insufficient activity");
$display("PASS Lean R3 cycle-exact bridge: %d cycles %d DOC commands %d publications",cycles,cmds,pubs);
$finish;
end
endmodule
