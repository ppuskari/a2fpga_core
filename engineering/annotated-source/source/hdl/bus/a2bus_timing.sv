// EDU: EDUCATIONAL READING COPY - NOT A BUILD TARGET
// EDU: Baseline: 83b407a5c2a4d93fc513930e039e699ea4886719
// EDU: Original path: hdl/bus/a2bus_timing.sv
// EDU: Original blob: 7f7facc275dbb69bd07a2a02b5259e6bb45de2d9
// EDU: Remove only EDU-marked lines to recover the original fetched source.
// EDU: Synchronize Apple phase, Q3 and 7 MHz signals into the logic clock and generate edge enables.
// EDU: Selecting cdc_denoise trades additional latency for resistance to glitches; sample timing must
// EDU: account for that delay. These are clock-enable strobes for synchronous logic, not new unconstrained
// EDU: clocks for arbitrary peripheral state machines.
// EDU: Original code and notices follow.
module a2bus_timing #(
    parameter int CLOCK_SPEED_HZ = 54_000_000,                      // 18.52 ns
    parameter int APPLE_HZ = 14_318_181,
    parameter bit ENABLE_DENOISE = 0                                // 0 = use cdc, 1 = use cdc_denoise
) (
    input  clk_logic_i,
    input  a2_phi1_i,
    input  a2_q3_i,
    input  a2_7M_i,

    output phi0_o,
    output phi0_posedge_o,
    output phi0_negedge_o,

    output phi1_o,
    output phi1_posedge_o,
    output phi1_negedge_o,

    output q3_o,
    output q3_posedge_o,
    output q3_negedge_o,

    output clk_7M_o,
    output clk_7M_posedge_o,
    output clk_7M_negedge_o,

    output clk_14M_posedge_o
);

    generate
        if (ENABLE_DENOISE) begin : gen_denoise
            // Use cdc_denoise for systems that need additional noise filtering
            // This adds latency but improves signal stability
            cdc_denoise cdc_phi0 (
                .clk(clk_logic_i),
                .i(~a2_phi1_i),
                .o(phi0_o),
                .o_n(),
                .o_posedge(phi0_posedge_o),
                .o_negedge(phi0_negedge_o)
            );

            cdc_denoise cdc_phi1 (
                .clk(clk_logic_i),
                .i(a2_phi1_i),
                .o(phi1_o),
                .o_n(),
                .o_posedge(phi1_posedge_o),
                .o_negedge(phi1_negedge_o)
            );

            cdc_denoise cdc_q3 (
                .clk(clk_logic_i),
                .i(a2_q3_i),
                .o(q3_o),
                .o_n(),
                .o_posedge(q3_posedge_o),
                .o_negedge(q3_negedge_o)
            );

            cdc_denoise cdc_7M (
                .clk(clk_logic_i),
                .i(a2_7M_i),
                .o(clk_7M_o),
                .o_n(),
                .o_posedge(clk_7M_posedge_o),
                .o_negedge(clk_7M_negedge_o)
            );
        end else begin : gen_no_denoise
            // Use basic cdc for lower latency
            cdc cdc_phi0 (
                .clk(clk_logic_i),
                .i(~a2_phi1_i),
                .o(phi0_o),
                .o_n(),
                .o_posedge(phi0_posedge_o),
                .o_negedge(phi0_negedge_o)
            );

            cdc cdc_phi1 (
                .clk(clk_logic_i),
                .i(a2_phi1_i),
                .o(phi1_o),
                .o_n(),
                .o_posedge(phi1_posedge_o),
                .o_negedge(phi1_negedge_o)
            );

            cdc cdc_q3 (
                .clk(clk_logic_i),
                .i(a2_q3_i),
                .o(q3_o),
                .o_n(),
                .o_posedge(q3_posedge_o),
                .o_negedge(q3_negedge_o)
            );

            cdc cdc_7M (
                .clk(clk_logic_i),
                .i(a2_7M_i),
                .o(clk_7M_o),
                .o_n(),
                .o_posedge(clk_7M_posedge_o),
                .o_negedge(clk_7M_negedge_o)
            );
        end
    endgenerate

    assign clk_14M_posedge_o = clk_7M_posedge_o | clk_7M_negedge_o;

endmodule
