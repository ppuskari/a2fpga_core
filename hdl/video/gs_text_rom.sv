// Enhanced framebuffer only. Input is the effective character after flash
// and ALTCHAR selection. Preserve the stock synchronous one-cycle ROM read.
module gs_text_rom (
    input wire clk, gs,
    input wire [2:0] language,
    input wire [10:0] addr,
    output wire [7:0] dots
);
    reg [7:0] rom [0:2047];
    initial $readmemh("gs_text.hex", rom);
    wire [7:0] code = addr[10:3];
    wire mouse = code[7:5] == 3'b010;
    // $00..1f, $80..9f and $c0..df all have the same printable key.
    wire [6:0] key = {code[6] | !code[5], code[5:0]};
    // Bank 0 contains the two IIgs MouseText substitutions only. Use a
    // non-matching key for ordinary F/G and all non-GS accesses.
    wire [9:0] lookup = !gs ? 10'd0 :
                         mouse ? {3'd0, code[6:0]} :
                         language == 0 ? 10'd0 : {language, key};
    reg [7:0] slot;
    always @* begin
        case (lookup)
`include "video/gs_text_map.svh"
            // The redundant $80..9f range is now the replacement pool.
            default: slot = code[7:5] == 3'b100 ? (code | 8'h40) : code;
        endcase
    end
    reg [7:0] raw;
    reg inverse;
    always @(posedge clk) begin
        raw <= rom[{slot, addr[2:0]}];
        inverse <= !code[7] && !mouse && slot[7];
    end
    assign dots = raw ^ {8{!inverse}};
endmodule
