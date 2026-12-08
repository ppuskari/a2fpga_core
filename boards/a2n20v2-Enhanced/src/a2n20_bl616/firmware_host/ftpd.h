/*
 * ftpd — minimal FTP server for the storage volume (see ftpd.c).
 */
#ifndef _FTPD_H
#define _FTPD_H
#include <stdbool.h>

/* Spawn the server task. Call after tcpip_init(). */
void ftpd_init(void);
/* Static phase string for fatal diagnostics (no allocations/locks). */
const char *ftpd_diag_phase(void);
/* Replay last completed transfer in this direction; callback runs without locks. */
void ftpd_perf_dump(bool upload, void (*emit)(void *,const char *), void *ctx);

#endif
