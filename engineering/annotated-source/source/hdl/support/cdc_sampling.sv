// EDU: EDUCATIONAL READING COPY - NOT A BUILD TARGET
// EDU: Baseline: 83b407a5c2a4d93fc513930e039e699ea4886719
// EDU: Original path: hdl/support/cdc_sampling.sv
// EDU: Original blob: d68c8670e6e49883555e1605cd806a34f01ba165
// EDU: Remove only EDU-marked lines to recover the original fetched source.
// EDU: Register in the fast domain, then two sampling registers in the slow domain. This reduces
// EDU: metastability risk for a slowly changing signal. For a multi-bit word, two independent flip-flop
// EDU: stages alone do not guarantee a coherent transaction; this design relies on the relevant data
// EDU: stability/clock relationship. Do not substitute it for a request/ack or asynchronous FIFO for
// EDU: arbitrary changing buses.
// EDU: Original code and notices follow.
module cdc_sampling #(
    parameter WIDTH = 8
)(
    input  clk_fast,
    input  clk_slow,
    input  rst_n,
    input  [WIDTH-1:0] data_in,
    output reg [WIDTH-1:0] data_out
);

    // Register in fast domain to avoid metastability on data
    reg [WIDTH-1:0] data_reg;
    always @(posedge clk_fast or negedge rst_n) begin
        if (!rst_n)
            data_reg <= {WIDTH{1'b0}};
        else
            data_reg <= data_in;
    end

    // Two-FF synchronizer in slow domain
    reg [WIDTH-1:0] sync_ff1, sync_ff2;
    always @(posedge clk_slow or negedge rst_n) begin
        if (!rst_n) begin
            sync_ff1 <= {WIDTH{1'b0}};
            sync_ff2 <= {WIDTH{1'b0}};
        end else begin
            sync_ff1 <= data_reg;  // May be metastable
            sync_ff2 <= sync_ff1;  // Stable after this stage
        end
    end

    assign data_out = sync_ff2;

endmodule