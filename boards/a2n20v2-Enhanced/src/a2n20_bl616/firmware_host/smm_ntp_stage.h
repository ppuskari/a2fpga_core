#ifndef SMM_NTP_STAGE_H
#define SMM_NTP_STAGE_H
#include "sdram_manager.h"
enum { SMM_STAGE_IDLE=0,SMM_STAGE_RECEIVING=1,SMM_STAGE_READY=2,SMM_STAGE_FAULT=3 };
typedef struct {smm_region_t region;uint32_t received,crc;uint32_t fault_addr, read_retries, burst_write_bytes, burst_read_bytes, burst_write_fallbacks, burst_read_fallbacks;uint32_t read_frames[4],read_misses[3],read_promotions;uint32_t scan_burst_bytes,scan_bytewise_bytes,scan_segment_retries,scan_full_retries,scan_frames[4];uint32_t scan_bad_end,scan_bad_expected,scan_bad_actual,scan_full_bad_end,scan_full_bad_expected,scan_full_bad_actual;uint32_t bit5_high,bit5_low,other_bits,first_bad_addr;uint8_t first_bad_expected,first_bad_actual;uint8_t state,fault_expected,fault_actual,fault_reason,scan_verified;} smm_stage_info_t;
/* Single writer: media task. Hardware binding is not yet implemented.
 * A consumer must quiesce and drain hardware before releasing its lease. */
bool smm_ntp_begin(uint32_t bytes);
bool smm_ntp_push(const uint8_t *data,uint16_t bytes);
bool smm_ntp_commit(uint32_t expected_crc);
/* Bounded diagnostic steps; 0=more, 1=done, -1=fault. */
int smm_ntp_generate_step(void);
int smm_ntp_scan_step(void);
void smm_ntp_fault(void);
bool smm_ntp_abort(void);
bool smm_ntp_acquire(smm_region_t *out);
bool smm_ntp_release(smm_handle_t handle);
smm_stage_info_t smm_ntp_info(void);
/* Verified-file reads only; offset is relative to NTP, never physical. */
#define SMM_NTP_READ_MAX 32u
uint16_t smm_ntp_read(uint32_t offset,uint8_t *data,uint16_t capacity);
/* A7R1 synthetic test owns only a private SMM_MEDIA allocation. */
#define SMM_DIAG_BYTES (256u*1024u)
typedef struct {
    uint32_t tested,errors,bit5_high,bit5_low,other_bits,first_addr;
    uint8_t first_expected,first_actual;
} smm_diag_count_t;
typedef struct {
    uint32_t base;
    unsigned write_modes,read_modes;
    smm_diag_count_t counts[2][3]; /* write BYTE/BURST; read SINGLE/BYTE/BURST */
} smm_diag_info_t;
bool smm_diag_begin(void);
bool smm_diag_active(void);
bool smm_diag_abort(void);
int smm_diag_step(void); /* 0=busy, 1=done, -1=cleanup failure */
const smm_diag_info_t *smm_diag_info(void);
/* MCU-only lease control for M6C. Never frees a window without drain ACK. */
#ifdef A2_SMM_STREAM
bool smm_stream_boot_guard(void);
bool smm_stream_bind(uint32_t expected_crc);
uint8_t smm_stream_bind_error(void);
uint8_t smm_stream_bind_status(void);
bool smm_stream_unbind(void);
bool smm_stream_bound(void);
#endif
#endif
