// EDU: EDUCATIONAL READING COPY - NOT A BUILD TARGET
// EDU: Baseline: 83b407a5c2a4d93fc513930e039e699ea4886719
// EDU: Original path: hdl/slots/slotmaker.sv
// EDU: Original blob: 968660d41870d7a922aef3ba4d00eb739e227c7d
// EDU: Remove only EDU-marked lines to recover the original fetched source.
// EDU: Split DEVSEL/IOSEL selection is a compact address-routing table. Apple slots have a 16-byte device
// EDU: window ($C080+16*s), a 256-byte I/O/ROM window ($C000+256*s) and shared expansion $C800-$CFFF. One
// EDU: packed byte per slot uses high nibble for IOSEL and low for DEVSEL; high F means no IOSEL, zero is
// EDU: empty, legacy low-only IDs still decode. Example 0x25 => MB ID 2 in C4xx and Uthernet ID 5 in C0Cx
// EDU: for slot 4. With SPLIT_MAP=0 other board variants retain the old behavior. Staging and active maps
// EDU: separate configuration from use; a reconfigure strobe publishes the full table in one logic cycle,
// EDU: followed by an enable scan. That prevents partially written maps from becoming bus responders.
// EDU: Device and ROM select obey M2SEL and internal ROM flags. Expansion ownership is handled per
// EDU: peripheral, not a third independent map. A physical card may still conflict if it drives the same
// EDU: addresses; the FPGA cannot detect all such hardware automatically.
// EDU: Original code and original notices follow.
//
// Virtual slot controller for the A2FPGA
//
// (c) 2023,2024 Ed Anuff <ed@a2fpga.com> 
//
// Permission to use, copy, modify, and/or distribute this software for any
// purpose with or without fee is hereby granted, provided that the above
// copyright notice and this permission notice appear in all copies.
//
// THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
// WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
// MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
// ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
// WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
// ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
// OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
//
// Description:
//
// Enables the configuration and switching of virtual card slots in the A2FPGA
//

module slotmaker #(parameter bit SPLIT_MAP = 1'b0) (
    a2bus_if.slave a2bus_if,
    a2mem_if.slave a2mem_if,

    slotmaker_config_if.slotmaker cfg_if,

    slot_if.slotmaker slot_if
);

    //reg [7:0] slot_cards[0:7] = '{8'd0, 8'd3, 8'd0, 8'd0, 8'd2, 8'd0, 8'd0, 8'd5};

    reg [7:0] slot_cards[0:7];
	initial $readmemh("slots.hex", slot_cards);
    // Separate staging and active maps for Enhanced only. MCU readback
    // verifies staging writes; a single reconfig pulse publishes all
    // assignments together. Failed partial updates cannot change decode.
// EDU: Separate the eight active bytes from staging writes. The extra few registers are inexpensive
// EDU: relative to avoiding transient bus contention.
    reg [7:0] active_slots[0:7];
    initial $readmemh("slots.hex", active_slots);
    always @(posedge a2bus_if.clk_logic) begin
        if (SPLIT_MAP && cfg_if.reconfig)
            for (int k=0; k<8; k=k+1)
                active_slots[k] <= slot_cards[k];
    end



    //assign cfg_if.card_o = 8'd0;

    reg [7:0] card_o;
	always @(posedge a2bus_if.clk_logic) begin
		if (cfg_if.wr) begin 
            slot_cards[cfg_if.slot] <= cfg_if.card_i;
            card_o <= cfg_if.card_i;
        end else begin
            card_o <= slot_cards[cfg_if.slot];
        end 
	end
    assign cfg_if.card_o = card_o;

    // 1111 1100 0000 0000
    // 5432 1098 7654 3210

    // 1100 0000 1XXX ---- 
    // 1100 0000 1000 0000  $C080
    // 1100 0000 1111 1111  $C0FF

    localparam bit [8:0] SLOT_DEVICE_SPACE = 9'b1100_0000_1;

    // 1100 0XXX ---- ----
    // 1100 0001 0000 0000  $C100
    // 1100 0010 0000 0000  $C200
    // 1100 0111 1111 1111  $C7FF

    localparam bit [4:0] SLOT_IO_SPACE = 5'b1100_0;

    // 1100 1--- ---- ----
    // 1100 1000 0000 0000  $C800
    // 1100 1001 0000 0000  $C900
    // 1100 1111 1111 1111  $CFFF

    localparam bit [4:0] SLOT_C8_SPACE = 5'b1100_1;

    reg slot_config;
    reg [2:0] config_slot_sel;
    reg config_io_plane;

    // Packed high nibble IOSEL, low nibble DEVSEL; F means no IOSEL.
    // Legacy single-ID values are accepted for older MCU firmware.
// EDU: Decode packed versus legacy representation, selecting the nibble for the requested address plane and
// EDU: mapping unknown IDs to zero. Native/empty is pass-through, not a synthetic card.
    function automatic [7:0] owner(input [7:0] raw, input logic io_plane);
        reg [3:0] id;
        begin
            if (!SPLIT_MAP) owner = raw;
            else begin
                if (raw[7:4] == 0) begin
                    id = raw[3:0];
                    if (io_plane && (id == 4'd5 || id == 4'd8 || id == 4'd1)) id=0;
                end else id = io_plane ? raw[7:4] : raw[3:0];
                owner = (id > 8) ? 8'd0 : {4'b0,id};
            end
        end
    endfunction

    logic [2:0] slot_sel;
    logic dev_sel;
    logic io_sel;
    logic c8_sel;

    always_comb begin
        slot_sel = 3'd0;
        dev_sel = 1'b0;
        io_sel = 1'b0;
        c8_sel = 1'b0;

        if (slot_config) begin
            slot_sel = config_slot_sel;
        end else if ((a2bus_if.addr[15:7] == SLOT_DEVICE_SPACE) & !a2bus_if.m2sel_n) begin  // 0xC080 - 0xC0FF
            slot_sel = a2bus_if.addr[6:4];
            dev_sel = 1'b1;
        end else if ((a2bus_if.addr[15:11] == SLOT_IO_SPACE) & !a2bus_if.m2sel_n) begin // 0xC100 - 0xC7FF
            slot_sel = a2bus_if.addr[10:8];
            io_sel = 1'b1;
        end else if ((a2bus_if.addr[15:11] == SLOT_C8_SPACE) & !a2bus_if.m2sel_n) begin // 0xC800 - 0xCFFF
            c8_sel = 1'b1;
        end 
    end

    reg [7:0] slot_card;
    always @(posedge a2bus_if.clk_logic) begin
        slot_card <= owner(SPLIT_MAP ? active_slots[slot_sel] : slot_cards[slot_sel],
                           slot_config ? config_io_plane : io_sel);
    end

    reg [31:0] slot_config_data;
    wire card_enable = slot_config & |slot_card;
    reg config_data_ready;

    reg reconfig_prev;
// EDU: Detect a rising configuration pulse. The scan visits DEVSEL slots then IOSEL slots, but does not
// EDU: revisit slot zero (which clears peripheral enable latches).
    wire reconfig_req = cfg_if.reconfig & !reconfig_prev;

    always @(posedge a2bus_if.clk_logic) begin
        if (!a2bus_if.system_reset_n | reconfig_req) begin
            slot_config <= 1'b1;
            config_slot_sel <= 3'b0;
            config_io_plane <= 1'b0;
            slot_config_data <= 'h0;
            config_data_ready <= 1'b0;
        end else begin
            reconfig_prev <= cfg_if.reconfig;
            if (slot_config) begin
                config_data_ready <= !config_data_ready;
                if (config_data_ready) begin
                    config_slot_sel <= config_slot_sel + 3'b1;
                    if (config_slot_sel == 3'd7) begin
                        if (SPLIT_MAP && !config_io_plane) begin
                            // Clear all cards exactly once, at slot zero.
                            config_slot_sel <= 3'd1;
                            config_io_plane <= 1'b1;
                        end else begin
                            slot_config <= 1'b0;
                            config_slot_sel <= 3'b0;
                            config_io_plane <= 1'b0;
                            slot_config_data <= 'h0;
                        end
                    end
                end
            end
        end
    end

    logic disabled;
    logic slot_ioselect_n;
    logic slot_devselect_n;
    logic slot_iostrobe_n;

    always_comb begin
        disabled = slot_card == 8'd0;
        slot_devselect_n = disabled | !dev_sel;
        slot_ioselect_n = disabled | a2mem_if.INTCXROM | !io_sel;
        slot_iostrobe_n = a2mem_if.INTCXROM | a2mem_if.INTC8ROM | !c8_sel;
    end

    assign slot_if.slot = slot_sel;
    assign slot_if.card_id = slot_card;
    assign slot_if.io_select_n = slot_ioselect_n;
    assign slot_if.dev_select_n = slot_devselect_n;
    assign slot_if.io_strobe_n = slot_iostrobe_n;
    assign slot_if.config_select_n = !(slot_config & config_data_ready);
    assign slot_if.card_config = slot_config_data;
    assign slot_if.card_enable = card_enable;

endmodule

