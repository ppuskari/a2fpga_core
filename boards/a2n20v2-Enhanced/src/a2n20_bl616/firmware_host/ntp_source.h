#ifndef NTP_SOURCE_H
#define NTP_SOURCE_H
#include <stdbool.h>
#include <stdint.h>
/* One sequential immutable source per direct load. No allocator or FPGA
 * knowledge in providers. Size must be known before SDRAM reservation.
 * A future FTP/SMB/AFP provider owns its own connection and timeouts. */
typedef enum { NTP_SOURCE_SD=1, NTP_SOURCE_FTP=2, NTP_SOURCE_SMB=3,
               NTP_SOURCE_AFP=4, NTP_SOURCE_HTTP=5 } ntp_source_id_t;
typedef struct {
    bool (*open)(const char *name,uint32_t *size);
    bool (*read)(uint8_t *data,uint16_t requested,uint16_t *actual);
    bool (*close)(void);
} ntp_source_ops_t;
const ntp_source_ops_t *ntp_source_find(unsigned id);
/* MEDIA loop, after returning from command handler. */
void ntp_source_diag_poll(void);
#endif
