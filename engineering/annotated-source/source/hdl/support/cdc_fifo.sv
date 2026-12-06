// EDU: EDUCATIONAL READING COPY - NOT A BUILD TARGET
// EDU: Baseline: 83b407a5c2a4d93fc513930e039e699ea4886719
// EDU: Original path: hdl/support/cdc_fifo.sv
// EDU: Original blob: 0dfc8636fe7781b1e07c8ed8849b01f8c30868aa
// EDU: Remove only EDU-marked lines to recover the original fetched source.
// EDU: Despite the historical name, this module is a same-clock shift delay: every edge shifts a WIDTH-bit
// EDU: word through DEPTH registers. It has no full/empty/handshake and is not an asynchronous FIFO. Use it
// EDU: only where a fixed latency pipeline is intended.
// EDU: Original code and notices follow.
module cdc_fifo 
#(
    parameter WIDTH = 8,
    parameter DEPTH = 3
)
(
    input  clk,
    input  [WIDTH-1:0] i,
    output [WIDTH-1:0] o
);

    reg [WIDTH-1:0] fifo[DEPTH-1:0] /*synthesis syn_keep=1*/;

    always @(posedge clk) begin
        // Shift the FIFO contents
        fifo <= {fifo[DEPTH-2:0], i};
    end

    // Output the last element in the FIFO
    assign o   = fifo[DEPTH-1];

endmodule
