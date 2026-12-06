// EDU: EDUCATIONAL READING COPY - NOT A BUILD TARGET
// EDU: Baseline: 83b407a5c2a4d93fc513930e039e699ea4886719
// EDU: Original path: boards/a2n20v2-Enhanced/hdl/mb_doc_bridge.sv
// EDU: Original blob: a7a58f88c24bab8810b5cce58199ca793ed6a989
// EDU: Remove only EDU-marked lines to recover the original fetched source.
// EDU: This is a musical reinterpretation of Mockingboard AY register traffic, not a literal sample
// EDU: replacement for every AY sound. Three PSG channels per side become six note-aware DOC voices. A
// EDU: period determines the target frequency and sample zone; external tables use a per-zone numerator so
// EDU: frequency conversion can use bounded integer arithmetic. Sustain samples, hammer/attack handling,
// EDU: envelope shape, rests and glides are treated separately. Genuine noise/effects can remain on the AY
// EDU: path via masks, since forcing explosions through a piano wavetable sounds wrong. Coherent
// EDU: publication collects related register writes so the synthesizer sees a whole note update, while
// EDU: preserving short attacks. The bridge sequences SDRAM initialization and DOC host writes rather than
// EDU: driving registers concurrently. Voice-tail swaps and de-click ramps reduce discontinuities;
// EDU: synthesized release is a decaying sustain, not an independently recorded release sample. Read the
// EDU: state machine with the external instrument metadata/loader and top-level ownership. The built-in
// EDU: 5,632 bytes are seven authentic SynthLAB sustain zones; loadable instruments expand to 128 KiB.
// EDU: Original code and original notices follow.
// Mockingboard AY register stream -> existing Ensoniq DOC5503.
//
// P4: six note-aware multisampled voices, three left and three right.
// The DOC is exclusively owned by this core in MB mode.
// All signals are synchronous to the A2FPGA 54 MHz logic clock.
// Reuse the native YM2149 envelope generators (registers 11-13,
// all sixteen shapes and restart-on-write). AY noise is not yet modeled.
//
// The loader installs seven authentic SynthLAB piano SUSTAIN zones (5632 B),
// extracted locally from System 6.0.4 rather than redistributing the PCM.
// The original 8 KB hammer attacks are NOT looped. New discrete notes restart
// the DOC table and may receive a soft decay if AY uses a fixed volume.
// AY hardware-envelope keyboard notes retain their own native envelope.
// DOS 3.3 MCS period 0/1 ultrasonic rest markers are silent, not aliased DOC.
//
// No reconfiguration of the native IIgs/GS mode is performed here.
module mb_doc_bridge #(
    parameter int HOST_SPACING_CYCLES = 160,
    parameter int SCAN_PAUSE_CYCLES   = 4096,
    // Pitch A/B knob (same original 1024 bytes):
    // 2 = old low sustain (RTS $12), 1 = +1 octave (RTS $11),
    // 0 = +2 octaves (RTS $10). WTS stays 2 in all three cases.
    parameter logic [2:0] SUSTAIN_RES = 3'd0,
    parameter bit MULTISAMPLE_ENABLE = 1'b1,
    parameter bit PIANO_ENVELOPE_ENABLE = 1'b1,
    // Experimental explicit per-voice piano protocol: AY R8..10 $90/$B0.
    // Native AY uses only bits 4:0; bit 5 toggles on every new note.
    parameter bit PIANO_PER_VOICE_ENABLE = 1'b0,
    parameter bit REST_MUTE_ENABLE = 1'b1,
    parameter bit FX_AY_BYPASS_ENABLE = 1'b1,
    parameter bit HYBRID_VOICE_ENABLE = 1'b0,
    parameter bit EXTERNAL_INSTRUMENT_ENABLE = 1'b0,
    parameter bit A2_INSTRUMENT_ENABLE = 1'b0,
    parameter bit MCS_RAM_SNOOP_ENABLE = 1'b0,
    // Fixed-volume looping voices must outlive the articulation envelope.
    parameter logic [7:0] FIXED_SUSTAIN_FLOOR = 8'd0,
    parameter bit BASS_SUSTAIN_ENABLE = 1'b0,
    // Optional build-time native override (L A/B/C, R A/B/C).
    parameter logic [5:0] HYBRID_FORCE_AY_MASK = 6'b0,
    // M6.4 low-resource, per-voice DOC volume ramps. Default off to
    // preserve the M6 RTL test baseline; Enhanced top enables explicitly.
    parameter bit DECLICK_ENABLE = 1'b0,
    // M6.4.1: coherently publish AY register bursts to the DOC
    // instrument translator. Never gate or delay native YM2149 writes.
    // MCS writes registers 0..14 in sequence, interleaving both chips,
    // at ~79 Apple CPU cycles per register (~77us). A 200us idle
    // fallback also accommodates individual-register software.
    parameter bit INSTRUMENT_PROFILES_ENABLE = 1'b0,
    parameter bit COHERENT_PUBLISH_ENABLE = 1'b0,
    parameter int COHERENT_IDLE_CYCLES = 10800,
    parameter logic [7:0] DECLICK_ATTACK_STEP = 8'd16,
    parameter logic [7:0] DECLICK_RELEASE_STEP = 8'd12,
    // Hold the verified title FX glide between ~51.8ms VIA T1 updates.
    // Default 70ms at the 54MHz logic clock; bench overrides it.
    parameter int FX_GLIDE_HOLD_CYCLES = 3780000
) (
    input  logic        clk_i,
    input  logic        reset_n_i,
    input  logic        sdram_ready_i,
    input  logic        external_instrument_i, // verified bank, skip ROM preload
    input  logic        instrument_a2_i,
    input  logic [1:0]  instrument_profile_i,
    output logic [3:0]  instrument_zone_o,
    input  logic [63:0] instrument_desc_i,
    input  logic        phi_tick_i, // same Apple PHI1 falling-edge tick as YM2149

    // Passive main-RAM write tap, qualified by a known DOS MCS IRQ vector.
    input  logic        mcs_driver_i,
    input  logic        mcs_shadow_wr_i,
    input  logic [4:0]  mcs_shadow_addr_i,
    input  logic [7:0]  mcs_shadow_data_i,

    input  logic        ay_l_wr_i,
    input  logic [3:0]  ay_l_reg_i,
    input  logic [7:0]  ay_l_data_i,
    input  logic        ay_r_wr_i,
    input  logic [3:0]  ay_r_reg_i,
    input  logic [7:0]  ay_r_data_i,
    // Native YM2149 envelope timing and VIA-controlled PSG reset.
    input  logic [4:0]  ay_l_env_level_i,
    input  logic [4:0]  ay_r_env_level_i,
    input  logic        ay_l_reset_n_i,
    input  logic        ay_r_reset_n_i,

    output logic        doc_wr_o,
    output logic [7:0]  doc_addr_o,
    output logic [7:0]  doc_data_o,

    output logic        ram_wr_o,
    output logic [20:0] ram_addr_o,
    output logic [31:0] ram_data_o,
    output logic [3:0]  ram_byte_en_o,
    input  logic        ram_ready_i,

    output logic        ready_o,
    output logic [2:0]  active_voice_o,
    // Select native AY rendering for noise/multitone sound effects.
    // The FPGA still keeps the YM cores running in parallel.
    output logic        fx_ay_l_o,
    output logic        fx_ay_r_o,
    output logic [5:0]  fx_voice_mask_o,
    output wire [1:0] diag_ram_attack_o, // bit 0 left, bit 1 right
    output wire [3:0] diag_hidden_count_o, // two-bit count per stereo side
    output wire [1:0] diag_restart_request_o,
    output wire [1:0] diag_restart_delay_o,
    output wire [5:0] trace_hidden_o,
    output wire trace_voice_valid_o,
    output wire [47:0] trace_voice_data_o,
    output wire [1:0] trace_publish_o
);
    typedef enum logic [3:0] {
        WAIT_SDRAM, RAM_FETCH, RAM_ISSUE, RAM_WAIT, RAM_RELEASE,
        ENABLE_DOC, VOICE_BEGIN, DIVIDE, VOICE_COMMAND,
        DOC_SEND, DOC_GAP, VOICE_NEXT, SCAN_PAUSE,
        ZONE_FETCH, ZONE_CHECK, TAIL_SERVICE
    } state_t;

    state_t state_r, return_state_r;

    // YM2149-compatible shadow state. Only valid addresses 0..15
    // reach here; the original YM2149 still owns VIA readback.
    logic [7:0] ay_regs [0:1][0:15];
    // Native-register shadow above remains immediate for FX detection;
    // DOC observes this separately published snapshot only. The last
    // R14 write is included in the same commit (nonblocking-write bypass).
    logic [7:0] doc_regs [0:1][0:15];
    localparam int COHERENT_IDLE_W =
        (COHERENT_IDLE_CYCLES <= 1) ? 1 : $clog2(COHERENT_IDLE_CYCLES+1);
    logic [COHERENT_IDLE_W-1:0] pub_idle_r [0:1];
    logic pub_dirty_r [0:1];
    logic [3:0] pub_next_reg_r [0:1];
    // Preserve observable short note attacks between coherent publications.
    logic [2:0] native_attack_pending_r [0:1];
    logic [2:0] native_attack_published_r [0:1];
    logic voice_native_attack_r;

    logic [10:0] wave_word_r;
    logic [2:0] voice_r;
    logic [2:0] command_step_r;
    logic first_scan_r;
    logic [15:0] spacing_r;
    logic [15:0] pause_r;

    logic [7:0] cmd_addr_r, cmd_data_r;
    logic [15:0] voice_freq_r;
    logic [7:0] voice_volume_r;
    // P10-R2: stage piano amplitude decision while the iterative DOC
    // frequency divider works. All inputs are sampled at VOICE_BEGIN
    // so no changes to the piano articulation, YM envelope, or scan timing.
    logic [7:0] voice_level_base_r, voice_level_decay_r;
    logic voice_level_direct_r, voice_level_active_r;
    logic voice_tone_r;
    logic voice_fx_r;
    logic [11:0] prev_period_r [0:5];
    logic [3:0] prev_amp_r [0:5];
    logic [3:0] prev_zone_r [0:5];
    logic prev_one_shot_r [0:5];
    logic voice_one_shot_r, voice_half_loop_r, voice_release_r;
    // Three logical primaries and one rotating spare per stereo side.
    // Swap ownership, not DOC state, so the old note keeps its exact phase.
    logic [2:0] primary_osc_r [0:5];
    logic [2:0] tail_osc_r [0:1];
    logic [7:0] tail_volume_r [0:1];
    logic [1:0] tail_tick_r [0:1];
    logic tail_halt_pending_r [0:1];
    logic tail_init_r;
    logic [2:0] tail_step_r;
    logic voice_tail_swap_r;
    wire [2:0] physical_voice_w = primary_osc_r[voice_r];
    wire tail_side_w = tail_step_r[1];
    wire tail_reset_w = tail_side_w ? !ay_r_reset_n_i : !ay_l_reset_n_i;
    wire [7:0] tail_vol_w = tail_volume_r[tail_side_w];
    // Release A2: smaller, more frequent steps avoid the old 1..7
    // unit staircase. Keep a true zero and never underflow.
    wire [7:0] tail_next_w = tail_reset_w || tail_vol_w == 8'd0 ?
        8'd0 : tail_vol_w - 8'd1;
    logic prev_half_loop_r [0:5];
    logic [7:0] voice_wtp_r, voice_rts_r;
    wire a2_bank_w = A2_INSTRUMENT_ENABLE && external_instrument_i && instrument_a2_i;
    wire sampled_retrigger_w = !external_instrument_i || a2_bank_w;
    logic prev_active_r [0:5];
    logic [7:0] piano_env_r [0:5];
    logic [4:0] piano_tick_r [0:5];
    logic note_restart_r;
    // One byte of DOC volume history and one pending transition bit per
    // melodic oscillator (0..5). No changes to the shared DOC5503 engine.
    logic [7:0] declick_volume_r [0:5];
    logic declick_pending_r [0:5];
    logic voice_declick_hold_r, voice_reset_n_r;
    // Snapshot live AY inputs on the original VOICE_BEGIN edge.
    // Run articulation stages during the existing 17 divider clocks.
    logic [11:0] voice_period_r;
    logic [7:0] voice_amp_r;
    logic [4:0] voice_env_level_r;
    logic [3:0] voice_zone_r;
    logic note_restart_raw_r;

    // One shared elapsed-time clock, not six 15-bit envelope counters.
    // SEL=0: YM advances every 8 PHI ticks; period $1000 gives 32768
    // ticks per envelope step. Timestamp resolution=512 ticks, wrap=2^21.
    logic [20:0] piano_time_r;
    logic [11:0] voice_now_r;
    logic [11:0] ind_start_r [0:5];
    logic ind_done_r [0:5];
    logic prev_ind_r [0:5];
    logic [4:0] voice_ind_level_r;
    logic voice_ind_done_r;
    always_ff @(posedge clk_i) begin
        if (!reset_n_i) piano_time_r <= '0;
        else if (PIANO_PER_VOICE_ENABLE && phi_tick_i)
            piano_time_r <= piano_time_r + 1'b1;
    end

// EDU: Distinguish fixed-amplitude notes from hardware envelope control so a sampled piano envelope does
// EDU: not override the original AY envelope semantics.
    function automatic logic independent_amp(input logic [7:0] a);
        independent_amp = PIANO_PER_VOICE_ENABLE &&
            ((a == 8'h90) || (a == 8'hB0));
    endfunction
    wire voice_ind_w = independent_amp(voice_amp_r);
    wire [1:0] instrument_profile_w = INSTRUMENT_PROFILES_ENABLE ? instrument_profile_i : 2'd0;
    wire sustain_only_w = INSTRUMENT_PROFILES_ENABLE && (instrument_profile_w == 2'd1 ||
        (a2_bank_w && !voice_one_shot_r && !voice_half_loop_r));
    // Preserve one-shot banks, explicit note tokens and hardware YM envelopes.
    // The floor affects the envelope multiplier, not the requested AY level.
    wire fixed_loop_floor_w = PIANO_ENVELOPE_ENABLE &&
        !voice_amp_r[4] && !voice_ind_w &&
        (!external_instrument_i || (a2_bank_w && voice_half_loop_r));
    // AY period = 1022727/(16*f). Keep existing floor above ~184 Hz,
    // step through lower midrange, reach 128 below ~150 Hz. No multiplier.
    wire [7:0] bass_floor_w =
        voice_period_r >= 12'd427 ? 8'd128 :
        voice_period_r >= 12'd400 ? 8'd112 :
        voice_period_r >= 12'd374 ? 8'd96 :
        voice_period_r >= 12'd347 ? 8'd80 : FIXED_SUSTAIN_FLOOR;
    wire [7:0] piano_floor_w = !fixed_loop_floor_w ? 8'd0 :
        (BASS_SUSTAIN_ENABLE ? bass_floor_w : FIXED_SUSTAIN_FLOOR);
    wire [11:0] ind_elapsed_w = voice_now_r - ind_start_r[voice_r];
    wire ind_finished_w = ind_done_r[voice_r] || (ind_elapsed_w >= 12'd1984);
    wire [4:0] ind_level_w = ind_finished_w ? 5'd0 :
        (5'd31 - ind_elapsed_w[10:6]);

    // One shared, 17-clock non-restoring? No: standard restoring
    // unsigned divider, constant dividend 93623 / AY period.
    // At 8 enabled DOC oscillators (6 playing, 2 halted):
    // DOC frame = 7.15909 MHz / (8 * (8+2)).
    // FC ~= (1.022727 MHz / (16*P)) * 131072 / DOCframe
    //    ~= 93623/P for ONE period of the old 256-byte waveform.
    // Sustain PCM is 1024 bytes, but its non-identical cycles have strong
    // subharmonics. The original RES2 setting produces a four-times lower
    // table repetition rate than RES0. Expose RES as a hardware A/B
    // tuning experiment rather than assuming that the 4th spectral
    // partial is necessarily the perceptual fundamental.
    // FC stays 93623/P; RTS/SUSTAIN_RES determines the octave shift.
    logic [23:0] dividend_r, quotient_r;
    logic [16:0] remainder_r;
    logic [16:0] subtract_w, shifted_remainder_w;
    logic [4:0] division_count_r;
    logic [11:0] divisor_r;
    logic [23:0] next_quotient_w;
    logic        subtract_valid_w;

    wire selected_chip_w = voice_r >= 3'd3;
    wire [1:0] selected_channel_w =
        selected_chip_w ? 2'(voice_r - 3'd3) : voice_r[1:0];
    wire [3:0] tone_lo_idx_w = {1'b0, selected_channel_w, 1'b0};
    wire [3:0] tone_hi_idx_w = tone_lo_idx_w + 4'd1;
    wire [3:0] amplitude_idx_w = 4'd8 + {2'b00, selected_channel_w};

    wire [11:0] selected_period_w = {
        doc_regs[selected_chip_w][tone_hi_idx_w][3:0],
        doc_regs[selected_chip_w][tone_lo_idx_w]
    };
    wire [7:0] selected_amp_w =
        doc_regs[selected_chip_w][amplitude_idx_w];
    wire [7:0] selected_mixer_w =
        doc_regs[selected_chip_w][7];
    wire tone_allowed_w = !selected_mixer_w[selected_channel_w];
    wire [4:0] selected_env_level_w =
        selected_chip_w ? ay_r_env_level_i : ay_l_env_level_i;
    wire selected_reset_n_w =
        selected_chip_w ? ay_r_reset_n_i : ay_l_reset_n_i;

    // Conservative zoning: preserve the calibrated C4..C5 keyboard using
    // the known-good ~Piano C3 sustain. Use other genuine source samples
    // only beyond that range until their real-hardware timbre is checked.
    // Thresholds use the AY tone period, which falls as pitch rises.
// EDU: Select a built-in sample region from the AY period. Multisampling limits pitch transposition
// EDU: artifacts versus stretching a single sample over the entire range.
    function automatic logic [2:0] sample_zone(input logic [11:0] period);
        if (!MULTISAMPLE_ENABLE) sample_zone = 3'd3;
        else if (period <= 12'd70) sample_zone = 3'd6; // D5
        else if (period <= 12'd90) sample_zone = 3'd5; // F4
        else if (period <= 12'd112) sample_zone = 3'd4; // B3
        else if (period <= 12'd600) sample_zone = 3'd3; // C3
        else if (period <= 12'd1000) sample_zone = 3'd2; // E2
        else if (period <= 12'd1600) sample_zone = 3'd1; // G1
        else sample_zone = 3'd0;                         // C1
    endfunction

// EDU: Map the zone to an aligned DOC table pointer. Power-of-two table lengths reduce address arithmetic
// EDU: to masks/shifts.
    function automatic logic [7:0] zone_wtp(input logic [2:0] zone);
        case (zone)
            3'd0: zone_wtp=8'h00; // C1, 1024 bytes
            3'd1: zone_wtp=8'h04; // G1, 1024 bytes
            3'd2: zone_wtp=8'h08; // E2, 1024 bytes
            3'd3: zone_wtp=8'h0C; // C3, 1024 bytes
            3'd4: zone_wtp=8'h10; // B3,  512 bytes
            3'd5: zone_wtp=8'h12; // F4,  512 bytes
            default:zone_wtp=8'h14; // D5, 512 bytes
        endcase
    endfunction

    // Gowin parser requires the WTS choice to be evaluated outside of a
    // concatenation. The 1KB zones use WTS=2; the upper 512B zones use WTS=1.
    wire [2:0] voice_wts_w =
        (prev_zone_r[voice_r] >= 3'd4) ? 3'd1 : 3'd2;

    wire [3:0] selected_zone_w = a2_bank_w ? voice_zone_r : {1'b0,sample_zone(voice_period_r)};
    wire selected_note_active_w = voice_reset_n_r && voice_tone_r &&
        (!REST_MUTE_ENABLE || voice_period_r > 12'd1) &&
        (voice_amp_r[4] || |voice_amp_r[3:0]);

    wire [11:0] old_period_w = prev_period_r[voice_r];
    wire [11:0] period_delta_w =
        (voice_period_r >= old_period_w)
        ? (voice_period_r - old_period_w)
        : (old_period_w - voice_period_r);
    // >3.125% change distinguishes MCS melody steps from the introductory
    // 1-count-per-IRQ pitch glides, whose sound must NOT be retriggered.
    wire note_step_w = old_period_w >= 12'd2 &&
        ({5'b0,period_delta_w} << 5) >= {5'b0,old_period_w};
    // Music Construction Set can articulate successive SAME-PITCH notes by
    // stepping its software volume upward, without ever writing AY R13.
    // Keep generic >=3 threshold, but recognize original MCS default
    // fixed-volume recovery (8/9 -> 10) for expanded instrument banks.
// EDU: Recognize an amplitude recovery associated with note events, avoiding false reattacks during pitch
// EDU: glides.
    function automatic logic mcs_recovery(input logic [3:0] before_amp,
                                         input logic [3:0] after_amp);
        mcs_recovery = (before_amp == 4'd8 || before_amp == 4'd9) &&
                       after_amp == 4'd10;
    endfunction
    wire amp_attack_w = !voice_amp_r[4] &&
        (({1'b0,voice_amp_r[3:0]} >=
         ({1'b0,prev_amp_r[voice_r]} + 5'd3)) ||
         (sampled_retrigger_w && mcs_recovery(prev_amp_r[voice_r],voice_amp_r[3:0])));
    // Explicit independent-envelope tokens supplement normal pitch-step
    // detection. MCS can change a note without toggling the token.
    // Preserve the existing glide threshold and non-tagged AY behavior.
    wire note_restart_w = selected_note_active_w &&
        (!prev_active_r[voice_r] || (voice_ind_w != prev_ind_r[voice_r]) ||
         selected_zone_w != prev_zone_r[voice_r] || (!sustain_only_w && note_step_w) ||
         (voice_ind_w ? (voice_amp_r[5] != prev_amp_r[voice_r][0]) :
                        (!sustain_only_w && (amp_attack_w || (sampled_retrigger_w && voice_native_attack_r)))));

    // Fade the old note to zero before HALT/retrigger, retaining its
    // shadow registers until the new note is safe to start.
    // Transfer an audible half-loop note only into an idle spare. If a
    // side already has a tail, retain the proven fast retrigger path.
    // Never delay a new note waiting for that tail to finish.
    wire tail_swap_w = DECLICK_ENABLE && a2_bank_w && voice_reset_n_r &&
        prev_half_loop_r[voice_r] && prev_active_r[voice_r] &&
        (declick_volume_r[voice_r] != 0) &&
        (tail_volume_r[selected_chip_w] == 0) &&
        !tail_halt_pending_r[selected_chip_w] &&
        (!selected_note_active_w || note_restart_raw_r) &&
        !voice_amp_r[4] && !prev_ind_r[voice_r] && (prev_amp_r[voice_r] != 0);
    wire declick_hold_w = DECLICK_ENABLE && voice_reset_n_r && !tail_swap_w &&
        (declick_volume_r[voice_r] != 8'd0) &&
        (declick_pending_r[voice_r] || !selected_note_active_w ||
         (prev_active_r[voice_r] && note_restart_raw_r));
    wire note_restart_effective_w = note_restart_raw_r ||
        (DECLICK_ENABLE && declick_pending_r[voice_r] &&
         selected_note_active_w);

    // Passive trace at the existing articulation decision edge. Report a
    // pending fade once on entry and once on resolution, not every scan.
    wire trace_pending_w = declick_pending_r[voice_r];
    wire trace_changed_w = (selected_note_active_w || prev_active_r[voice_r]) &&
        (voice_period_r != prev_period_r[voice_r] ||
         (voice_ind_w ? {3'b000,voice_amp_r[5]} :
          (voice_amp_r[4] ? 4'd0 : voice_amp_r[3:0])) != prev_amp_r[voice_r] ||
         selected_note_active_w != prev_active_r[voice_r] ||
         voice_ind_w != prev_ind_r[voice_r]);
    assign trace_voice_valid_o = reset_n_i && state_r == DIVIDE &&
        division_count_r == 5'd16 &&
        ((!trace_pending_w && (trace_changed_w || note_restart_raw_r ||
                              voice_native_attack_r)) ||
         (trace_pending_w && !declick_hold_w) ||
         (voice_fx_r != fx_voice_mask_o[voice_r]));
    // {kind, logical voice, target physical oscillator, period, amplitude,
    //  zone[3:0], driver, FX, independent, zone-change, pitch-step,
    //  amp-attack, native-event, tail-swap, pending, hold, effective,
    //  raw-restart, previous-active, active}.
    assign trace_voice_data_o = {4'd1,voice_r,
        (tail_swap_w ? tail_osc_r[selected_chip_w] : physical_voice_w),
        voice_period_r,voice_amp_r,selected_zone_w,mcs_driver_i,voice_fx_r,
        voice_ind_w,(selected_zone_w != prev_zone_r[voice_r]),note_step_w,
        amp_attack_w,voice_native_attack_r,tail_swap_w,trace_pending_w,
        declick_hold_w,note_restart_effective_w,note_restart_raw_r,
        prev_active_r[voice_r],selected_note_active_w};

// EDU: Slew current gain toward the target rather than applying a discontinuous step. This reduces
// EDU: broadband clicks at HALT/retrigger.
    function automatic logic [7:0] declick_slew(
        input logic [7:0] current_volume,
        input logic [7:0] target_volume
    );
        if (current_volume < target_volume) begin
            if ((target_volume - current_volume) <= DECLICK_ATTACK_STEP)
                declick_slew = target_volume;
            else
                declick_slew = current_volume + DECLICK_ATTACK_STEP;
        end else if (current_volume > target_volume) begin
            if ((current_volume - target_volume) <= DECLICK_RELEASE_STEP)
                declick_slew = target_volume;
            else
                declick_slew = current_volume - DECLICK_RELEASE_STEP;
        end else declick_slew = current_volume;
    endfunction

    wire [7:0] calculated_volume_w = !voice_level_active_r ? 8'd0 :
        voice_level_direct_r ? voice_level_base_r :
        8'((({8'b0,voice_level_base_r} *
             {8'b0,voice_level_decay_r}) + 16'd255) >> 8);
    wire [7:0] declick_next_volume_w = !voice_reset_n_r ? 8'd0 :
        voice_declick_hold_r ?
            ((a2_bank_w && prev_half_loop_r[voice_r] && !voice_level_active_r) ?
                ((declick_volume_r[voice_r] > 8'd2) ?
                    declick_volume_r[voice_r] - 8'd2 : 8'd0) :
                declick_slew(declick_volume_r[voice_r],8'd0)) :
        (note_restart_r || voice_tail_swap_r) ? 8'd0 :
            declick_slew(declick_volume_r[voice_r],calculated_volume_w);
    // Run the oscillator at VOL=0 so it starts silently before attack.
    wire voice_should_run_w = (voice_volume_r != 8'd0) ||
        (DECLICK_ENABLE && note_restart_r && voice_level_active_r &&
         !voice_declick_hold_r);

    // M6: The old 'mixer==1C and two loud channels' test also matched
    // ordinary MCS music chords. Since top.sv selects native AY for the
    // WHOLE chip when fx_ay_* is high, that made piano songs revert to
    // chip tunes. Require evidence of the actual synchronized title
    // sweep: tone A AND B low bytes each descend by one while R6 rises
    // by one in the same AY register-write batch. The real title code
    // does this ~51.8ms apart; ordinary two-voice chords do not.
    //
    // Preserve native AY noise and triple-envelope title effects for now,
    // until the later DOC percussion/FX sample bank replaces them.
    localparam int FX_GLIDE_CNT_W =
        (FX_GLIDE_HOLD_CYCLES <= 1) ? 1 : $clog2(FX_GLIDE_HOLD_CYCLES + 1);
    logic fx_sweep_a_dec_r [0:1];
    logic fx_sweep_b_dec_r [0:1];
    logic [FX_GLIDE_CNT_W-1:0] fx_glide_hold_r [0:1];

    genvar fx_chip;
    generate for (fx_chip=0; fx_chip<2; fx_chip=fx_chip+1) begin : gen_fx_glide
        wire fx_wr_i = (fx_chip == 0) ? ay_l_wr_i : ay_r_wr_i;
        wire [3:0] fx_reg_i = (fx_chip == 0) ? ay_l_reg_i : ay_r_reg_i;
        wire [7:0] fx_data_i = (fx_chip == 0) ? ay_l_data_i : ay_r_data_i;
        wire fx_psg_reset_n_i = (fx_chip == 0) ? ay_l_reset_n_i : ay_r_reset_n_i;
        always_ff @(posedge clk_i or negedge reset_n_i) begin
            if (!reset_n_i) begin
                fx_sweep_a_dec_r[fx_chip] <= 1'b0;
                fx_sweep_b_dec_r[fx_chip] <= 1'b0;
                fx_glide_hold_r[fx_chip] <= '0;
            end else if (!fx_psg_reset_n_i) begin
                fx_sweep_a_dec_r[fx_chip] <= 1'b0;
                fx_sweep_b_dec_r[fx_chip] <= 1'b0;
                fx_glide_hold_r[fx_chip] <= '0;
            end else begin
                if (fx_glide_hold_r[fx_chip] != '0)
                    fx_glide_hold_r[fx_chip] <= fx_glide_hold_r[fx_chip] - 1'b1;
                if (fx_wr_i) begin
                    case (fx_reg_i)
                        4'd0: fx_sweep_a_dec_r[fx_chip] <=
                            (ay_regs[fx_chip][0] == (fx_data_i + 8'd1));
                        4'd2: fx_sweep_b_dec_r[fx_chip] <=
                            (ay_regs[fx_chip][2] == (fx_data_i + 8'd1));
                        4'd6: begin
                            if (fx_sweep_a_dec_r[fx_chip] &&
                                fx_sweep_b_dec_r[fx_chip] &&
                                fx_data_i == (ay_regs[fx_chip][6] + 8'd1) &&
                                ay_regs[fx_chip][7] == 8'h1C &&
                                |ay_regs[fx_chip][8][3:0] &&
                                |ay_regs[fx_chip][9][3:0])
                                fx_glide_hold_r[fx_chip] <=
                                    FX_GLIDE_CNT_W'(FX_GLIDE_HOLD_CYCLES);
                            // End this write batch: no stale evidence
                            // may carry over to unrelated later chords.
                            fx_sweep_a_dec_r[fx_chip] <= 1'b0;
                            fx_sweep_b_dec_r[fx_chip] <= 1'b0;
                        end
                        default: begin end
                    endcase
                end
            end
        end
    end endgenerate

// EDU: Classify traffic that needs the original PSG sound-effects path; do not turn all noise/effect
// EDU: activity into a pitched wavetable.
    function automatic logic uses_ay_fx(
        input logic [7:0] mixer,
        input logic [7:0] a,
        input logic [7:0] b,
        input logic [7:0] c,
        input logic glide_confirmed
    );
        uses_ay_fx =
            ((!mixer[3] && |a[4:0]) ||
             (!mixer[4] && |b[4:0]) ||
             (!mixer[5] && |c[4:0])) ||
            (mixer==8'h1C && |a[3:0] && |b[3:0] && glide_confirmed) ||
            (mixer==8'h38 && a[4] && b[4] && c[4] &&
             !(independent_amp(a) || independent_amp(b) || independent_amp(c)));
    endfunction
    // Explicit piano note tokens take priority over automatic FX detection.
    // Use the coherent mixer snapshot for classification, and retain the
    // verified title-sweep detector only for its two tone channels.
    wire selected_fx_w = HYBRID_VOICE_ENABLE && selected_reset_n_w &&
        (HYBRID_FORCE_AY_MASK[voice_r] ||
         (!independent_amp(selected_amp_w) &&
          (!selected_mixer_w[3 + selected_channel_w] ||
           (selected_channel_w < 2'd2 && selected_mixer_w == 8'h1C &&
            fx_glide_hold_r[selected_chip_w] != '0))));
    assign fx_ay_l_o = FX_AY_BYPASS_ENABLE && ay_l_reset_n_i &&
        uses_ay_fx(ay_regs[0][7],ay_regs[0][8],ay_regs[0][9],ay_regs[0][10],
                   (fx_glide_hold_r[0] != '0));
    assign fx_ay_r_o = FX_AY_BYPASS_ENABLE && ay_r_reset_n_i &&
        uses_ay_fx(ay_regs[1][7],ay_regs[1][8],ay_regs[1][9],ay_regs[1][10],
                   (fx_glide_hold_r[1] != '0));

    // 5-bit upper range can occur when dividend=93623 and P=1.
    // Saturate to DOC's maximum 16-bit frequency.
    assign shifted_remainder_w =
        {remainder_r[15:0], dividend_r[23]};
    assign subtract_valid_w =
        shifted_remainder_w >= {5'b0, divisor_r};
    assign subtract_w =
        shifted_remainder_w - {5'b0, divisor_r};
    assign next_quotient_w =
        {quotient_r[22:0], subtract_valid_w};

    // The source '~Piano C3' is 1024 nonzero offset-binary samples.
    // Generated locally from the authentic synthLAB.po disk, not committed.
    // One 32-bit little-endian word per line, 256 lines total.
    //
    // Registered ROM read; RAM_FETCH waits a clock after word index changes.
    logic [31:0] synthlab_pcm_rom [0:1407];
    logic [31:0] synthlab_pcm_word_r;
    initial $readmemh("hdl/piano_multisustain.mem", synthlab_pcm_rom);
    always_ff @(posedge clk_i)
        synthlab_pcm_word_r <= synthlab_pcm_rom[wave_word_r];

    // YM2149's native 32-step DAC law, scaled to P2's 208 DOC-volume ceiling.
// EDU: Translate the PSG envelope amplitude into the DOC volume scale while retaining the envelope shape.
    function automatic logic [7:0] ym_level(input logic [4:0] amp);
        case (amp)
            5'd0: ym_level = 8'd0;
            5'd1: ym_level = 8'd1;
            5'd2: ym_level = 8'd1;
            5'd3: ym_level = 8'd2;
            5'd4: ym_level = 8'd2;
            5'd5: ym_level = 8'd2;
            5'd6: ym_level = 8'd2;
            5'd7: ym_level = 8'd3;
            5'd8: ym_level = 8'd5;
            5'd9: ym_level = 8'd6;
            5'd10: ym_level = 8'd7;
            5'd11: ym_level = 8'd8;
            5'd12: ym_level = 8'd10;
            5'd13: ym_level = 8'd11;
            5'd14: ym_level = 8'd14;
            5'd15: ym_level = 8'd15;
            5'd16: ym_level = 8'd19;
            5'd17: ym_level = 8'd22;
            5'd18: ym_level = 8'd26;
            5'd19: ym_level = 8'd30;
            5'd20: ym_level = 8'd36;
            5'd21: ym_level = 8'd43;
            5'd22: ym_level = 8'd51;
            5'd23: ym_level = 8'd58;
            5'd24: ym_level = 8'd69;
            5'd25: ym_level = 8'd83;
            5'd26: ym_level = 8'd97;
            5'd27: ym_level = 8'd111;
            5'd28: ym_level = 8'd131;
            5'd29: ym_level = 8'd157;
            5'd30: ym_level = 8'd183;
            5'd31: ym_level = 8'd208;
            default: ym_level = 8'd208;
        endcase
    endfunction

    // Sampled-instrument velocity calibration for ordinary fixed AY levels.
    // Original MCS attacks at 10, decays to 8; the legacy YM DAC law
    // produces only 43/22 versus 208 for the explicit note-aware engine.
    // Preserve the low/mid-level ratios with ~4.1x scaling and a soft
    // knee above 10; keep the established 208 ceiling. No multiplier.
// EDU: Convert fixed AY volume for sampled instrument playback; compare this with the native-envelope path.
    function automatic logic [7:0] sampled_fixed_level(input logic [3:0] amp);
        case (amp)
            4'd0:  sampled_fixed_level = 8'd0;
            4'd1:  sampled_fixed_level = 8'd4;
            4'd2:  sampled_fixed_level = 8'd8;
            4'd3:  sampled_fixed_level = 8'd9;
            4'd4:  sampled_fixed_level = 8'd20;
            4'd5:  sampled_fixed_level = 8'd29;
            4'd6:  sampled_fixed_level = 8'd41;
            4'd7:  sampled_fixed_level = 8'd57;
            4'd8:  sampled_fixed_level = 8'd90;
            4'd9:  sampled_fixed_level = 8'd123;
            4'd10: sampled_fixed_level = 8'd176;
            4'd11: sampled_fixed_level = 8'd184;
            4'd12: sampled_fixed_level = 8'd190;
            4'd13: sampled_fixed_level = 8'd196;
            4'd14: sampled_fixed_level = 8'd202;
            default: sampled_fixed_level = 8'd208;
        endcase
    endfunction

    // Built-in piano: +9 dB across the MCS 8..10 operating range,
    // compress higher velocities into the existing 208 ceiling.
// EDU: Apply the built-in instrument's calibrated fixed-level mapping.
    function automatic logic [7:0] builtin_fixed_level(input logic [3:0] amp);
        case (amp)
            4'd0: builtin_fixed_level=8'd0;
            4'd1: builtin_fixed_level=8'd3;
            4'd2: builtin_fixed_level=8'd6;
            4'd3: builtin_fixed_level=8'd7;
            4'd4: builtin_fixed_level=8'd14;
            4'd5: builtin_fixed_level=8'd20;
            4'd6: builtin_fixed_level=8'd28;
            4'd7: builtin_fixed_level=8'd39;
            4'd8: builtin_fixed_level=8'd62;
            4'd9: builtin_fixed_level=8'd85;
            4'd10: builtin_fixed_level=8'd121;
            4'd11: builtin_fixed_level=8'd140;
            4'd12: builtin_fixed_level=8'd158;
            4'd13: builtin_fixed_level=8'd175;
            4'd14: builtin_fixed_level=8'd192;
            default: builtin_fixed_level=8'd208;
        endcase
    endfunction

    // Byte zero of the patch corresponds to DOC address $0000.
    // The SDRAM GLU port takes a 32-bit word address and byte lanes.
    assign ram_addr_o = {10'b0, wave_word_r};
    assign ram_byte_en_o = 4'hF;
    assign ram_data_o = synthlab_pcm_word_r;
    assign ram_wr_o = (state_r == RAM_ISSUE) ||
                       (state_r == RAM_WAIT);

    assign doc_wr_o = (state_r == DOC_SEND);
    assign doc_addr_o = cmd_addr_r;
    assign doc_data_o = cmd_data_r;
    assign active_voice_o = voice_r;

    integer vi;
    genvar pub_chip;
    generate for (pub_chip=0; pub_chip<2; pub_chip=pub_chip+1) begin : gen_doc_publish
        wire chip_wr_w = (pub_chip == 0) ? ay_l_wr_i : ay_r_wr_i;
        wire [3:0] chip_reg_w = (pub_chip == 0) ? ay_l_reg_i : ay_r_reg_i;
        wire [7:0] chip_data_w = (pub_chip == 0) ? ay_l_data_i : ay_r_data_i;
        wire chip_reset_n_w = (pub_chip == 0) ?
            ay_l_reset_n_i : ay_r_reset_n_i;
        // Keep native attack events aligned with the same publication as
        // the tone/amplitude shadow. Identical register writes alone are
        // not note-on events, except a real AY R13 envelope restart.
        wire native_publish_w = !COHERENT_PUBLISH_ENABLE ?
            chip_wr_w : ((chip_wr_w && chip_reg_w == 4'd14 &&
                pub_next_reg_r[pub_chip] == 4'd14) ||
                (!chip_wr_w && pub_dirty_r[pub_chip] &&
                pub_idle_r[pub_chip] >= COHERENT_IDLE_W'(COHERENT_IDLE_CYCLES-1)));
        // Pulses at the exact coherent-publication edge, independent of MCS.
        assign trace_publish_o[pub_chip] = reset_n_i && chip_reset_n_w && native_publish_w;
        wire [2:0] native_consume_w =
            (state_r == VOICE_BEGIN && selected_chip_w == (pub_chip != 0)) ?
            (3'b001 << selected_channel_w) : 3'b000;
        wire [2:0] native_attack_w;
        wire [2:0] mcs_confirmed_w;
        wire [2:0] mcs_ram_attack_w;
        genvar nv;
        for (nv=0; nv<3; nv=nv+1) begin : gen_native_attack
            wire [7:0] old_amp_w = ay_regs[pub_chip][8+nv];
            wire amp_write_w = chip_reg_w == 4'(8+nv);
            // A short mute/reattack may disappear from a full MCS snapshot.
            // Capture zero-to-audible and material fixed-volume rises.
            wire amp_rise_w = amp_write_w && !independent_amp(chip_data_w) &&
                ((old_amp_w[4:0] == 5'd0 && |chip_data_w[4:0]) ||
                 (!chip_data_w[4] && !old_amp_w[4] &&
                  (({1'b0,chip_data_w[3:0]} >= ({1'b0,old_amp_w[3:0]} + 5'd3)) ||
                   mcs_recovery(old_amp_w[3:0],chip_data_w[3:0]))));
            wire tone_open_w = chip_reg_w == 4'd7 &&
                ay_regs[pub_chip][7][nv] && !chip_data_w[nv] &&
                |old_amp_w[4:0] && !independent_amp(old_amp_w);
            wire envelope_restart_w = chip_reg_w == 4'd13 &&
                old_amp_w[4] && !independent_amp(old_amp_w);
            assign native_attack_w[nv] = chip_wr_w &&
                (amp_rise_w || tone_open_w || envelope_restart_w);

            // MCS release/allocation can be invisible in the AY stream:
            // $0308..0A / $0318..1A go 0 -> $0A before R8..10 are sent.
            // Qualify at that channel's actual AY write, then require
            // the full ordered R0..R14 burst before publishing.
            if (MCS_RAM_SNOOP_ENABLE) begin : gen_mcs_shadow
                logic zero_seen_r, attack_seen_r, matched_r;
                wire shadow_write_w = mcs_shadow_wr_i &&
                    mcs_shadow_addr_i == 5'(pub_chip*16 + 8 + nv);
                wire qualified_amp_w = chip_wr_w && amp_write_w &&
                    pub_next_reg_r[pub_chip] == chip_reg_w &&
                    old_amp_w == 8'h0A && chip_data_w == 8'h0A;
                assign mcs_confirmed_w[nv] = matched_r && mcs_driver_i;
                assign mcs_ram_attack_w[nv] = reset_n_i && chip_reset_n_w &&
                    sampled_retrigger_w && mcs_driver_i && shadow_write_w &&
                    zero_seen_r && mcs_shadow_data_i == 8'h0A;
                always_ff @(posedge clk_i) begin
                    if (!reset_n_i || !chip_reset_n_w || !sampled_retrigger_w ||
                        !mcs_driver_i) begin
                        zero_seen_r <= 1'b0;
                        attack_seen_r <= 1'b0;
                        matched_r <= 1'b0;
                    end else begin
                        if (native_publish_w || (chip_wr_w && chip_reg_w == 4'd0))
                            matched_r <= 1'b0;
                        if (chip_wr_w && amp_write_w) begin
                            matched_r <= qualified_amp_w && attack_seen_r;
                            zero_seen_r <= 1'b0;
                            attack_seen_r <= 1'b0;
                        end
                        if (shadow_write_w) begin
                            zero_seen_r <= mcs_shadow_data_i == 8'h00;
                            attack_seen_r <= (mcs_shadow_data_i == 8'h0A) &&
                                (zero_seen_r || attack_seen_r);
                        end
                    end
                end
            end else begin : gen_no_mcs_shadow
                assign mcs_confirmed_w[nv] = 1'b0;
                assign mcs_ram_attack_w[nv] = 1'b0;
            end
        end
        assign trace_hidden_o[3*pub_chip+:3] =
            (reset_n_i && chip_reset_n_w && sampled_retrigger_w &&
             native_publish_w && chip_wr_w && chip_reg_w == 4'd14 &&
             pub_next_reg_r[pub_chip] == 4'd14) ? mcs_confirmed_w : 3'b000;
        assign diag_ram_attack_o[pub_chip] = |mcs_ram_attack_w;
        assign diag_hidden_count_o[2*pub_chip+:2] =
            (reset_n_i && chip_reset_n_w && sampled_retrigger_w &&
             native_publish_w && chip_wr_w && chip_reg_w == 4'd14 &&
             pub_next_reg_r[pub_chip] == 4'd14) ?
                ({1'b0,mcs_confirmed_w[0]} + {1'b0,mcs_confirmed_w[1]} +
                 {1'b0,mcs_confirmed_w[2]}) : 2'd0;
        // Count a new bridge request once, not every pass through a pending
        // de-click fade. Actual accepted DOC HALT->RUN is counted separately.
        wire diag_request_w = reset_n_i && state_r == DIVIDE &&
            division_count_r == 5'd16 && note_restart_raw_r &&
            !declick_pending_r[voice_r] && selected_chip_w == (pub_chip != 0);
        assign diag_restart_request_o[pub_chip] = diag_request_w;
        assign diag_restart_delay_o[pub_chip] = diag_request_w && declick_hold_w;
        always_ff @(posedge clk_i) begin
            if (!reset_n_i || !chip_reset_n_w || !sampled_retrigger_w) begin
                native_attack_pending_r[pub_chip] <= 3'b000;
                native_attack_published_r[pub_chip] <= 3'b000;
            end else begin
                // Publication wins over simultaneous consumption so that
                // the new event accompanies the next coherent snapshot.
                native_attack_published_r[pub_chip] <=
                    (native_attack_published_r[pub_chip] & ~native_consume_w) |
                    (native_publish_w ?
                        (native_attack_pending_r[pub_chip] | native_attack_w |
                         ((chip_wr_w && chip_reg_w == 4'd14 &&
                           pub_next_reg_r[pub_chip] == 4'd14) ?
                          mcs_confirmed_w : 3'b000)) : 3'b000);
                native_attack_pending_r[pub_chip] <= native_publish_w ?
                    3'b000 : (native_attack_pending_r[pub_chip] | native_attack_w);
            end
        end

        integer pub_r;
        always_ff @(posedge clk_i) begin
            if (!reset_n_i || !chip_reset_n_w) begin
                for (pub_r=0; pub_r<16; pub_r=pub_r+1) begin
                    ay_regs[pub_chip][pub_r] <= 8'h00;
                    doc_regs[pub_chip][pub_r] <= 8'h00;
                end
                pub_dirty_r[pub_chip] <= 1'b0;
                pub_next_reg_r[pub_chip] <= 4'd0;
                pub_idle_r[pub_chip] <= '0;
            end else if (chip_wr_w) begin
                // Immediately reflect every physical AY write. The native
                // YM2149 still receives it on the original write strobe.
                ay_regs[pub_chip][chip_reg_w] <= chip_data_w;
                if (!COHERENT_PUBLISH_ENABLE) begin
                    doc_regs[pub_chip][chip_reg_w] <= chip_data_w;
                end else begin
                    pub_dirty_r[pub_chip] <= 1'b1;
                    pub_idle_r[pub_chip] <= '0;
                    // Recognize the original MCS R0..R14 burst. Do not
                    // publish after a partial low/high period update.
                    if (chip_reg_w == pub_next_reg_r[pub_chip]) begin
                        if (chip_reg_w == 4'd14) begin
                            for (pub_r=0; pub_r<16; pub_r=pub_r+1)
                                doc_regs[pub_chip][pub_r] <=
                                    (pub_r == 14) ? chip_data_w :
                                    ay_regs[pub_chip][pub_r];
                            pub_dirty_r[pub_chip] <= 1'b0;
                            pub_next_reg_r[pub_chip] <= 4'd0;
                        end else
                            pub_next_reg_r[pub_chip] <= chip_reg_w + 4'd1;
                    end else
                        pub_next_reg_r[pub_chip] <=
                            (chip_reg_w == 4'd0) ? 4'd1 : 4'd0;
                end
            end else if (COHERENT_PUBLISH_ENABLE &&
                         pub_dirty_r[pub_chip]) begin
                // Bounded publication for keyboard, games and other
                // non-MCS software which write only selected AY registers.
                // 10,800 cycles / 54MHz ~= 200us after the final write.
                if (pub_idle_r[pub_chip] >=
                    COHERENT_IDLE_W'(COHERENT_IDLE_CYCLES-1)) begin
                    for (pub_r=0; pub_r<16; pub_r=pub_r+1)
                        doc_regs[pub_chip][pub_r] <=
                            ay_regs[pub_chip][pub_r];
                    pub_dirty_r[pub_chip] <= 1'b0;
                    pub_next_reg_r[pub_chip] <= 4'd0;
                    pub_idle_r[pub_chip] <= '0;
                end else
                    pub_idle_r[pub_chip] <= pub_idle_r[pub_chip]+1'b1;
            end
        end
    end endgenerate

    always_ff @(posedge clk_i) begin
        if (!reset_n_i) begin
            state_r          <= WAIT_SDRAM;
            return_state_r   <= WAIT_SDRAM;
            wave_word_r      <= 11'd0;
            voice_r          <= 3'd0;
            command_step_r   <= 3'd0;
            first_scan_r     <= 1'b1;
            spacing_r        <= 16'd0;
            pause_r          <= 16'd0;
            cmd_addr_r       <= 8'h00;
            cmd_data_r       <= 8'h00;
            voice_freq_r     <= 16'h0000;
            voice_volume_r   <= 8'h00;
            voice_level_base_r <= 8'd0;
            voice_level_decay_r <= 8'd0;
            voice_level_direct_r <= 1'b0;
            voice_level_active_r <= 1'b0;
            voice_tone_r     <= 1'b0;
            voice_fx_r       <= 1'b0;
            fx_voice_mask_o  <= 6'b0;
            note_restart_r    <= 1'b0;
            voice_declick_hold_r <= 1'b0;
            voice_reset_n_r <= 1'b0;
            voice_period_r <= 12'd0;
            voice_amp_r <= 8'd0;
            voice_env_level_r <= 5'd0;
            voice_zone_r <= 4'd3;
            instrument_zone_o <= 4'd0;
            voice_wtp_r <= 8'd0;
            voice_rts_r <= 8'd0;
            voice_one_shot_r <= 1'b0;
            voice_half_loop_r <= 1'b0;
            voice_release_r <= 1'b0;
            voice_tail_swap_r <= 1'b0;
            tail_init_r <= 1'b1;
            tail_step_r <= 3'd0;
            tail_osc_r[0] <= 3'd6;
            tail_osc_r[1] <= 3'd7;
            for (integer ti=0;ti<2;ti=ti+1) begin
                tail_volume_r[ti] <= 8'd0;
                tail_tick_r[ti] <= 2'd0;
                tail_halt_pending_r[ti] <= 1'b0;
            end
            voice_native_attack_r <= 1'b0;
            note_restart_raw_r <= 1'b0;
            voice_now_r <= 12'd0;
            voice_ind_level_r <= 5'd0;
            voice_ind_done_r <= 1'b1;
            for (vi=0;vi<6;vi=vi+1) begin
                primary_osc_r[vi] <= 3'(vi);
                prev_period_r[vi] <= 12'd0;
                prev_amp_r[vi]    <= 4'd0;
                prev_zone_r[vi]   <= 4'd3;
                prev_one_shot_r[vi] <= 1'b0;
                prev_active_r[vi] <= 1'b0;
                piano_env_r[vi]   <= 8'd0;
                piano_tick_r[vi]  <= 5'd0;
                prev_half_loop_r[vi] <= 1'b0;
                ind_start_r[vi]   <= 12'd0;
                ind_done_r[vi]    <= 1'b1;
                prev_ind_r[vi]    <= 1'b0;
                declick_volume_r[vi] <= 8'd0;
                declick_pending_r[vi] <= 1'b0;
            end
            dividend_r       <= 24'd0;
            quotient_r       <= 24'd0;
            remainder_r      <= 17'd0;
            divisor_r        <= 12'd1;
            division_count_r <= 5'd0;
            ready_o          <= 1'b0;
        end else begin
            case (state_r)
// EDU: Wait until memory can accept the initialization write. A wait state prevents losing a sample word
// EDU: when arbitration is busy.
                WAIT_SDRAM: begin
                    ready_o <= 1'b0;
                    if (sdram_ready_i) begin
                        wave_word_r <= 11'd0;
                        state_r <= (EXTERNAL_INSTRUMENT_ENABLE && external_instrument_i) ? ENABLE_DOC : RAM_FETCH;
                    end
                end

// EDU: Prepare waveform ROM data for loading; synchronous ROM needs a distinct fetch stage.
                RAM_FETCH: begin
                    state_r <= RAM_ISSUE;
                end

                RAM_ISSUE:
                    state_r <= RAM_WAIT;

// EDU: Wait for the SDRAM transaction handshake before advancing.
                RAM_WAIT: begin
                    if (ram_ready_i)
                        state_r <= RAM_RELEASE;
                end

// EDU: Deassert the request between writes so the memory controller sees the next transaction distinctly.
                RAM_RELEASE: begin
                    // Drop WR for one full clock to re-arm SDRAM's
                    // rising-edge request capture before next word.
                    if (wave_word_r == 11'd1407) begin
                        state_r <= ENABLE_DOC;
                    end else begin
                        wave_word_r <= wave_word_r + 1'b1;
                        state_r <= RAM_FETCH;
                    end
                end

// EDU: Initialize the DOC for translator ownership before scanning voices.
                ENABLE_DOC: begin
                    // E1 = $0E enables oscillators 0..7.
                    // Initialize both spare slots before scanning the six logical voices.
                    cmd_addr_r <= 8'hE1;
                    cmd_data_r <= 8'h0E;
                    return_state_r <= TAIL_SERVICE;
                    voice_r <= 3'd0;
                    tail_step_r <= 3'd0;
                    state_r <= DOC_SEND;
                end

// EDU: Start servicing one of the six musical voices using the published AY state.
                VOICE_BEGIN: begin
                    // Live AY shadow captures take effect at the next
                    // voice scan, not asynchronously in the DOC.
                    voice_fx_r <= selected_fx_w;
                    voice_tone_r <= tone_allowed_w && !selected_fx_w;
                    // Native handoff immediately silences this DOC voice;
                    // do not wait through the piano's slow release ramp.
                    voice_reset_n_r <= selected_reset_n_w && !selected_fx_w;
                    // Break before make: remove AY before restarting DOC.
                    if (!selected_fx_w) fx_voice_mask_o[voice_r] <= 1'b0;
                    voice_period_r <= selected_period_w;
                    voice_amp_r <= selected_amp_w;
                    voice_native_attack_r <= native_attack_published_r[selected_chip_w][selected_channel_w];
                    voice_env_level_r <= selected_env_level_w;
                    voice_now_r <= piano_time_r[20:9];
                    divisor_r <= (selected_period_w == 12'd0) ?
                                  12'd1 : selected_period_w;
                    // Left-align legacy 17-bit numerator; keep its scan length.
                    dividend_r <= {17'd93623,7'b0};
                    quotient_r <= 24'd0;
                    remainder_r <= 17'd0;
                    division_count_r <= 5'd17;
                    instrument_zone_o <= 4'd0;
                    voice_one_shot_r <= 1'b0;
                    voice_half_loop_r <= 1'b0;
                    voice_release_r <= 1'b0;
                    state_r <= a2_bank_w ? ZONE_FETCH : DIVIDE;
                end

                // Sequential ascending period bounds; no sixteen-way
                // comparator/priority encoder on the 54 MHz critical path.
                ZONE_FETCH: state_r <= ZONE_CHECK;
// EDU: Resolve the applicable zone and articulation before pitch calculation; changing zones may require a
// EDU: controlled restart.
                ZONE_CHECK: begin
                    if (voice_period_r <= instrument_desc_i[11:0] ||
                        instrument_zone_o == 4'd15) begin
                        voice_zone_r <= instrument_zone_o;
                        voice_wtp_r <= instrument_desc_i[23:16];
                        // Private RTS bit 7 marks attack then second-half loop.
                        // RTS bit 6 selects the upper 64KiB in A2I3 banks.
                        voice_rts_r <= {instrument_desc_i[57],instrument_desc_i[30:24]};
                        dividend_r <= instrument_desc_i[55:32];
                        // 0=loop, 1=attack-only, 2=attack+sustain with
                        // generated release, 3=attack+sustain no tail.
                        voice_one_shot_r <= instrument_desc_i[57:56] == 2'd1;
                        voice_half_loop_r <= instrument_desc_i[57];
                        voice_release_r <= instrument_desc_i[57:56] == 2'd2 &&
                            instrument_profile_w == 2'd0;
                        division_count_r <= 5'd24;
                        state_r <= DIVIDE;
                    end else begin
                        instrument_zone_o <= instrument_zone_o + 1'b1;
                        state_r <= ZONE_FETCH;
                    end
                end

// EDU: Iterative fixed-point division computes the DOC frequency word. Reusing a small arithmetic datapath
// EDU: across voices saves area versus parallel combinational dividers; the Apple write rate allows the
// EDU: latency.
                DIVIDE: begin
                    // All four articulation stages overlap the unchanged
                    // frequency division. No DOC strobe or scan is added.
                    if (division_count_r == 5'd17) begin
                        voice_zone_r <= selected_zone_w;
                        note_restart_raw_r <= note_restart_w;
                        voice_ind_level_r <= ind_level_w;
                        voice_ind_done_r <= ind_finished_w;
                    end
                    if (division_count_r == 5'd16) begin
                        voice_declick_hold_r <= declick_hold_w;
                        voice_tail_swap_r <= tail_swap_w;
                        note_restart_r <= note_restart_effective_w;
                    end
                    if (division_count_r == 5'd15) begin
                        if (voice_tail_swap_r) begin
                            // Spare is halted; old primary becomes release tail.
                            primary_osc_r[voice_r] <= tail_osc_r[selected_chip_w];
                            tail_osc_r[selected_chip_w] <= physical_voice_w;
                            tail_volume_r[selected_chip_w] <= declick_volume_r[voice_r];
                            tail_tick_r[selected_chip_w] <= 2'd0;
                        end
                        if (DECLICK_ENABLE)
                            declick_pending_r[voice_r] <= voice_declick_hold_r;
                        // Do not change pitch, WTP, or AY shadow during release.
                        if (!voice_declick_hold_r) begin
                            prev_active_r[voice_r] <= selected_note_active_w;
                            prev_period_r[voice_r] <= voice_period_r;
                            prev_amp_r[voice_r] <= voice_ind_w ? {3'b000,voice_amp_r[5]} :
                                (voice_amp_r[4] ? 4'd0 : voice_amp_r[3:0]);
                            prev_ind_r[voice_r] <= voice_ind_w;
                            // Only the addressed note gets a fresh timestamp.
                            // Latch completion to prevent resurrection on wrap.
                            if (!voice_ind_w || !selected_note_active_w)
                                ind_done_r[voice_r] <= 1'b1;
                            else if (note_restart_r) begin
                                ind_start_r[voice_r] <= voice_now_r;
                                ind_done_r[voice_r] <= 1'b0;
                            end else if (voice_ind_done_r)
                                ind_done_r[voice_r] <= 1'b1;
                            prev_zone_r[voice_r] <= voice_zone_r;
                            prev_one_shot_r[voice_r] <= a2_bank_w && voice_one_shot_r;
                            // History bit qualifies generated release (tail or slow mute).
                            prev_half_loop_r[voice_r] <= a2_bank_w && voice_release_r;
                            if (!selected_note_active_w) begin
                                piano_env_r[voice_r] <= 8'd0;
                                piano_tick_r[voice_r] <= 5'd0;
                            end else if (note_restart_r) begin
                                piano_env_r[voice_r] <= 8'hFF;
                                piano_tick_r[voice_r] <= 5'd0;
                            end else if (!voice_amp_r[4] && PIANO_ENVELOPE_ENABLE) begin
                                if (piano_tick_r[voice_r] == ((a2_bank_w && voice_half_loop_r) ? 5'd31 : 5'd15)) begin
                                    piano_tick_r[voice_r] <= 5'd0;
                                    if (piano_env_r[voice_r] > piano_floor_w)
                                        piano_env_r[voice_r] <= piano_env_r[voice_r] - 1'b1;
                                    else if (piano_env_r[voice_r] < piano_floor_w)
                                        piano_env_r[voice_r] <= piano_floor_w;
                                end else piano_tick_r[voice_r] <= piano_tick_r[voice_r]+1'b1;
                            end
                        end
                        // AY amplitude bit 4 selects the actual, clocked 32-step
                        // envelope from the existing YM2149 core. Fixed levels
                        // share the logarithmic law; RESET/tone-off force mute.
                        // Do not reshape the keyboard's real AY R13 envelope.
                        // Fixed-volume MCS notes get a mild one-shot piano decay.
                        // Use the original VOICE_BEGIN snapshot and pre-update history.
                        // Only external A2I2 one-shot tonal voices use the
                        // sampled velocity curve. Real AY envelope and
                        // explicit note tokens retain the original law.
                        voice_level_base_r <=
                            (a2_bank_w && (voice_one_shot_r || voice_half_loop_r) && !voice_ind_w &&
                             !voice_amp_r[4] && !voice_fx_r) ?
                            sampled_fixed_level(voice_amp_r[3:0]) :
                            (!external_instrument_i && !voice_ind_w &&
                             !voice_amp_r[4] && !voice_fx_r) ?
                            builtin_fixed_level(voice_amp_r[3:0]) :
                            ym_level(
                                voice_ind_w ? (note_restart_r ? 5'd31 : voice_ind_level_r) :
                                (voice_amp_r[4] ? voice_env_level_r :
                                 {voice_amp_r[3:0],voice_amp_r[3]}));
                        voice_level_decay_r <= note_restart_r ? 8'hFF :
                            ((piano_env_r[voice_r] < piano_floor_w) ?
                                piano_floor_w : piano_env_r[voice_r]);
                        voice_level_direct_r <= voice_amp_r[4] ||
                                                !PIANO_ENVELOPE_ENABLE || sustain_only_w;
                        voice_level_active_r <= selected_note_active_w;
                    end
                    if (division_count_r == 5'd14) begin
                        voice_volume_r <= DECLICK_ENABLE ?
                            declick_next_volume_w : calculated_volume_w;
                        if (DECLICK_ENABLE)
                            declick_volume_r[voice_r] <= declick_next_volume_w;
                    end
                    remainder_r <= subtract_valid_w ?
                                   subtract_w : shifted_remainder_w;
                    dividend_r <= {dividend_r[22:0], 1'b0};
                    quotient_r <= next_quotient_w;
                    division_count_r <= division_count_r - 1'b1;
                    if (division_count_r == 5'd1) begin
                        // Keep FC unchanged; vary only the DOC resolution in RTS.
                        voice_freq_r <= (|next_quotient_w[23:16]) ?
                                        16'hFFFF :
                                        next_quotient_w[15:0];
                        // Fade-only scans must not touch FC/WTP/RTS.
                        command_step_r <= voice_declick_hold_r ? 3'd5 :
                            (first_scan_r || note_restart_r || voice_tail_swap_r) ? 3'd0 : 3'd3;
                        state_r <= VOICE_COMMAND;
                    end
                end

// EDU: Sequence the required oscillator register updates based on the note and articulation decision.
                VOICE_COMMAND: begin
                    // INIT: HALT, WTP, RTS. Every scan: FL, FH,
                    // VOL, CTRL. Avoid retriggering oscillators
                    // each scan by not repeating the HALT command.
                    case (command_step_r)
                        3'd0: begin
                            cmd_addr_r <= 8'hA0 + {5'b0, physical_voice_w};
                            cmd_data_r <= (voice_r < 3'd3) ?
                                          8'h11 : 8'h01;
                        end
                        3'd1: begin
                            cmd_addr_r <= 8'h80 + {5'b0, physical_voice_w};
                            cmd_data_r <= a2_bank_w ? voice_wtp_r : zone_wtp(prev_zone_r[voice_r][2:0]);
                        end
                        3'd2: begin
                            cmd_addr_r <= 8'hC0 + {5'b0, physical_voice_w};
                            cmd_data_r <= a2_bank_w ? voice_rts_r : {2'b00, voice_wts_w, SUSTAIN_RES};
                        end
                        3'd3: begin
                            cmd_addr_r <= 8'h00 + {5'b0, physical_voice_w};
                            cmd_data_r <= voice_freq_r[7:0];
                        end
                        3'd4: begin
                            cmd_addr_r <= 8'h20 + {5'b0, physical_voice_w};
                            cmd_data_r <= voice_freq_r[15:8];
                        end
                        3'd5: begin
                            cmd_addr_r <= 8'h40 + {5'b0, physical_voice_w};
                            cmd_data_r <= voice_volume_r;
                        end
                        default: begin
                            cmd_addr_r <= 8'hA0 + {5'b0, physical_voice_w};
                            cmd_data_r <= {3'b000,(voice_r < 3'd3),1'b0,
                                1'b0, (a2_bank_w && prev_one_shot_r[voice_r]),
                                !voice_should_run_w};
                        end
                    endcase
                    return_state_r <= VOICE_NEXT;
                    // A naturally completed one-shot must stay halted until a
                    // genuine new attack. Do not issue another RUN on a scan.
                    if (command_step_r == 3'd6 && a2_bank_w &&
                        prev_one_shot_r[voice_r] && voice_should_run_w &&
                        (voice_declick_hold_r || (!first_scan_r && !note_restart_r && !voice_tail_swap_r)))
                        state_r <= VOICE_NEXT;
                    else state_r <= DOC_SEND;
                end

// EDU: Issue a DOC write after the parameters and address are ready.
                DOC_SEND: begin
                    // One logic-clock-wide /CS pulse. doc5503's
                    // own host state machine accepts the command
                    // in a later oscillator slot; space writes.
                    spacing_r <= 16'(HOST_SPACING_CYCLES);
                    state_r <= DOC_GAP;
                end

// EDU: Space writes so the DOC host interface has time to accept them.
                DOC_GAP: begin
                    if (spacing_r == 16'd0)
                        state_r <= return_state_r;
                    else
                        spacing_r <= spacing_r - 1'b1;
                end

// EDU: Move to the next voice instead of instantiating six independent controllers.
                VOICE_NEXT: begin
                    if (command_step_r == 3'd6) begin
                        // DOC VOL=0/HALT commands have completed their
                        // existing host-spacing interval before AY is enabled.
                        fx_voice_mask_o[voice_r] <= voice_fx_r;
                        if (voice_r == 3'd5) begin
                            voice_r <= 3'd0;
                            tail_step_r <= 3'd0;
                            state_r <= TAIL_SERVICE;
                        end else begin
                            voice_r <= voice_r + 1'b1;
                            state_r <= VOICE_BEGIN;
                        end
                    end else begin
                        command_step_r <= command_step_r + 1'b1;
                        state_r <= VOICE_COMMAND;
                    end
                end

// EDU: Service fading release/tail state when enabled; manage spare oscillator ownership without resetting
// EDU: the surviving note's phase.
                TAIL_SERVICE: begin
                    // Steps 0/1 service left, 2/3 right; 4 resumes scan.
                    // A quiet spare is explicitly HALTed before it can
                    // be allocated again. No FC/WTP/RTS changes to tails.
                    if (tail_step_r == 3'd4) begin
                        if (tail_init_r) begin
                            tail_init_r <= 1'b0;
                            state_r <= VOICE_BEGIN;
                        end else begin
                            first_scan_r <= 1'b0;
                            ready_o <= 1'b1;
                            pause_r <= 16'(SCAN_PAUSE_CYCLES);
                            state_r <= SCAN_PAUSE;
                        end
                    end else begin
                        tail_step_r <= tail_step_r + 1'b1;
                        if (!tail_step_r[0]) begin
                            if (tail_init_r || (tail_vol_w != 0 &&
                                (tail_reset_w || tail_tick_r[tail_side_w] == 2'd2))) begin
                                tail_tick_r[tail_side_w] <= 2'd0;
                                tail_volume_r[tail_side_w] <= tail_init_r ? 8'd0 : tail_next_w;
                                tail_halt_pending_r[tail_side_w] <= tail_init_r || (tail_next_w == 0);
                                cmd_addr_r <= 8'h40 + {5'b0,tail_osc_r[tail_side_w]};
                                cmd_data_r <= tail_init_r ? 8'd0 : tail_next_w;
                                return_state_r <= TAIL_SERVICE;
                                state_r <= DOC_SEND;
                            end else if (tail_vol_w != 0)
                                tail_tick_r[tail_side_w] <= tail_tick_r[tail_side_w] + 1'b1;
                        end else if (tail_halt_pending_r[tail_side_w]) begin
                            cmd_addr_r <= 8'hA0 + {5'b0,tail_osc_r[tail_side_w]};
                            cmd_data_r <= tail_side_w ? 8'h01 : 8'h11;
                            tail_halt_pending_r[tail_side_w] <= 1'b0;
                            return_state_r <= TAIL_SERVICE;
                            state_r <= DOC_SEND;
                        end
                    end
                end

// EDU: Bound scan activity between passes to avoid spending every logic cycle on unchanged registers.
                SCAN_PAUSE: begin
                    if (pause_r == 16'd0)
                        state_r <= VOICE_BEGIN;
                    else
                        pause_r <= pause_r - 1'b1;
                end

                default:
                    state_r <= WAIT_SDRAM;
            endcase
        end
    end
endmodule
