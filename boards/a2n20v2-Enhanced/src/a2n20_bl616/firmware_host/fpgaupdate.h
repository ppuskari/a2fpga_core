/*
 * fpgaupdate — FPGA bitstream self-update from the storage volume.
 * See fpgaupdate.c for the design and safety notes.
 */
#ifndef _FPGAUPDATE_H
#define _FPGAUPDATE_H

#include <stdbool.h>

typedef enum {
    FPU_IDLE = 0,
    FPU_CHECKING,     /* validating size/layout and opening source */
    FPU_STAGING,      /* copy source to reserved MCU OTA flash */
    FPU_VERIFYING,    /* CRC readback of staged image */
    FPU_READY,        /* verified, ready to install               */
    FPU_INSTALL_REQ,  /* install requested; disk thread runs it   */
    FPU_ERROR,
} fpu_state_t;

/* Begin validating a bitstream file (path relative to the volume root). */
bool fpgaupdate_request(const char *path);

/* Commit verified stage to external FPGA flash; terminal reload and warm MCU restart. */
void fpgaupdate_commit(void);

void fpgaupdate_cancel(void);

typedef enum {
    FPU_BOOT_NONE=0,
    FPU_BOOT_SUCCESS,
    FPU_BOOT_ABORTED
} fpu_boot_result_t;
/* Read and consume the FPGA reload receipt before startup debug writes. */
fpu_boot_result_t fpgaupdate_consume_boot_receipt(void);
/* True while the shared OTA staging partition is owned by FPGA staging. */
bool fpgaupdate_owns_stage(void);

fpu_state_t fpgaupdate_state(void);
const char *fpgaupdate_message(void);
bool        fpgaupdate_dirty(void);   /* true once per change (menu edge) */

/* Service the state machine. Call from the disk thread only. */
void fpgaupdate_poll(void);

#endif
