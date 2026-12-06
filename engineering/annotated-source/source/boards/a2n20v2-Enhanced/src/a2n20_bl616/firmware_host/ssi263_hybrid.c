// EDU: EDUCATIONAL READING COPY - NOT A BUILD TARGET
// EDU: Baseline: 83b407a5c2a4d93fc513930e039e699ea4886719
// EDU: Original path: boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/ssi263_hybrid.c
// EDU: Original blob: 15ee079148288ee38ba9b22e6b2613dec9c7f5d1
// EDU: Remove only EDU-marked lines to recover the original fetched source.
// EDU: BL616 speech renderer consumes FPGA SSI register events and produces mono PCM. The FPGA still owns
// EDU: Apple A/R handshake and timing. Default 22.05 kHz source reduces DSP and SPI traffic by half versus
// EDU: 44.1 kHz while preserving acceptable voice quality; rate negotiation supports 11.025 or 44.1 kHz
// EDU: fallback. The firmware uses the Pico reference DSP with single-precision compilation, fast cosine
// EDU: lookup optimization and carrierless digital output specific to this build. Avoid rendering
// EDU: meaningless silence: when idle and capability permits, suspend delivery, keep event tracking and
// EDU: advance reference time on resume. This separates intentional silence from real underrun. The FIFO
// EDU: watermark absorbs scheduling variation; events, mode changes and PCM resume must be handled
// EDU: coherently. This is a validated approximation, not transistor-exact speech.
// EDU: Original code and notices follow.
/*
 * P10 SSI263 hybrid audio renderer for BL616 firmware_host.
 *
 * New FPGA XFER space 5: 8B host write event
 *  [addr,data,seq16LE,xck32LE], auto-pop after last byte.
 * XFER space 4 read @0x800000: 24B transport status.
 * XFER space 4 write @0: mono PCM16LE, 44.1/22.05/11.025 kHz.
 * XFER space 4 write @0x800000: PCM ring reset.
 * XFER space 4 write @0x800001: rate code 0/1/2 (new FPGA only).
 * FPGA holds each low-rate source sample for 1/2/4 HDMI audio ticks.
 *
 * Audio latency is ~12-46 ms depending on occupancy; SSI A/R remains
 * entirely FPGA-owned. Model renders future PCM on each service turn.
 * This first experiment intentionally does NOT claim timestamp-exact
 * speech alignment or real-time MCU scheduling qualification.
 */
#include <stdint.h>
#include <stdbool.h>
#include <string.h>
#include <stdio.h>
#include "FreeRTOS.h"
#include "task.h"
#include "bflb_mtimer.h"
#include "fpga_spi.h"
#include "osd_console.h"
#include "ssi263.h"
#include "ssi263_hybrid.h"
#include "ssi263_digital_idle.h"

/* J2R10: remove nonessential R10/R11 speech profiling and steady P10 logs.
 * Audio synthesis, event FIFO sequencing, overflow checks and ACK paths
 * remain active. Explicitly opt in when revisiting SSI263 development. */
#ifndef SSI263_DIAG_COUNTERS
#define SSI263_DIAG_COUNTERS 0
#endif

#define SSI_PCM_SPACE      4u
#define SSI_EVENTS_SPACE   5u
#define SSI_STATUS_ADDR    0x800000u
#define SSI_RATE_ADDR      0x800001u
#define SSI_SUSPEND_ADDR   0x800002u
#define SSI_SUSPEND_CAP    0xB7u
#ifndef SSI263_PCM_RATE_DIV
#define SSI263_PCM_RATE_DIV 2u /* 1=44.1k; 2=22.05k default; 4=11.025k */
#endif
#if SSI263_PCM_RATE_DIV != 1 && SSI263_PCM_RATE_DIV != 2 && SSI263_PCM_RATE_DIV != 4
#error "SSI263_PCM_RATE_DIV must be 1, 2, or 4"
#endif
#define BLOCK_SAMPLES      128u
#define BLOCK_BYTES        (2u*BLOCK_SAMPLES)
#define EVENTS_PER_BURST   12u
#define STATUS_LEN         28u /* + R11 PCM suspend capability/ACK */
#define TARGET_BUFFER      1024u
#define XCK_HZ             1020000.0f
/* R10: conservative powered-idle threshold. A/R alone never gates audio. */
#define SSI263_IDLE_QUIET_MS 2500u

static uint8_t status_buf[STATUS_LEN];
static uint8_t events_buf[EVENTS_PER_BURST*8u];
static uint8_t pcm_buf[BLOCK_BYTES];
static real float_samples[BLOCK_SAMPLES+1u];
static short signed_samples[BLOCK_SAMPLES+1u];

// EDU: Decode little-endian transport fields from byte buffers.
static uint32_t read16(const uint8_t *b)
{
    return (uint32_t)b[0] | ((uint32_t)b[1]<<8);
}
// EDU: Decode sequence/timestamp/status values without assuming alignment.
static uint32_t read32(const uint8_t *b)
{
    return (uint32_t)b[0] | ((uint32_t)b[1]<<8) |
       ((uint32_t)b[2]<<16) | ((uint32_t)b[3]<<24);
}
// EDU: Read and validate transport state and occupancy before producing audio.
static bool read_status(void)
{
    fpga_spi_xfer_read(SSI_PCM_SPACE,SSI_STATUS_ADDR,
                       status_buf,STATUS_LEN);
    return status_buf[0]=='S' && status_buf[1]=='P' &&
           status_buf[2]==1 && status_buf[22]=='P' &&
           status_buf[23]=='1';
}
// EDU: Reset the PCM FIFO and error state at controlled mode/rate boundaries.
static void ring_reset(void)
{
    uint8_t one=1;
    fpga_spi_xfer_write(SSI_PCM_SPACE,SSI_STATUS_ADDR,&one,1);
}

/* R11: new FPGA capability is mandatory for the pause handshake. An old
 * R6 FPGA must continue operating with unchanged R10 zero-PCM behavior.
 * Acknowledgment is a readback of the state; never infer success from SPI
 * write completion alone. Paused means ONLY PCM is stopped: events remain live. */
// EDU: Write suspend/resume request and verify capability/ACK; don't assume an old FPGA supports it.
static bool set_pcm_suspend(bool suspend)
{
    const uint8_t request=suspend ? 1u : 0u;
    for(unsigned attempt=0;attempt<3u;attempt++) {
        fpga_spi_xfer_write(SSI_PCM_SPACE,SSI_SUSPEND_ADDR,&request,1u);
        if(read_status() && status_buf[26]==SSI_SUSPEND_CAP &&
           status_buf[27]==request)return true;
        vTaskDelay(pdMS_TO_TICKS(1));
    }
    return false;
}

/* Old P10 FPGA returns 0x31 for the optional capability byte and must
 * continue receiving 44.1 kHz PCM. New FPGA: require write/readback ACK
 * before creating the software synthesizer at the lower rate. */
// EDU: Request rate divider, verify acknowledgement and fall back to legacy 44.1 kHz behavior when
// EDU: appropriate.
static unsigned configure_pcm_rate(void)
{
    if(status_buf[24]!=0xA6u)return 1u;
    const uint8_t wanted=(SSI263_PCM_RATE_DIV==4u)?2u:
                         (SSI263_PCM_RATE_DIV==2u)?1u:0u;
    for(unsigned attempt=0;attempt<3u;attempt++) {
        fpga_spi_xfer_write(SSI_PCM_SPACE,SSI_RATE_ADDR,&wanted,1u);
        if(read_status() && status_buf[24]==0xA6u &&
           status_buf[25]==wanted)return SSI263_PCM_RATE_DIV;
        vTaskDelay(pdMS_TO_TICKS(1));
    }
    /* A mismatched source and HDMI divider would corrupt timing. Explicitly
     * restore 44.1k and insist on an ACK; otherwise refuse speech startup. */
    const uint8_t fallback=0;
    fpga_spi_xfer_write(SSI_PCM_SPACE,SSI_RATE_ADDR,&fallback,1u);
    if(read_status() && status_buf[24]==0xA6u && status_buf[25]==0u)
        return 1u;
    return 0u;
}

/* Log a mismatch without pretending the SSI model is synchronized.
 * If a FIFO overflow occurs the CPU event stream is no longer complete;
 * power-cycle/restart is required for speech accuracy. */
// EDU: Consume register events, schedule DSP blocks only as needed, maintain idle/suspend transitions and
// EDU: keep PCM transport within FIFO budget.
void ssi263_hybrid_task(void *arg)
{
    (void)arg;
    ssi263_params params;
    ssi263_default_params(&params);
    params.xck_hz=XCK_HZ;
    while(!read_status())vTaskDelay(pdMS_TO_TICKS(100));
    const unsigned pcm_rate_div=configure_pcm_rate();
    if(!pcm_rate_div) {
        osd_log("P10 SSI263: RATE MODE ACK FAILED");
        vTaskDelete(NULL);
        return;
    }
    const unsigned pcm_hz=44100u/pcm_rate_div;
#if SSI263_DIAG_COUNTERS
    const uint32_t block_budget_us=(uint32_t)
          ((uint64_t)BLOCK_SAMPLES*1000000u*pcm_rate_div/44100u);
#endif
    ssi263 *chip=ssi263_new(&params,ssi263_default_rom(),(real)pcm_hz);
    if(!chip) {
        osd_log("P10 SSI263: MODEL INIT FAILED");
        vTaskDelete(NULL);
        return;
    }
    uint16_t expect_seq=0;
    bool seq_valid=false,active=false,fault=false;
#if SSI263_DIAG_COUNTERS
    uint32_t total_blocks=0,slow_blocks=0,late_events=0,last_report_ms=0;
    uint32_t prev_blocks=0,peak_model_us=0,peak_spi_us=0;
    uint32_t over_budget_blocks=0,prev_over_budget=0;
    uint32_t report_interval_ms=10000u;
#endif
    ssi263_digital_idle idle;
    ssi263_digital_idle_init(&idle,pcm_hz,SSI263_IDLE_QUIET_MS);
#if SSI263_DIAG_COUNTERS
    uint32_t prev_skipped_blocks=0u;
#endif

    ring_reset();
    (void)read_status(); /* re-read after reset/rate selection for capability */
    bool pcm_suspend_supported=(status_buf[26]==SSI_SUSPEND_CAP);
    bool pcm_suspended=false;
    uint64_t suspend_begin_us=0;
#if SSI263_DIAG_COUNTERS
    uint32_t pcm_pause_count=0,pcm_resume_count=0,pcm_pause_failures=0;
#endif
#if SSI263_DIAG_COUNTERS
    osd_log("P10 SSI263: Pico C hybrid online");
    osd_log("P10 SOURCE=%uHZ DIV=%u",pcm_hz,pcm_rate_div);
    osd_log("P10 R10: NATIVE ATTACK, NO CARRIER");
    osd_log("P10 R11: SPI PCM PAUSE CAP=%u",(unsigned)pcm_suspend_supported);
    osd_log("P10 R10: IDLE SKIP AFTER 2500MS");
    osd_log("P10 R8: FAST VOICED COS LUT512");
#endif
    for(;;) {
        if(!read_status()) {
            active=false;seq_valid=false;fault=true;
            ssi263_digital_idle_reset(&idle);
            vTaskDelay(pdMS_TO_TICKS(20));
            continue;
        }
        const unsigned event_count=(unsigned)read16(status_buf+8);
        if(read16(status_buf+14)!=0)fault=true;
        unsigned burst=event_count>EVENTS_PER_BURST ?
               EVENTS_PER_BURST : event_count;

        if(burst) {
            /* Resume the FPGA before consuming Apple SSI events. On failure,
             * leave the event FIFO intact and retry; no first phoneme lost. */
            if(pcm_suspended) {
                if(!set_pcm_suspend(false)) {
#if SSI263_DIAG_COUNTERS
                    ++pcm_pause_failures;
#endif
                    osd_log("P10 R11: PCM RESUME ACK FAILED");
                    vTaskDelay(pdMS_TO_TICKS(2));
                    continue;
                }
                pcm_suspended=false;
#if SSI263_DIAG_COUNTERS
                ++pcm_resume_count;
#endif
                uint64_t now_us=bflb_mtimer_get_time_us();
                if(now_us>suspend_begin_us) {
                    /* Lazy virtual-time catchup. The model was already
                     * outputting exact zero and A/R ready before sleep. */
                    ssi263_skip(chip,(real)(now_us-suspend_begin_us)/1000000.0f);
                }
            }
            /* Any SSI write wakes BEFORE applying it; no time-since-write mute. */
            ssi263_digital_idle_write(&idle);
            fpga_spi_xfer_read(SSI_EVENTS_SPACE,0,events_buf,
                                (uint16_t)(burst*8u));
            for(unsigned i=0;i<burst;i++) {
                const uint8_t *e=events_buf+i*8u;
                uint8_t reg=e[0],value=e[1];
                uint16_t seq=(uint16_t)read16(e+2);
                uint32_t stamp=read32(e+4);
                if(seq_valid && seq!=expect_seq) {
                    fault=true;
#if SSI263_DIAG_COUNTERS
                    ++late_events;
#endif
                }
                expect_seq=(uint16_t)(seq+1u);
                seq_valid=true;
                (void)stamp;
                if(reg>7u){fault=true;continue;}
                ssi263_write(chip,reg,value);
                if(reg==3u) {
                    active=(value&0x80u)==0u;
                    if(!active) {
                        ring_reset();
                        ssi263_digital_idle_reset(&idle);
                    }
                }
            }
            if(event_count>burst)continue;
        }
        if(fault) {
            // Preserve Apple-visible bus operation, but never emit audio
            // from an unknown/dropped phoneme sequence.
            ring_reset();
            pcm_suspended=false;
            active=false;
            ssi263_digital_idle_reset(&idle);
            if(read16(status_buf+14)==0)
                fault=false; // clear after reset; next CTL re-arms speech
            vTaskDelay(pdMS_TO_TICKS(5));
            continue;
        }
        const unsigned buffered=(unsigned)read16(status_buf+4);
        const unsigned free_space=(unsigned)read16(status_buf+6);
        if(active && !pcm_suspended && buffered<TARGET_BUFFER &&
           free_space>=BLOCK_SAMPLES) {
#if SSI263_DIAG_COUNTERS
            uint64_t begin=bflb_mtimer_get_time_us();
#endif
            if(ssi263_digital_idle_can_skip(&idle,ssi263_request(chip)!=0)) {
                /* Software model time advances, but the costly per-sample
                 * filter/glottal/noise synthesis is skipped. No change to
                 * the FPGA PCM protocol or FIFO fill cadence. */
                ssi263_skip(chip,(real)BLOCK_SAMPLES/(real)pcm_hz);
                memset(signed_samples,0,BLOCK_SAMPLES*sizeof(signed_samples[0]));
                ssi263_digital_idle_skipped(&idle);
            } else {
                long count=ssi263_run(chip,BLOCK_SAMPLES,float_samples);
                if(count!=BLOCK_SAMPLES) {
                    fault=true;
                    continue;
                }
                ssi_pcm16(float_samples,BLOCK_SAMPLES,
                          params.output_gain,signed_samples);
                /* Qualify only exact PCM16 zeros with A/R asserted.
                 * No nonzero vowel, fricative, noise, or release is muted. */
                ssi263_digital_idle_observe(&idle,signed_samples,
                                           BLOCK_SAMPLES,ssi263_request(chip)!=0);
            }
            for(unsigned j=0;j<BLOCK_SAMPLES;j++) {
                uint16_t v=(uint16_t)signed_samples[j];
                pcm_buf[j*2]=(uint8_t)v;
                pcm_buf[j*2+1]=(uint8_t)(v>>8);
            }
#if SSI263_DIAG_COUNTERS
            uint64_t end_model=bflb_mtimer_get_time_us();
#endif
            fpga_spi_xfer_write(SSI_PCM_SPACE,0,pcm_buf,BLOCK_BYTES);
#if SSI263_DIAG_COUNTERS
            uint64_t end_spi=bflb_mtimer_get_time_us();
            uint32_t model_us=(uint32_t)(end_model-begin);
            uint32_t spi_us=(uint32_t)(end_spi-end_model);
            uint32_t total_us=(uint32_t)(end_spi-begin);
            if(model_us>peak_model_us)peak_model_us=model_us;
            if(spi_us>peak_spi_us)peak_spi_us=spi_us;
            ++total_blocks;
#endif
            /* Enter FPGA PCM suspension only after the same R10 2.5s
             * exact-zero/A-R qualification. The FPGA flushes queued
             * zeros and outputs silence without underrun accounting.
             * Events and XCK timestamps remain available for wake. */
            if(pcm_suspend_supported && idle.skipping && !pcm_suspended) {
                if(set_pcm_suspend(true)) {
                    pcm_suspended=true;
                    suspend_begin_us=bflb_mtimer_get_time_us();
#if SSI263_DIAG_COUNTERS
                    ++pcm_pause_count;
#endif
                } else {
#if SSI263_DIAG_COUNTERS
                    ++pcm_pause_failures;
#endif
                    osd_log("P10 R11: PCM PAUSE ACK FAILED");
                    /* A paused FPGA that cannot ACK is not safe for audio.
                     * Explicit ring reset clears suspend, so fall back
                     * to R10 zero-PCM feed on this session. */
                    ring_reset();
                    pcm_suspend_supported=false;
                    ssi263_digital_idle_reset(&idle);
                }
            }
            /* 128 samples: 2.902/5.805/11.610 ms at div 1/2/4.
             * Scale the prior 2.5 ms guard with the source rate so SLOW
             * means comparable headroom across all three modes. */
#if SSI263_DIAG_COUNTERS
            if(total_us>2500u*pcm_rate_div)++slow_blocks;
            if(total_us>block_budget_us)++over_budget_blocks;
#endif
        } else {
            // Yield voluntarily even under high-priority audio service;
            // leave USB/SD/virtual-disk network firmware responsive.
            vTaskDelay(pdMS_TO_TICKS(1));
        }
#if SSI263_DIAG_COUNTERS
        uint32_t ms=(uint32_t)bflb_mtimer_get_time_ms();
        if((uint32_t)(ms-last_report_ms)>=report_interval_ms) {
            uint32_t elapsed_ms=(uint32_t)(ms-last_report_ms);
            uint32_t window_blocks=total_blocks-prev_blocks;
            uint32_t window_over=over_budget_blocks-prev_over_budget;
            uint32_t rate=elapsed_ms ?
                (uint32_t)((uint64_t)window_blocks*BLOCK_SAMPLES*1000u/
                           elapsed_ms) : 0;
            last_report_ms=ms;
            prev_blocks=total_blocks;
            prev_over_budget=over_budget_blocks;
            // Keep lines below 39 columns; old format cut SEQGAP off.
            osd_log("P10 B=%lu S=%lu G=%lu",
                    (unsigned long)total_blocks,
                    (unsigned long)slow_blocks,
                    (unsigned long)late_events);
            osd_log("P10 RATE=%lu/S OVR=%lu FIFO=%u",
                    (unsigned long)rate,
                    (unsigned long)window_over,
                    (unsigned)read16(status_buf+4));
            osd_log("P10 CPU=%luUS SPI=%luUS UND=%lu",
                    (unsigned long)peak_model_us,
                    (unsigned long)peak_spi_us,
                    (unsigned long)read16(status_buf+10));
            /* SK is this reporting window. WAKE is cumulative events
             * that arrived while synthesis was skipped; Q is current state. */
            osd_log("P10 R11 PA=%lu RE=%lu ERR=%lu",
                    (unsigned long)pcm_pause_count,
                    (unsigned long)pcm_resume_count,
                    (unsigned long)pcm_pause_failures);
            osd_log("P10 R10 SK=%lu WAKE=%lu Q=%u",
                    (unsigned long)(idle.skipped_blocks-prev_skipped_blocks),
                    (unsigned long)idle.wakes,
                    (unsigned)idle.skipping);
            prev_skipped_blocks=idle.skipped_blocks;
            peak_model_us=0;
            peak_spi_us=0;
        }
#endif
    }
}
