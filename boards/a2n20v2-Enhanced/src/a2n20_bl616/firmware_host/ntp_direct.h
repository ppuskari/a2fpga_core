#ifndef NTP_DIRECT_H
#define NTP_DIRECT_H
#include <stdbool.h>
#include <stdint.h>
#include "smm_ntp_stage.h"
/* Failure snapshot survives allocation cleanup; media task owns it. */
const smm_stage_info_t *ntp_direct_fault_info(void);
/* Owned by media task only. Step is bounded; does not arm the DOC lease.
 * READY is published only after independent source CRC and full scan. */
enum { NTP_DIRECT_MORE=0,NTP_DIRECT_DONE=1,NTP_DIRECT_ERROR=-1 };
enum { NTP_DIRECT_ERR_NONE=0,NTP_DIRECT_ERR_PROVIDER=1,
       NTP_DIRECT_ERR_OPEN=2,NTP_DIRECT_ERR_SIZE=3,
       NTP_DIRECT_ERR_ALLOC=4,NTP_DIRECT_ERR_READ=5,
       NTP_DIRECT_ERR_FORMAT=6,NTP_DIRECT_ERR_WRITE=7,
       NTP_DIRECT_ERR_CLOSE=8,NTP_DIRECT_ERR_COMMIT=9,
       NTP_DIRECT_ERR_SCAN=10,NTP_DIRECT_ERR_CANCEL=11 };
bool ntp_direct_begin(unsigned source,const char *path);
int ntp_direct_step(void);
bool ntp_direct_cancel(void);
bool ntp_direct_active(void);
uint8_t ntp_direct_error(void);
/* Diagnostic only: re-read same-size original SD file at an offset. */
bool ntp_direct_reference(uint32_t offset,uint8_t *dst,uint16_t len);
#endif
