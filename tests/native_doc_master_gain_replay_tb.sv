// Generic replay input: lines of "<number of 7M/128 ticks> <volume 0..15>".
// The optional input stays local; no disk images or recordings are needed.
module native_doc_master_gain_replay_tb;
    reg clk=0;
    always #5 clk=~clk;
    reg reset_n=0, enable=0;
    reg [3:0] volume=15;
    wire signed [15:0] l, r;
    native_doc_master_gain #(.SLEW_DIV_BITS(1)) dut (
        clk,reset_n,1'b1,enable,volume,16'sd16384,-16'sd16384,l,r
    );
    integer file, rc, duration, v, previous, events, pulses, peak, max_pulse;
    integer table_gain[0:15];
    real ref_gain, alpha, error, max_error;
    string path;
    initial begin
        table_gain[0]=0;table_gain[1]=10;table_gain[2]=13;table_gain[3]=16;
        table_gain[4]=20;table_gain[5]=26;table_gain[6]=32;table_gain[7]=41;
        table_gain[8]=51;table_gain[9]=64;table_gain[10]=81;table_gain[11]=102;
        table_gain[12]=128;table_gain[13]=162;table_gain[14]=203;table_gain[15]=256;
        if (!$value$plusargs("trace=%s",path)) $fatal(1,"missing +trace=<file>");
        file=$fopen(path,"r");if(!file)$fatal(1,"cannot open trace");
        repeat(3) @(negedge clk);
        reset_n=1;enable=1;ref_gain=256.0;previous=15;
        events=0;pulses=0;max_pulse=0;max_error=0.0;
        rc=$fscanf(file,"%d %d",duration,v);
        while(rc==2) begin
            if(duration<1 || v<0 || v>15)$fatal(1,"invalid trace line");
            volume=v;
            repeat(duration*2) @(negedge clk);
            peak=dut.gain_q8_r;
            // A real one-pole transfer for the same time interval.
            alpha=$pow(1023.0/1024.0, duration);
            ref_gain=table_gain[v]+(ref_gain-table_gain[v])*alpha;
            error=peak-ref_gain;if(error<0)error=-error;
            if(error>max_error)max_error=error;
            if(error>1.25)$fatal(1,"gain differs from reference at event %0d: %0d vs %f",events,peak,ref_gain);
            if(previous==5 && v==15 && duration<200)begin
                pulses=pulses+1;if(peak>max_pulse)max_pulse=peak;
                // Unfiltered R70A is 256 immediately; R69 is always 256.
                // A sub-3.6 ms pulse cannot climb above 70 here once
                // the preceding level has settled at 5.
                if (peak>70) $fatal(1,"excess transient gain %0d",peak);
            end
            previous=v;events=events+1;
            rc=$fscanf(file,"%d %d",duration,v);
        end
        $fclose(file);
        $display("PASS: events=%0d short_5_to_15=%0d max_pulse_Q8=%0d max_reference_error_Q8=%f",
                 events,pulses,max_pulse,max_error);
        $finish;
    end
endmodule
