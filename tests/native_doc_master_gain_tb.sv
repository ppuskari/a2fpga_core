// Simulates the production attenuation module. A deliberately shorter
// divider accelerates the analog envelope; its default is exercised
// separately below. No game data or recorded samples are required.
module native_doc_master_gain_tb;
    reg clk = 0;
    always #5 clk = ~clk;
    reg reset_n = 0, enable = 0, tick = 1;
    reg [3:0] volume = 15;
    reg signed [15:0] l = 0, r = 0;
    wire signed [15:0] lo, ro;
    native_doc_master_gain #(.SLEW_DIV_BITS(1)) dut (
        clk, reset_n, tick, enable, volume, l, r, lo, ro
    );
    wire signed [15:0] nominal_l, nominal_r;
    native_doc_master_gain nominal (
        clk, reset_n, tick, enable, volume, l, r, nominal_l, nominal_r
    );
    integer table_gain[0:15];
    integer i,j,expected_l,expected_r;
    task cycles(input integer count);
        repeat(count) @(negedge clk);
    endtask
    task check_pcm(input integer g);
        begin
            expected_l = ($signed(l) * g) >>> 8;
            expected_r = ($signed(r) * g) >>> 8;
            cycles(36);
            if (lo !== expected_l[15:0] || ro !== expected_r[15:0])
                $fatal(1,"PCM mismatch g=%0d l=%0d r=%0d got %0d %0d expected %0d %0d",
                       g,l,r,lo,ro,expected_l,expected_r);
        end
    endtask
    initial begin
        table_gain[0]=0;table_gain[1]=10;table_gain[2]=13;table_gain[3]=16;
        table_gain[4]=20;table_gain[5]=26;table_gain[6]=32;table_gain[7]=41;
        table_gain[8]=51;table_gain[9]=64;table_gain[10]=81;table_gain[11]=102;
        table_gain[12]=128;table_gain[13]=162;table_gain[14]=203;table_gain[15]=256;
        cycles(3); reset_n=1; l=-32768; r=32767; cycles(1);
        if (lo !== l || ro !== r) $fatal(1,"bypass not transparent");
        enable=1;
        // Full default divider countdown before the first gain change.
        volume=0; cycles(127);
        if (nominal.gain_state_r !== 21'd1048576) $fatal(1,"early slew");
        cycles(3);
        if (nominal.gain_state_r >= 21'd1048576) $fatal(1,"no nominal slew");
        // All 16 levels, both signed full-scale endpoints and random vectors.
        for(i=0;i<16;i=i+1) begin
            volume=i;cycles(20000);
            if (dut.gain_q8_r !== table_gain[i][8:0])
                $fatal(1,"settled gain %0d got %0d expected %0d",
                       i,dut.gain_q8_r,table_gain[i]);
            l=-32768;r=32767;check_pcm(table_gain[i]);
            l=32767;r=-32768;check_pcm(table_gain[i]);
            for(j=0;j<32;j=j+1) begin
                l=$random;r=$random;check_pcm(table_gain[i]);
            end
        end
        // Switch from 5 to 15 for about 1.1 ms, as in a real DOC upload.
        volume=5;cycles(20000);
        volume=15;cycles(124);
        if (dut.gain_q8_r < 37 || dut.gain_q8_r > 41)
            $fatal(1,"unexpected brief-pulse response %0d",dut.gain_q8_r);
        volume=5;cycles(20000);
        if (dut.gain_q8_r !== 9'd26) $fatal(1,"pulse did not settle");
        // Native owner exits during an in-flight stereo multiply.
        l=-12345;r=23456;enable=0;cycles(1);
        if (lo !== l || ro !== r) $fatal(1,"owner bypass delayed");
        enable=1;volume=0;cycles(20000);
        if (lo !== 16'd0 || ro !== 16'd0) $fatal(1,"mute not exact");
        reset_n=0;cycles(1);
        if (lo !== l || ro !== r) $fatal(1,"reset bypass");
        $display("PASS: 16 gain levels, 544 signed stereo vectors, default divider, short pulse, owner bypass, mute, reset");
        $finish;
    end
endmodule
