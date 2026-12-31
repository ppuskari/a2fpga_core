//
// IIgs GLU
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
// The GLU interfaces the Ensoniq DOC5503 sound chip to the Apple II bus
//

module sound_glu #(
    parameter bit ENABLE = 1'b1,
    // Exclusive DOC owner: 0 = original GS GLU; 1 = MB-DOC bridge.
    // ENABLE remains asserted in MB mode for DOC waveform fetches.
    parameter bit MB_DOC_MODE = 1'b0,
    parameter bit MONO_MIX = 1'b0, // If true, mono mix is used instead of stereo
    parameter bit USE_BSRAM = 1'b0, // If true, use on-chip BSRAM instead of DDR3 for sound RAM

    // Enables the explicit A2FPGA 128K extension protocol. Even when this
    // parameter is true, reset enters native IIgs-compatible locked mode.
    parameter bit ENABLE_128K_EXTENSION = 1'b0,
    parameter bit ENABLE_MB_EXTERNAL_BANK = 1'b0,
    parameter bit ENABLE_MB_128K_BANKS = 1'b0
) (
    a2bus_if.slave a2bus_if,
    // Enhanced-board-only boot personality. Older native GS builds compile
    // MB_DOC_MODE=0 and retain their original Sound GLU behavior.
    input logic [1:0] audio_mode_i,
    input logic [1:0] mb_instrument_bank_i, // 0=embedded, 1/2=external
    input logic [1:0] mb_instrument_profile_i, // 0=auto, 1=sustain, 2=no release
    input logic       native_slot_sel_i,
    input logic       stream_lease_i,
    input logic [22:0] stream_base_i,stream_size_i,
    output wire stream_drained_o,

    // Mockingboard bridge host commands. Synchronous to clk_logic.
    // Address/data must remain valid with the write strobe; the
    // DOC core captures them on the asserted chip-select edge.
    // Not yet driven by the bridge in P1 (tied low by top.sv).
    input  logic       mb_doc_wr_i,
    input  logic [7:0] mb_doc_addr_i,
    input  logic [7:0] mb_doc_data_i,

    // Exclusive MB-DOC waveform preload uses the existing GLU
    // SDRAM write port; DOC oscillator fetch stays on DOC_MEM_PORT.
    input  logic        mb_ram_wr_i,
    input  logic [20:0] mb_ram_addr_i,
    input  logic [31:0] mb_ram_data_i,
    input  logic [3:0]  mb_ram_byte_en_i,
    output logic        mb_ram_ready_o,

    output [7:0] data_o,
    output rd_en_o,

    output [15:0] audio_l_o,
    output [15:0] audio_r_o,

output [7:0] debug_osc_en_o,
output [1:0] debug_osc_mode_o[8],

// Existing oscillator 0-7 HALT output.
// Retained temporarily for compatibility.
output [7:0] debug_osc_halt_o,

// Complete live HALT state for all 32 oscillators.
//
//   bits 31:24 = oscillators  0-7
//   bits 23:16 = oscillators  8-15
//   bits 15:8  = oscillators 16-23
//   bits 7:0   = oscillators 24-31
output [31:0] debug_osc_halt_all_o,

output [7:0] debug_halt_event_o,
    output [7:0] debug_halt_wtp_o,
    output [7:0] debug_halt_rts_o,
output [7:0] debug_swap_ca_o,

output [1:0] debug_mb_run_o,
output [10:0] debug_mb_run_detail_o,
output [7:0] debug_host_ctrl_osc_o,
output [7:0] debug_host_ctrl_data_o,
output [7:0] debug_internal_ctrl_event_o,
output [7:0] debug_internal_ctrl_data_o,

// Completed DOC mixer saturation diagnostic.
output [7:0] debug_mix_clip_o,

// One-second DOC clipping histories, newest 125 ms slice in bit 0.
output [7:0] debug_mix_clip_history_left_o,
output [7:0] debug_mix_clip_history_right_o,
output [7:0] debug_mix_clip_history_mono_o,

// DOC oscillator and mixer activity from the last completed 125 ms slice.
output [31:0] debug_nonzero_osc_activity_o,
output [31:0] debug_mixer_osc_activity_o,
output [15:0] debug_channel_activity_o,

// One-second histories of nonzero completed left/right DOC mixes.
output [7:0] debug_left_nonzero_history_o,
output [7:0] debug_right_nonzero_history_o,

// DOC waveform-read diagnostics. Each byte is a stable, saturating count
// from the last completed 125 ms interval.
output [7:0] debug_mem_overlap_count_o,
output [7:0] debug_mem_timeout_count_o,
output [7:0] debug_mem_late_count_o,

// Current Sound GLU control register at $C03C.
//
// The low hexadecimal digit is the native IIgs
// global-volume setting:
//
//   $0 = lowest
//   $F = highest
output [7:0] debug_sound_control_o,

// A2FPGA 128K protocol status:
//
//   $00 = extension is not compiled into this instance
//   $10 = protocol version 1, locked
//   $11 = protocol version 1, unlocked, bank 1 not yet populated
//   $13 = protocol version 1, unlocked, bank 1 populated
output [7:0] debug_128k_status_o,

    mem_port_if.client glu_mem_if,
    mem_port_if.client doc_mem_if,

    output [7:0] glu_wq_drops_o,
    output wire native_transport_busy_o
    
);

    reg [7:0] sound_control_r;      // Sound Control Register
    reg [7:0] sound_data_r;         // Sound Data Register 
    reg [7:0] sound_ptr_lo_r;       // Sound Pointer Lo Register
    reg [7:0] sound_ptr_hi_r;       // Sound Pointer Hi Register

    // A IIgs retains the existing native GS snoop until an explicit slot
    // GLU/transport write claims the virtual DOC. Merely probing DOC V1
    // must not disturb the native path. Non-GS timing is unchanged.
    wire slot_direct_cap_w = MB_DOC_MODE && !USE_BSRAM;
    logic gs_slot_session_r;
    wire [7:0] native_status_w, native_read_w, native_drops_w;
    wire [15:0] native_done_w;
    wire native_queue_busy_w;
    reg native_read_req_r, native_clear_r;
    reg native_pair_assist_r;
    reg native_stream_enable_r;
    reg [16:0] native_byte_addr_r;
    wire [7:0] native_stream_status_w;
    wire native_stream_wave_w;
    wire [22:0] native_stream_addr_w;
    wire native_stream_live_w = slot_direct_w && native_owner_w && native_stream_enable_r && stream_lease_i;
    // Stream pool is read-only through the DOC oscillator port. Host RAM
    // transfers always address the original resident DOC bank.
    wire [16:0] native_transfer_addr_w = {sound_ram_bank_w,sound_ptr_hi_r,sound_ptr_lo_r};
    wire stream_ext_write_w = ENABLE && native_stream_live_w && sd_sel_w &&
        a2bus_if.data_in_strobe && !a2bus_if.rw_n && access_doc_w &&
        sound_ptr_hi_r==8'h00 && sound_ptr_lo_r>=8'he7 && sound_ptr_lo_r<=8'hf1;
    wire stream_descriptor_wr_w=stream_ext_write_w;
    assign native_transport_busy_o = native_queue_busy_w;
    localparam [15:0] SOUND_CONTROL_ADDR = 16'hC03C;
    localparam [15:0] SOUND_DATA_ADDR = 16'hC03D;
    localparam [15:0] SOUND_PTR_LO_ADDR = 16'hC03E;
    localparam [15:0] SOUND_PTR_HI_ADDR = 16'hC03F;

    // Exactly one DOC owner at a time: Enhanced uses the MB translator;
    // Native and Shared use native CPU GLU accesses. Original leaves DOC idle.
    wire mb_owner_w = MB_DOC_MODE && (audio_mode_i == 2'd0);
    wire native_owner_w = !MB_DOC_MODE || (audio_mode_i[1]);
    // IIgs slot owner: claim on a selected writable GLU/transport register,
    // including the first write itself. Release on Apple reset or leaving
    // Native/Shared. The physical IIgs DOC is not intercepted by this logic.
    wire gs_slot_claim_w = ENABLE && slot_direct_cap_w && native_owner_w &&
        a2bus_if.sw_gs && native_slot_sel_i &&
        a2bus_if.data_in_strobe && !a2bus_if.rw_n &&
        ((a2bus_if.addr[3:2] == 2'b00) || (a2bus_if.addr[3:0] == 4'hA));
    always_ff @(posedge a2bus_if.clk_logic) begin
        if (!a2bus_if.system_reset_n || !a2bus_if.sw_gs || !native_owner_w)
            gs_slot_session_r <= 1'b0;
        else if (gs_slot_claim_w)
            gs_slot_session_r <= 1'b1;
    end
    wire slot_direct_w = slot_direct_cap_w &&
        (!a2bus_if.sw_gs || gs_slot_session_r || gs_slot_claim_w);
    // Preserve original $C03C-$C03F decoding unless a IIgs slot session
    // owns the FPGA DOC. GS sound register reads never drive the FPGA bus.
    wire native_gs_sel_w = ENABLE && native_owner_w &&
        (!MB_DOC_MODE || (a2bus_if.sw_gs && !gs_slot_session_r)) &&
        a2bus_if.phi0 && !a2bus_if.m2sel_n &&
        (a2bus_if.addr[15:2] == SOUND_CONTROL_ADDR[15:2]);
    // All hosts can access the selected MB virtual slot's $C0n0-$C0n3.
    wire native_slot_glu_sel_w = ENABLE && MB_DOC_MODE && native_owner_w &&
        native_slot_sel_i && (a2bus_if.addr[3:2] == 2'b00);
    wire glu_sel_w = native_gs_sel_w || native_slot_glu_sel_w;
    // sound control register is at $C03C
    wire sc_sel_w = glu_sel_w & (a2bus_if.addr[1:0] == 2'b00);
    // sound data register is at $C03D
    wire sd_sel_w = glu_sel_w & (a2bus_if.addr[1:0] == 2'b01);
    // address pointer lo register is at $C03E
    wire spl_sel_w = glu_sel_w & (a2bus_if.addr[1:0] == 2'b10);
    // address pointer hi register is at $C03F
    wire sph_sel_w = glu_sel_w & (a2bus_if.addr[1:0] == 2'b11);

 // all accesses are to the dedicated sound RAM
wire access_ram_w = sound_control_r[6];

// all accesses are to the DOC
wire access_doc_w = ~access_ram_w;

// auto increment address pointer
wire auto_inc_w = sound_control_r[5];

// Extension state. Both flags clear on system reset and explicit relock.
logic sound_128k_unlocked_r;
logic sound_128k_enable_r; // Bank 1 has received waveform data.
logic [2:0] sound_128k_key_state_r;

// Bit 4 selects the upload bank only after the explicit protocol unlock.
// While locked it is ignored exactly like the reserved native-IIgs bit.
wire sound_ram_bank_w =
    sound_128k_unlocked_r && sound_control_r[4];

// Volume control, 0 is lowest and 15 is highest.
wire [3:0] volume_w =
    sound_control_r[3:0];

// Display the complete $C03C register.
// The low hexadecimal digit is the volume.
assign debug_sound_control_o =
    sound_control_r;

    // Native slot reads are now driven onto the Apple II bus. Native IIgs
    // $C03C reads on unrelated boards remain unchanged (historically off).
    assign rd_en_o = MB_DOC_MODE && native_owner_w &&
        native_slot_sel_i && a2bus_if.rw_n;

    logic [7:0] doc_data_o_w;
    logic [7:0] doc_shadow_q;
    logic [7:0] doc_shadow [0:255];
    // One 2KB readback mirror, BSRAM-friendly synchronous read port.
    // It reflects CPU register writes; live DOC status is separately exposed.
    // The real DOC resets on Apple /RES; scrub this mirror on each reset too.
    generate if (MB_DOC_MODE) begin : gen_doc_shadow
        integer init_idx;
        logic [7:0] scrub_ptr_r;
        logic scrub_active_r;
        initial begin
            for (init_idx = 0; init_idx < 256; init_idx = init_idx + 1)
                doc_shadow[init_idx] = 8'h00;
        end
        always_ff @(posedge a2bus_if.clk_logic) begin
            if (!a2bus_if.system_reset_n) begin
                doc_shadow_q <= 8'h00;
                scrub_ptr_r <= 8'h00;
                scrub_active_r <= 1'b1;
            end else begin
                doc_shadow_q <= doc_shadow[sound_ptr_lo_r];
                if (scrub_active_r) begin
                    doc_shadow[scrub_ptr_r] <= 8'h00;
                    scrub_ptr_r <= scrub_ptr_r + 1'b1;
                    if (scrub_ptr_r == 8'hFF)
                        scrub_active_r <= 1'b0;
                end else if (doc_host_wr_w && !mb_owner_w) begin
                    doc_shadow[doc_host_addr_w] <= doc_host_data_w;
                end
            end
        end
    end else begin : gen_no_shadow
        always_comb doc_shadow_q = doc_data_o_w;
    end endgenerate

    wire [7:0] native_reg_data_w =
        native_stream_live_w && sound_ptr_hi_r==0 && sound_ptr_lo_r==8'hf1 ? native_stream_status_w :
        (sound_ptr_lo_r == 8'hE1) ? debug_osc_en_o : doc_shadow_q;
    wire [7:0] glu_reg_data_w =
        (a2bus_if.addr[1:0] == 2'b00) ? sound_control_r :
        (a2bus_if.addr[1:0] == 2'b01) ?
            (access_ram_w ? sound_data_r :
             (MB_DOC_MODE ? native_reg_data_w : doc_data_o_w)) :
        (a2bus_if.addr[1:0] == 2'b10) ? sound_ptr_lo_r :
        sound_ptr_hi_r;
    // Slot offsets 4-F are read-only identity/status, not GS aliases.
    assign data_o = (MB_DOC_MODE && native_slot_sel_i &&
                     a2bus_if.addr[3:2] != 2'b00) ?
        (a2bus_if.addr[3:0] == 4'h4 ? 8'h44 :   // 'D'
         a2bus_if.addr[3:0] == 4'h5 ? 8'h4F :   // 'O'
         a2bus_if.addr[3:0] == 4'h6 ? 8'h43 :   // 'C'
         a2bus_if.addr[3:0] == 4'h7 ? 8'h11 :   // v1, register mirror
         a2bus_if.addr[3:0] == 4'h8 ? {6'b101000, audio_mode_i} :
         a2bus_if.addr[3:0] == 4'h9 ? (debug_128k_status_o |
            (slot_direct_cap_w ? {1'b1,native_stream_enable_r,1'b1,1'b0,native_pair_assist_r,1'b1,2'b00} : 8'h00)) :
         slot_direct_cap_w && a2bus_if.addr[3:0] == 4'hA ? native_status_w :
         slot_direct_cap_w && a2bus_if.addr[3:0] == 4'hB ? native_read_w :
         slot_direct_cap_w && a2bus_if.addr[3:0] == 4'hC ? native_drops_w :
         slot_direct_cap_w && a2bus_if.addr[3:0] == 4'hD ? 8'hD1 :
         slot_direct_cap_w && a2bus_if.addr[3:0] == 4'hE ? native_done_w[7:0] :
         slot_direct_cap_w && a2bus_if.addr[3:0] == 4'hF ? native_done_w[15:8] : 8'h00) :
        glu_reg_data_w;

    // write only for a2fpga, will need to implement reads at alternate address
    // and for future standalone IIgs core
    // DOC memory is at 0x4_0000/8 or 0x1_0000/32
reg [20:0] glu_mem_addr_r;
reg glu_mem_wr_r;
reg [3:0] glu_mem_byte_en_r;

// The extension uses otherwise-unused DOC register addresses $E2-$E6.
// Software writes the ASCII key "A2FP" to $E2-$E5 followed by a command
// byte at $E6. Command $01 unlocks and command $00 relocks. Any mismatched
// DOC/Sound-RAM data write abandons a partial key.
localparam [7:0] EXT_KEY_ADDR_0 = 8'hE2;
localparam [7:0] EXT_KEY_ADDR_1 = 8'hE3;
localparam [7:0] EXT_KEY_ADDR_2 = 8'hE4;
localparam [7:0] EXT_KEY_ADDR_3 = 8'hE5;
localparam [7:0] EXT_COMMAND_ADDR = 8'hE6;

localparam [7:0] EXT_KEY_DATA_0 = 8'h41; // A
localparam [7:0] EXT_KEY_DATA_1 = 8'h32; // 2
localparam [7:0] EXT_KEY_DATA_2 = 8'h46; // F
localparam [7:0] EXT_KEY_DATA_3 = 8'h50; // P

localparam [7:0] EXT_COMMAND_LOCK = 8'h00;
localparam [7:0] EXT_COMMAND_UNLOCK = 8'h01;

wire extension_addr_w =
    (sound_ptr_hi_r == 8'h00) &&
    (sound_ptr_lo_r >= EXT_KEY_ADDR_0) &&
    (sound_ptr_lo_r <= EXT_COMMAND_ADDR);

assign debug_128k_status_o =
    ENABLE_128K_EXTENSION ?
        {4'h1, 2'b00, sound_128k_enable_r,
         sound_128k_unlocked_r} :
        8'h00;

    assign mb_ram_ready_o =
        mb_owner_w && !USE_BSRAM && glu_mem_if.ready;

    // GLU mem_if driven to DDR3 when USE_BSRAM=0, idle when USE_BSRAM=1
    generate
        if (USE_BSRAM) begin : gen_glu_idle
            assign native_queue_busy_w=1'b0;
            assign native_status_w=8'h00;
            assign native_read_w=8'h00;
            assign native_drops_w=8'h00;
            assign native_done_w=16'h0000;
            assign glu_wq_drops_o = 8'd0;
            assign glu_mem_if.rd = '0;
            assign glu_mem_if.wr = '0;
            assign glu_mem_if.addr = '0;
            assign glu_mem_if.data = '0;
            assign glu_mem_if.byte_en = '0;
            assign glu_mem_if.burst = 1'b0;
        end else if (MB_DOC_MODE) begin : gen_glu_direct
            wire q_wr,q_rd;
            wire [20:0] q_addr;
            wire [31:0] q_data;
            wire [3:0] q_be;
            native_doc_transport transport (
                .clk(a2bus_if.clk_logic), .rst_n(a2bus_if.system_reset_n),
                .push_write(slot_direct_w && native_owner_w && glu_mem_wr_r),
                .push_read(slot_direct_w && native_owner_w && native_read_req_r),
                .clear(native_clear_r),
                .byte_addr(native_byte_addr_r), .byte_data(sound_data_r),
                .busy(native_queue_busy_w), .status(native_status_w),
                .read_data(native_read_w), .drops(native_drops_w),
                .completed(native_done_w),
                .port_available(!mb_owner_w && glu_mem_if.available),
                .port_ready(!mb_owner_w && glu_mem_if.ready),
                .port_q(glu_mem_if.q), .port_wr(q_wr), .port_rd(q_rd),
                .port_addr(q_addr), .port_data(q_data), .port_be(q_be)
            );
            assign glu_wq_drops_o = native_drops_w;
            assign glu_mem_if.addr = mb_owner_w ? mb_ram_addr_i :
                                      slot_direct_w ? q_addr : glu_mem_addr_r;
            assign glu_mem_if.wr = mb_owner_w ? mb_ram_wr_i :
                                    slot_direct_w ? q_wr : glu_mem_wr_r;
            assign glu_mem_if.rd = !mb_owner_w && slot_direct_w && q_rd;
            assign glu_mem_if.byte_en = mb_owner_w ? mb_ram_byte_en_i :
                                         slot_direct_w ? q_be : glu_mem_byte_en_r;
            assign glu_mem_if.data = mb_owner_w ? mb_ram_data_i :
                slot_direct_w ? q_data : {4{a2bus_if.data}};
            assign glu_mem_if.burst = 1'b0;
        end else begin : gen_glu_ddr3
            assign native_queue_busy_w=1'b0;
            assign native_status_w=8'h00;
            assign native_read_w=8'h00;
            assign native_drops_w=8'h00;
            assign native_done_w=16'h0000;
            // Sound-RAM uploads arrive as back-to-back 1 MHz bus writes
            // (auto-increment data register). The controller port serves one
            // request at a time, and re-pulsing while a request is still
            // queued replaces it — so under memory contention (framebuffer /
            // storage traffic) a slow write dropped the next sample byte,
            // audible as corrupted waveforms. Queue write jobs in a small
            // FIFO and drain one at a time instead. This also latches the
            // write data, which was previously combinational off the bus.
            localparam GQ_DEPTH = 8;
            reg [20:0] gq_addr_r [GQ_DEPTH-1:0];
            reg [31:0] gq_data_r [GQ_DEPTH-1:0];
            reg [3:0]  gq_be_r   [GQ_DEPTH-1:0];
            reg [$clog2(GQ_DEPTH)-1:0] gq_wp_r, gq_rp_r;
            reg [$clog2(GQ_DEPTH):0]   gq_cnt_r;
            reg gq_wr_r;
            reg [7:0] gq_drop_cnt_r;
            assign glu_wq_drops_o = gq_drop_cnt_r;

            wire gq_room_w = (gq_cnt_r < ($clog2(GQ_DEPTH)+1)'(GQ_DEPTH));
            wire gq_push_w = glu_mem_wr_r && gq_room_w;
            wire gq_pop_w = gq_wr_r && glu_mem_if.ready;

            always_ff @(posedge a2bus_if.clk_logic) begin
                if (!a2bus_if.system_reset_n) begin
                    gq_wp_r  <= '0;
                    gq_rp_r  <= '0;
                    gq_cnt_r <= '0;
                    gq_wr_r  <= 1'b0;
                    gq_drop_cnt_r <= 8'd0;
                end else begin
                    if (gq_push_w) begin
                        gq_addr_r[gq_wp_r] <= glu_mem_addr_r;
                        gq_data_r[gq_wp_r] <= {a2bus_if.data, a2bus_if.data,
                                               a2bus_if.data, a2bus_if.data};
                        gq_be_r[gq_wp_r]   <= glu_mem_byte_en_r;
                        gq_wp_r            <= gq_wp_r + 1'b1;
                    end
                    if (glu_mem_wr_r && !gq_room_w)
                        gq_drop_cnt_r <= gq_drop_cnt_r + 8'd1;
                    gq_cnt_r <= gq_cnt_r + ($clog2(GQ_DEPTH)+1)'(gq_push_w)
                                         - ($clog2(GQ_DEPTH)+1)'(gq_pop_w);

                    // Hold wr until the completion pulse; one dead cycle
                    // between jobs gives the controller a fresh edge.
                    if (gq_wr_r) begin
                        if (glu_mem_if.ready) begin
                            gq_wr_r <= 1'b0;
                            gq_rp_r <= gq_rp_r + 1'b1;
                        end
                    end else if (gq_cnt_r != 0) begin
                        gq_wr_r <= 1'b1;
                    end
                end
            end

            assign glu_mem_if.rd = '0;
            assign glu_mem_if.wr = gq_wr_r;
            assign glu_mem_if.addr = gq_addr_r[gq_rp_r];
            assign glu_mem_if.data = gq_data_r[gq_rp_r];
            assign glu_mem_if.byte_en = gq_be_r[gq_rp_r];
            assign glu_mem_if.burst = 1'b0;
        end
    endgenerate

    reg doc_wr_r;
    reg doc_rd_r;
    reg [7:0] doc_addr_r;

    always_ff @(posedge a2bus_if.clk_logic) begin
        if (!a2bus_if.system_reset_n) begin
            glu_mem_wr_r <= 1'b0;
            native_read_req_r <= 1'b0;
            native_clear_r <= 1'b0;
            native_pair_assist_r <= 1'b0;
            native_stream_enable_r <= 1'b0;
            native_byte_addr_r <= 17'h0;
            glu_mem_addr_r <= 21'h0;
            glu_mem_byte_en_r <= 4'b1111;
            doc_wr_r <= 1'b0;
            doc_rd_r <= 1'b0;
            doc_addr_r <= 8'h00;
            sound_128k_enable_r <= 1'b0;
            sound_128k_unlocked_r <= 1'b0;
            sound_128k_key_state_r <= 3'd0;
            sound_control_r <= 8'h0F;
            sound_data_r <= 8'h00;
            sound_ptr_lo_r <= 8'h00;
            sound_ptr_hi_r <= 8'h00;
        end else begin
            glu_mem_wr_r <= 1'b0;
            native_read_req_r <= 1'b0;
            native_clear_r <= 1'b0;
            doc_wr_r <= 1'b0;
            doc_rd_r <= 1'b0;
            if (!slot_direct_w || !native_owner_w) begin
                native_pair_assist_r <= 1'b0;
                native_stream_enable_r <= 1'b0;
            end

            if (!stream_lease_i) native_stream_enable_r <= 1'b0;
            if (ENABLE && slot_direct_w && native_owner_w && native_slot_sel_i &&
                a2bus_if.addr[3:0] == 4'hA && a2bus_if.data_in_strobe && !a2bus_if.rw_n) begin
                native_byte_addr_r <= native_transfer_addr_w;
                native_read_req_r <= a2bus_if.data[0];
                native_clear_r <= a2bus_if.data[1] && !a2bus_if.data[0];
                if (a2bus_if.data == 8'h04) native_pair_assist_r <= 1'b1;
                if (a2bus_if.data == 8'h08) native_pair_assist_r <= 1'b0;
                if (a2bus_if.data == 8'h10 && stream_lease_i) native_stream_enable_r <= 1'b1;
                if (a2bus_if.data == 8'h20) begin
                    native_stream_enable_r <= 1'b0;
                end
            end else if (ENABLE && glu_sel_w &&
                a2bus_if.data_in_strobe &&
                !a2bus_if.rw_n) begin
                case (a2bus_if.addr[1:0])
                    2'b00: begin
                        sound_control_r <= a2bus_if.data;
                        sound_128k_key_state_r <= 3'd0;
                    end

                    2'b01: begin
                        sound_data_r <= a2bus_if.data;

                        if (access_ram_w) begin
                            // Native-compatible while locked: bit 4 is
                            // ignored and every upload targets bank 0.
                            glu_mem_wr_r <= 1'b1;
                            native_byte_addr_r <= native_transfer_addr_w;
                            sound_128k_key_state_r <= 3'd0;

                            if (sound_ram_bank_w)
                                sound_128k_enable_r <= 1'b1;

                            glu_mem_addr_r <= {
                                6'b000000,
                                sound_ram_bank_w,
                                sound_ptr_hi_r,
                                sound_ptr_lo_r[7:2]
                            };

                            glu_mem_byte_en_r <=
                                1'b1 << sound_ptr_lo_r[1:0];
                        end else if (access_doc_w) begin
                            if (stream_ext_write_w) begin
                                sound_128k_key_state_r <= 3'd0;
                            end else if (ENABLE_128K_EXTENSION &&
                                extension_addr_w) begin
                                // Consume extension commands instead of
                                // forwarding the unused $E2-$E6 addresses
                                // into the DOC core.
                                case (sound_128k_key_state_r)
                                    3'd0: begin
                                        if ((sound_ptr_lo_r ==
                                             EXT_KEY_ADDR_0) &&
                                            (a2bus_if.data ==
                                             EXT_KEY_DATA_0)) begin
                                            sound_128k_key_state_r <= 3'd1;
                                        end else begin
                                            sound_128k_key_state_r <= 3'd0;
                                        end
                                    end

                                    3'd1: begin
                                        if ((sound_ptr_lo_r ==
                                             EXT_KEY_ADDR_1) &&
                                            (a2bus_if.data ==
                                             EXT_KEY_DATA_1)) begin
                                            sound_128k_key_state_r <= 3'd2;
                                        end else begin
                                            sound_128k_key_state_r <= 3'd0;
                                        end
                                    end

                                    3'd2: begin
                                        if ((sound_ptr_lo_r ==
                                             EXT_KEY_ADDR_2) &&
                                            (a2bus_if.data ==
                                             EXT_KEY_DATA_2)) begin
                                            sound_128k_key_state_r <= 3'd3;
                                        end else begin
                                            sound_128k_key_state_r <= 3'd0;
                                        end
                                    end

                                    3'd3: begin
                                        if ((sound_ptr_lo_r ==
                                             EXT_KEY_ADDR_3) &&
                                            (a2bus_if.data ==
                                             EXT_KEY_DATA_3)) begin
                                            sound_128k_key_state_r <= 3'd4;
                                        end else begin
                                            sound_128k_key_state_r <= 3'd0;
                                        end
                                    end

                                    3'd4: begin
                                        sound_128k_key_state_r <= 3'd0;

                                        if (sound_ptr_lo_r ==
                                            EXT_COMMAND_ADDR) begin
                                            if (a2bus_if.data ==
                                                EXT_COMMAND_UNLOCK) begin
                                                sound_128k_unlocked_r <=
                                                    1'b1;
                                                sound_128k_enable_r <=
                                                    1'b0;
                                            end else if (a2bus_if.data ==
                                                         EXT_COMMAND_LOCK) begin
                                                sound_128k_unlocked_r <=
                                                    1'b0;
                                                sound_128k_enable_r <=
                                                    1'b0;
                                            end
                                        end
                                    end

                                    default:
                                        sound_128k_key_state_r <= 3'd0;
                                endcase
                            end else begin
                                // Ordinary DOC register write. It also
                                // invalidates any incomplete extension key.
                                doc_wr_r <= 1'b1;
                                doc_addr_r <= sound_ptr_lo_r;
                                sound_128k_key_state_r <= 3'd0;
                            end
                        end

                        if (auto_inc_w) begin
                            {sound_ptr_hi_r, sound_ptr_lo_r} <=
                                {sound_ptr_hi_r, sound_ptr_lo_r} + 1'd1;
                        end
                    end

                    2'b10:
                        sound_ptr_lo_r <= a2bus_if.data;

                    2'b11:
                        sound_ptr_hi_r <= a2bus_if.data;
                endcase
            end else if (ENABLE && glu_sel_w &&
                         a2bus_if.data_in_strobe &&
                         a2bus_if.rw_n &&
                         (a2bus_if.addr[1:0] == 2'b01)) begin
                // Read events must also reach DOC for its status semantics.
                if (access_doc_w) begin
                    doc_rd_r <= 1'b1;
                    doc_addr_r <= sound_ptr_lo_r;
                end
                if (auto_inc_w) begin
                    {sound_ptr_hi_r, sound_ptr_lo_r} <=
                        {sound_ptr_hi_r, sound_ptr_lo_r} + 1'd1;
                end
            end
        end
    end

    // DOC Memory Interface
    // All DOC logic in the sound module is clocked by clk_logic

wire [15:0] wave_addr_w;
wire wave_bank_w;

// Legacy 64K software always reads bank 0. RTS bit 6 gains meaning only
// after the extension is unlocked and bank 1 has received waveform data.
wire wave_bank_active_w =
    sound_128k_unlocked_r &&
    sound_128k_enable_r &&
    wave_bank_w;

wire doc_mem_rd_w;

    reg [1:0] doc_mem_offset_r;

    always_ff @(posedge a2bus_if.clk_logic) begin
        if (doc_mem_rd_w) begin
            doc_mem_offset_r <= native_stream_wave_w ? native_stream_addr_w[1:0] : wave_addr_w[1:0];
        end
    end

    reg [7:0] wave_data_r;
    reg wave_data_ready_r;
    wire doc_mem_response_event_w;

    generate
        if (USE_BSRAM) begin : gen_doc_bsram
            // Drive DDR3 DOC port idle
            assign doc_mem_if.wr = '0;
            assign doc_mem_if.rd = '0;
            assign doc_mem_if.data = '0;
            assign doc_mem_if.byte_en = '0;
            assign doc_mem_if.addr = '0;
            assign doc_mem_if.burst = 1'b0;

            // BSRAM instance for 64KB sound RAM
            wire [31:0] bsram_rd_data;
            wire        bsram_rd_valid;

            ensoniq_bsram ensoniq_bsram (
                .clk(a2bus_if.clk_logic),

                // Write port (GLU) - use registered signals from always_ff block
                .wr_en(glu_mem_wr_r),
                .wr_addr(glu_mem_addr_r[13:0]),
                .wr_data({sound_data_r, sound_data_r, sound_data_r, sound_data_r}),
                .wr_byte_en(glu_mem_byte_en_r),

                // Read port (DOC)
                .rd_en(ENABLE && doc_mem_rd_w),
                .rd_addr(wave_addr_w[15:2]),
                .rd_data(bsram_rd_data),
                .rd_valid(bsram_rd_valid)
            );

            // BSRAM read completes in 1 cycle (rd_valid is 1 cycle after rd_en)
            assign doc_mem_response_event_w =
                bsram_rd_valid;

            always_ff @(posedge a2bus_if.clk_logic) begin
                wave_data_ready_r <= 1'b0;
                if (bsram_rd_valid) begin
                    wave_data_r <= bsram_rd_data[8*doc_mem_offset_r +: 8];
                    wave_data_ready_r <= 1'b1;
                end
            end

        end else begin : gen_doc_ddr3
            // Original DDR3 path
            assign doc_mem_if.wr = '0;
            assign doc_mem_if.data = '0;
            assign doc_mem_if.byte_en = 4'b1111;
            // Relative to physical DOC base $040000. Legacy external A/B
            // occupy $060000/$070000 when the new mapping is disabled.
            wire external_bank_w = ENABLE_MB_EXTERNAL_BANK && mb_owner_w &&
                (mb_instrument_bank_i == 2'd1 || mb_instrument_bank_i == 2'd2);
            // New external 128KiB slots: byte $080000-$09FFFF and
            // $0A0000-$0BFFFF, relative to the DOC port base $040000.
            // Native bank unlock and physical $040000-$05FFFF unchanged.
            // Lease base is 512-byte aligned; low seven word bits need no adder.
            wire [13:0] stream_rel_base_w=stream_base_i[22:9]-14'h0200;
            wire [13:0] stream_hi_w=stream_rel_base_w+native_stream_addr_w[22:9];
            wire [20:0] stream_word_w={stream_hi_w,native_stream_addr_w[8:2]};
            assign doc_mem_if.addr = native_stream_wave_w ? stream_word_w :
                (ENABLE_MB_128K_BANKS && external_bank_w) ?
                {4'b0000,1'b1,(mb_instrument_bank_i == 2'd2),wave_bank_w,wave_addr_w[15:2]} :
                {5'b00000, external_bank_w,
                 external_bank_w ? (mb_instrument_bank_i == 2'd2) : wave_bank_active_w,
                 wave_addr_w[15:2]};
            assign doc_mem_if.rd = ENABLE && doc_mem_rd_w &&
                (!native_stream_wave_w || (native_stream_live_w && native_stream_addr_w<stream_size_i));
            assign doc_mem_if.burst = 1'b0;
            assign doc_mem_response_event_w =
                doc_mem_if.ready;

            always_ff @(posedge a2bus_if.clk_logic) begin
                wave_data_ready_r <= 1'b0;
                if (doc_mem_if.ready) begin
                    wave_data_r <= doc_mem_if.q[8*doc_mem_offset_r +: 8];
                    wave_data_ready_r <= 1'b1;
                end
            end
        end
    endgenerate

    // Release waits for the SDRAM port to have no pending operation. The
    // lease gate suppresses all new streamed reads before this ACK.
    assign stream_drained_o = !stream_lease_i && !native_stream_live_w && doc_mem_if.available && !doc_mem_if.rd;

    // Track ownership independently of the functional read path. This block
    // observes the existing request/response signals but does not gate, delay,
    // or otherwise modify them.
    //
    // overlap: a new DOC request arrived while an earlier read was outstanding
    // late:    a response arrived with no unique valid request owner
    // timeout: counted in doc5503 at the exact $80-silence substitution point
    wire debug_fetch_timeout_pulse_w;
    wire [7:0] debug_fetch_timeout_count_w;

    logic doc_read_outstanding_r;
    logic doc_read_owner_valid_r;

    wire doc_read_request_event_w =
        ENABLE && doc_mem_rd_w;
    wire doc_read_response_event_w =
        doc_mem_response_event_w;

    wire doc_read_overlap_event_w =
        doc_read_request_event_w &&
        doc_read_outstanding_r &&
        !doc_read_response_event_w &&
        !debug_fetch_timeout_pulse_w;

    wire doc_read_late_event_w =
        doc_read_response_event_w &&
        (debug_fetch_timeout_pulse_w ||
         !doc_read_outstanding_r ||
         !doc_read_owner_valid_r);

    always_ff @(posedge a2bus_if.clk_logic) begin
        if (!a2bus_if.system_reset_n) begin
            doc_read_outstanding_r <= 1'b0;
            doc_read_owner_valid_r <= 1'b0;
        end else begin
            // A delivered response or an oscillator-slot timeout ends the
            // current diagnostic ownership interval.
            if (doc_read_response_event_w ||
                debug_fetch_timeout_pulse_w) begin
                doc_read_outstanding_r <= 1'b0;
                doc_read_owner_valid_r <= 1'b0;
            end

            // A simultaneous completion/timeout closes the old interval;
            // the new request then becomes the unique owner. Otherwise a
            // request over an outstanding read makes ownership ambiguous.
            if (doc_read_request_event_w) begin
                doc_read_outstanding_r <= 1'b1;

                if (doc_read_outstanding_r &&
                    !doc_read_response_event_w &&
                    !debug_fetch_timeout_pulse_w) begin
                    doc_read_owner_valid_r <= 1'b0;
                end else begin
                    doc_read_owner_valid_r <= 1'b1;
                end
            end
        end
    end

    localparam int MEM_DIAG_SLICE_CYCLES =
        54_000_000 / 8;
    localparam int MEM_DIAG_COUNTER_WIDTH =
        $clog2(MEM_DIAG_SLICE_CYCLES);

    logic [MEM_DIAG_COUNTER_WIDTH-1:0]
        mem_diag_slice_counter_r;
    logic [7:0] mem_overlap_slice_count_r;
    logic [7:0] mem_late_slice_count_r;
    logic [7:0] debug_mem_overlap_count_r;
    logic [7:0] debug_mem_late_count_r;

    assign debug_mem_overlap_count_o =
        debug_mem_overlap_count_r;
    assign debug_mem_timeout_count_o =
        debug_fetch_timeout_count_w;
    assign debug_mem_late_count_o =
        debug_mem_late_count_r;

    always_ff @(posedge a2bus_if.clk_logic) begin
        if (!a2bus_if.system_reset_n) begin
            mem_diag_slice_counter_r <= '0;
            mem_overlap_slice_count_r <= 8'h00;
            mem_late_slice_count_r <= 8'h00;
            debug_mem_overlap_count_r <= 8'h00;
            debug_mem_late_count_r <= 8'h00;
        end else if (mem_diag_slice_counter_r ==
                     MEM_DIAG_SLICE_CYCLES - 1) begin
            mem_diag_slice_counter_r <= '0;

            if (doc_read_overlap_event_w &&
                (mem_overlap_slice_count_r != 8'hFF)) begin
                debug_mem_overlap_count_r <=
                    mem_overlap_slice_count_r + 1'b1;
            end else begin
                debug_mem_overlap_count_r <=
                    mem_overlap_slice_count_r;
            end

            if (doc_read_late_event_w &&
                (mem_late_slice_count_r != 8'hFF)) begin
                debug_mem_late_count_r <=
                    mem_late_slice_count_r + 1'b1;
            end else begin
                debug_mem_late_count_r <=
                    mem_late_slice_count_r;
            end

            mem_overlap_slice_count_r <= 8'h00;
            mem_late_slice_count_r <= 8'h00;
        end else begin
            mem_diag_slice_counter_r <=
                mem_diag_slice_counter_r + 1'b1;

            if (doc_read_overlap_event_w &&
                (mem_overlap_slice_count_r != 8'hFF)) begin
                mem_overlap_slice_count_r <=
                    mem_overlap_slice_count_r + 1'b1;
            end

            if (doc_read_late_event_w &&
                (mem_late_slice_count_r != 8'hFF)) begin
                mem_late_slice_count_r <=
                    mem_late_slice_count_r + 1'b1;
            end
        end
    end

    wire signed [15:0] mono_mix_w;
    wire signed [15:0] left_mix_w;
    wire signed [15:0] right_mix_w;
    //wire signed [15:0] channel_w[15:0]; 

    // Debug: Capture and expose the oscillator enable register
    wire [7:0] debug_doc_osc_en_w;
    assign debug_osc_en_o = debug_doc_osc_en_w;

    wire [1:0] debug_osc_mode_w[8];
    assign debug_osc_mode_o = debug_osc_mode_w;

wire [7:0] debug_osc_halt_w;
assign debug_osc_halt_o =
    debug_osc_halt_w;

// Complete live HALT state from the DOC core.
wire [31:0] debug_osc_halt_all_w;

assign debug_osc_halt_all_o =
    debug_osc_halt_all_w;

wire [7:0] debug_halt_event_w;
    assign debug_halt_event_o = debug_halt_event_w;

    wire [7:0] debug_halt_wtp_w;
    assign debug_halt_wtp_o = debug_halt_wtp_w;

    wire [7:0] debug_halt_rts_w;
    assign debug_halt_rts_o = debug_halt_rts_w;

    wire [7:0] debug_swap_ca_w;
    assign debug_swap_ca_o = debug_swap_ca_w;

wire [7:0] debug_host_ctrl_osc_w;
wire [7:0] debug_host_ctrl_data_w;
wire [7:0] debug_internal_ctrl_event_w;
wire [7:0] debug_internal_ctrl_data_w;

assign debug_host_ctrl_osc_o =
    debug_host_ctrl_osc_w;

assign debug_host_ctrl_data_o =
    debug_host_ctrl_data_w;

assign debug_internal_ctrl_event_o =
    debug_internal_ctrl_event_w;

assign debug_internal_ctrl_data_o =
    debug_internal_ctrl_data_w;

    
    // Native IIgs GLU or enhanced Mockingboard owns DOC exclusively.
    // The MCU's stereo MOD stream is mixed downstream into HDMI only.
    wire doc_host_wr_w = mb_owner_w ? mb_doc_wr_i : doc_wr_r;
    wire doc_host_rd_w = !mb_owner_w && doc_rd_r;
    wire [7:0] doc_host_addr_w = mb_owner_w ? mb_doc_addr_i : doc_addr_r;
    wire [7:0] doc_host_data_w = mb_owner_w ? mb_doc_data_i :
        slot_direct_w ? sound_data_r : a2bus_if.data;

    wire [1:0] doc_mb_run_w;
    assign debug_mb_run_o = mb_owner_w ? doc_mb_run_w : 2'b00;
    doc5503 #(
        .ENABLE_MB_HALF_LOOP(ENABLE_MB_EXTERNAL_BANK),
        .ENABLE_MB_SUSTAIN_ONLY(ENABLE_MB_128K_BANKS),
        .ENABLE_NATIVE_NTP_RETARGET(MB_DOC_MODE && !USE_BSRAM),
        .ENABLE_NATIVE_STREAM(MB_DOC_MODE && !USE_BSRAM)
    ) doc5503 (
        .clk_i(a2bus_if.clk_logic),
        .reset_n_i(a2bus_if.system_reset_n),
        .clk_en_i(a2bus_if.clk_7M_posedge),
        .ntp_loop_assist_i(slot_direct_w && native_owner_w && native_pair_assist_r),
        .native_stream_enable_i(native_stream_live_w),
        .native_stream_size_i(stream_size_i),
        .native_stream_wr_i(stream_descriptor_wr_w),
        .native_stream_reg_i(sound_ptr_lo_r),
        .native_stream_data_i(a2bus_if.data),
        .native_stream_status_o(native_stream_status_w),
        .native_stream_wave_o(native_stream_wave_w),
        .native_stream_addr_o(native_stream_addr_w),
        .mb_half_loop_enable_i(mb_owner_w && ENABLE_MB_EXTERNAL_BANK &&
            (mb_instrument_bank_i == 2'd1 || mb_instrument_bank_i == 2'd2)),
        .cs_n_i(~(doc_host_wr_w || doc_host_rd_w)),
        .we_n_i(~doc_host_wr_w),
        .addr_i(doc_host_addr_w),
        .data_i(doc_host_data_w),
        .data_o(doc_data_o_w),
        .mb_sustain_only_i(ENABLE_MB_128K_BANKS && mb_owner_w &&
            mb_instrument_bank_i != 2'd0 && mb_instrument_profile_i == 2'd1),
        .wave_address_o(wave_addr_w),
        .wave_bank_o(wave_bank_w),
        .wave_rd_o(doc_mem_rd_w),
        .wave_data_ready_i(wave_data_ready_r),
        .wave_data_i(wave_data_r),
        .left_mix_o(left_mix_w),
        .right_mix_o(right_mix_w),
        .mono_mix_o(mono_mix_w),
        .channel_o(),
        .ready_o(),
.debug_osc_en_o(
    debug_doc_osc_en_w
),

.debug_osc_mode_o(
    debug_osc_mode_w
),

.debug_osc_halt_o(
    debug_osc_halt_w
),

.debug_osc_halt_all_o(
    debug_osc_halt_all_w
),

.debug_halt_event_o(
    debug_halt_event_w
),
.debug_halt_wtp_o(debug_halt_wtp_w),
.debug_halt_rts_o(debug_halt_rts_w),
.debug_swap_ca_o(debug_swap_ca_w),

.debug_mb_run_o(doc_mb_run_w),
.debug_mb_run_detail_o(debug_mb_run_detail_o),
.debug_host_ctrl_osc_o(
    debug_host_ctrl_osc_w
),

.debug_host_ctrl_data_o(
    debug_host_ctrl_data_w
),

.debug_internal_ctrl_event_o(
    debug_internal_ctrl_event_w
),

.debug_internal_ctrl_data_o(
    debug_internal_ctrl_data_w
),

.debug_mix_clip_o(
    debug_mix_clip_o
),

.debug_mix_clip_history_left_o(
    debug_mix_clip_history_left_o
),

.debug_mix_clip_history_right_o(
    debug_mix_clip_history_right_o
),

.debug_mix_clip_history_mono_o(
    debug_mix_clip_history_mono_o
),

.debug_nonzero_osc_activity_o(
    debug_nonzero_osc_activity_o
),

.debug_mixer_osc_activity_o(
    debug_mixer_osc_activity_o
),

.debug_channel_activity_o(
    debug_channel_activity_o
),

.debug_left_nonzero_history_o(
    debug_left_nonzero_history_o
),

.debug_right_nonzero_history_o(
    debug_right_nonzero_history_o
),

.debug_wave_fetch_timeout_pulse_o(
    debug_fetch_timeout_pulse_w
),

.debug_wave_fetch_timeout_count_o(
    debug_fetch_timeout_count_w
)

    );

    // Only the motherboard GLU uses the analog IIgs master-volume stage.
    // Virtual-slot DOC, IIe, and Mockingboard keep the R69 unity mix path.
    native_doc_master_gain master_gain (
        .clk_i(a2bus_if.clk_logic),
        .reset_n_i(a2bus_if.system_reset_n),
        .tick_7m_i(a2bus_if.clk_7M_posedge),
        .enable_i(a2bus_if.sw_gs && native_owner_w && !slot_direct_w),
        .volume_i(volume_w),
        .left_i(MONO_MIX ? mono_mix_w : left_mix_w),
        .right_i(MONO_MIX ? mono_mix_w : right_mix_w),
        .left_o(audio_l_o),
        .right_o(audio_r_o)
    );

endmodule


// Eight-operation FIFO, including active head. One issue edge per job.
module native_doc_transport (
    input wire clk,rst_n,push_write,push_read,clear,
    input wire [16:0] byte_addr,
    input wire [7:0] byte_data,
    output wire busy,
    output wire [7:0] status,
    output reg [7:0] read_data,drops,
    output reg [15:0] completed,
    input wire port_available,port_ready,
    input wire [31:0] port_q,
    output wire port_wr,port_rd,
    output wire [20:0] port_addr,
    output wire [31:0] port_data,
    output wire [3:0] port_be
);
    reg [25:0] fifo[0:7];
    reg [2:0] wp,rp;
    reg [3:0] count;
    localparam IDLE=2'd0, ISSUE=2'd1, WAIT_ACK=2'd2;
    reg [1:0] state;
    reg read_valid;
    wire request=push_write||push_read;
    wire retire=(state==WAIT_ACK)&&port_ready;
    wire full=(count==8);
    wire accept=request&&(!full||retire);
    wire [25:0] head=fifo[rp];
    assign busy=(count!=0)||request;
    assign status={busy,full,(drops!=0),read_valid,count};
    assign port_wr=(state==ISSUE)&&!head[25];
    assign port_rd=(state==ISSUE)&&head[25];
    assign port_addr={6'b0,head[24:10]};
    assign port_be=4'b0001<<head[9:8];
    assign port_data={4{head[7:0]}};
    always @(posedge clk) begin
        if(!rst_n) begin
            wp<=0;rp<=0;count<=0;state<=IDLE;
            drops<=0;completed<=0;read_data<=0;read_valid<=0;
        end else begin
            if(clear&&!busy) begin
                drops<=0;completed<=0;read_valid<=0;
            end
            if(push_read) read_valid<=0;
            if(request&&!accept&&drops!=8'hff) drops<=drops+1'b1;
            if(accept) begin
                fifo[wp]<={push_read,byte_addr,byte_data};
                wp<=wp+1'b1;
            end
            case({accept,retire})
                2'b10: count<=count+1'b1;
                2'b01: count<=count-1'b1;
                default: ;
            endcase
            case(state)
                IDLE: if(count!=0&&port_available&&!port_ready) state<=ISSUE;
                ISSUE: state<=WAIT_ACK;
                WAIT_ACK: if(port_ready) begin
                    if(head[25]) begin
                        read_data<=port_q[8*head[9:8]+:8];
                        read_valid<=1;
                    end
                    completed<=completed+1'b1;
                    rp<=rp+1'b1;
                    state<=IDLE;
                end
                default: state<=IDLE;
            endcase
        end
    end
endmodule

// IIgs motherboard master-volume control. The MC3340 control voltage
// settles over milliseconds; do not gate the completed DOC mix directly
// from the low nibble of each $C03C transaction. No sample/SDRAM handshake,
// DSP multiplier, extra memory port, or oscillator state is involved.
module native_doc_master_gain #(
    parameter integer SLEW_DIV_BITS = 7
) (
    input  wire clk_i,
    input  wire reset_n_i,
    input  wire tick_7m_i,
    input  wire enable_i,
    input  wire [3:0] volume_i,
    input  wire signed [15:0] left_i,
    input  wire signed [15:0] right_i,
    output reg signed [15:0] left_o,
    output reg signed [15:0] right_o
);
    function automatic [8:0] gain_target(input [3:0] v);
        case (v)
            4'd0: gain_target = 9'd0;
            4'd1: gain_target = 9'd10;
            4'd2: gain_target = 9'd13;
            4'd3: gain_target = 9'd16;
            4'd4: gain_target = 9'd20;
            4'd5: gain_target = 9'd26;
            4'd6: gain_target = 9'd32;
            4'd7: gain_target = 9'd41;
            4'd8: gain_target = 9'd51;
            4'd9: gain_target = 9'd64;
            4'd10: gain_target = 9'd81;
            4'd11: gain_target = 9'd102;
            4'd12: gain_target = 9'd128;
            4'd13: gain_target = 9'd162;
            4'd14: gain_target = 9'd203;
            4'd15: gain_target = 9'd256;
        endcase
    endfunction

    // 7.159 MHz / 128 = 55.93 kHz; one-pole 1/1024 -> 18.3 ms.
    // Q8 gain with 12 fractional bits: the truncation deadband is below
    // half a Q8 step. Rounding to Q8 therefore reaches exact mute/unity.
    // Split the subtract and accumulate over two logic clocks.
    reg [SLEW_DIV_BITS-1:0] slew_div_r;
    reg [20:0] gain_state_r;
    reg signed [21:0] gain_delta_r;
    reg slew_pending_r;
    reg [8:0] gain_q8_r;
    wire [8:0] target_w = gain_target(volume_i);
    wire signed [21:0] gain_step_w = gain_delta_r >>> 10;

    always @(posedge clk_i) begin
        if (!reset_n_i || !enable_i) begin
            slew_div_r <= '0;
            gain_state_r <= 21'd1048576;
            gain_delta_r <= 22'sd0;
            slew_pending_r <= 1'b0;
            gain_q8_r <= 9'd256;
        end else begin
            slew_pending_r <= 1'b0;
            if (tick_7m_i) begin
                slew_div_r <= slew_div_r + 1'b1;
                if (&slew_div_r) begin
                    gain_delta_r <= $signed({1'b0, target_w, 12'b0}) -
                                    $signed({1'b0, gain_state_r});
                    slew_pending_r <= 1'b1;
                end
            end
            if (slew_pending_r)
                gain_state_r <= $signed({1'b0, gain_state_r}) + gain_step_w;
            gain_q8_r <= gain_state_r[20:12] + gain_state_r[11];
        end
    end

    // One signed 17-bit adder, reused for eight bits per channel.
    // LSB-first Horner form: acc = (acc + (bit ? sample : 0)) >>> 1.
    // After 8 steps the low 16 bits equal floor(sample * Q8_gain / 256).
    // Capture both channels and the same coefficient at the start;
    // publish them together. 17 clocks per stereo pair (< 0.32 us at
    // 54 MHz), much faster than the completed DOC mix updates.
    reg [4:0] step_r;
    reg [7:0] gain_bits_r, saved_gain_r;
    reg signed [15:0] sample_r, saved_right_r, saved_left_result_r;
    reg signed [16:0] acc_r;
    wire signed [16:0] addend_w = gain_bits_r[0] ?
        {sample_r[15], sample_r} : 17'sd0;
    wire signed [16:0] next_acc_w = (acc_r + addend_w) >>> 1;

    always @(posedge clk_i) begin
        if (!reset_n_i || !enable_i || gain_q8_r == 9'd256) begin
            step_r <= 5'd0;
            left_o <= left_i;
            right_o <= right_i;
        end else if (gain_q8_r == 9'd0) begin
            step_r <= 5'd0;
            left_o <= 16'sd0;
            right_o <= 16'sd0;
        end else if (step_r == 5'd0) begin
            sample_r <= left_i;
            saved_right_r <= right_i;
            saved_gain_r <= gain_q8_r[7:0];
            gain_bits_r <= gain_q8_r[7:0];
            acc_r <= 17'sd0;
            step_r <= 5'd1;
        end else if (step_r == 5'd8) begin
            saved_left_result_r <= next_acc_w[15:0];
            sample_r <= saved_right_r;
            gain_bits_r <= saved_gain_r;
            acc_r <= 17'sd0;
            step_r <= 5'd9;
        end else if (step_r == 5'd16) begin
            left_o <= saved_left_result_r;
            right_o <= next_acc_w[15:0];
            step_r <= 5'd0;
        end else begin
            acc_r <= next_acc_w;
            gain_bits_r <= {1'b0, gain_bits_r[7:1]};
            step_r <= step_r + 1'b1;
        end
    end
endmodule
