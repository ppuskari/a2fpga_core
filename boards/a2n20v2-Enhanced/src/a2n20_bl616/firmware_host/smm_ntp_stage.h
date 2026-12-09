#ifndef SMM_NTP_STAGE_H
#define SMM_NTP_STAGE_H
#include "sdram_manager.h"
enum { SMM_STAGE_IDLE=0,SMM_STAGE_RECEIVING=1,SMM_STAGE_READY=2,SMM_STAGE_FAULT=3 };
typedef struct {smm_region_t region;uint32_t received,crc;uint8_t state;} smm_stage_info_t;
/* Single writer: media task. Staging-only experiment, never binds DOC.
 * Must not call abort once a future hardware client owns a fetch lease. */
bool smm_ntp_begin(uint32_t bytes);
bool smm_ntp_push(const uint8_t *data,uint16_t bytes);
bool smm_ntp_commit(uint32_t expected_crc);
void smm_ntp_fault(void);
void smm_ntp_abort(void);
smm_stage_info_t smm_ntp_info(void);
/* Verified-file reads only; offset is relative to NTP, never physical. */
#define SMM_NTP_READ_MAX 32u
uint16_t smm_ntp_read(uint32_t offset,uint8_t *data,uint16_t capacity);
#endif
