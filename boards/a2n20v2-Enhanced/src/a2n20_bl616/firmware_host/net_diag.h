/* A2R6: existing lwIP statistics plus error-only USB Ethernet counters. */
#ifndef A2_NET_DIAG_H
#define A2_NET_DIAG_H

typedef enum {
    NET_DIAG_RX_ALLOC=0,
    NET_DIAG_RX_INPUT,
    NET_DIAG_TX,
    NET_DIAG_ERROR_COUNT
} net_diag_error_t;

/* Only on an existing error branch; callable from USB callback context.
 * Never logs, allocates, blocks or accesses FPGA SPI. */
void net_diag_error(net_diag_error_t error);

/* Manual menu action, task context only. */
void net_diag_snapshot(void);
#endif
