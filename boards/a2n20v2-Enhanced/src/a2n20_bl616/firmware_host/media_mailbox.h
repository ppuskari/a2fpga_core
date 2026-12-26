/*
 * ROMless slot-3 A2FPGA Media Mailbox M1. Independent from native IIgs DOC,
 * Mockingboard, SSI263, and the MCU->HDMI PCM stream.
 */
#ifndef A2FPGA_MEDIA_MAILBOX_H
#define A2FPGA_MEDIA_MAILBOX_H
#include <stdbool.h>
#include <stdint.h>
#include "catalog_shared.h"

#define MEDIA_SPACE             7u
#define MEDIA_CMD_PING          0x01u
#define MEDIA_CMD_REPLAY_LAST   0x02u
#define MEDIA_CMD_STOP          0x03u
/* J1: no FPGA change; commands use the existing M1 slot-3 latch. */
#define MEDIA_CMD_JUKE_FOLDER   0x04u
#define MEDIA_CMD_JUKE_TREE     0x05u
#define MEDIA_CMD_NEXT          0x06u
#define MEDIA_CMD_PREVIOUS      0x07u
#define MEDIA_CMD_PLAY_ONCE     0x08u
#define MEDIA_CMD_REPEAT_ONE    0x09u
#define MEDIA_CMD_BEGIN_TEST    0x10u
#define MEDIA_CMD_END_TEST      0x11u
#define MEDIA_CMD_ABORT_TEST    0x12u
/* M2 extension: M1+Apple ABI remains protocol=1 for compatibility.
 * CAPS returns 2 only when new M2 FPGA response FIFO is present.
 * Apple write $C0B5 -> request FIFO; Apple read $C0B5 -> reply FIFO.
 * Status $C0B3 bit7: REPLY_READY. Response is [payload_len,type,...].
 * ARM, then push NUL-terminated ASCII relative path, then OPEN/PLAY/START. */
#define MEDIA_CMD_M2_CAPS      0x20u
#define MEDIA_CMD_M2_ARM       0x21u
#define MEDIA_CMD_M2_OPEN      0x22u
#define MEDIA_CMD_M2_NEXT      0x23u
#define MEDIA_CMD_M2_CLOSE     0x24u
#define MEDIA_CMD_M2_PLAY      0x25u
#define MEDIA_CMD_M2_START     0x26u
#define MEDIA_CMD_M2_RESUME    0x27u
#define MEDIA_CMD_M2_SOURCE    0x28u
#define MEDIA_CMD_M2_STATUS    0x29u
/* Current MOD filename: reply [1+n, active, display title (optional channel prefix), ASCII n], n <= 63. */
#define MEDIA_CMD_M2_NOWPLAY   0x2Au
#define MEDIA_CMD_M2_SEEK      0x2Bu /* ARM + 2-byte LE catalog offset; no rescan */
#define MEDIA_RESULT_M2_EOF    0xD0u
#define MEDIA_RESULT_M2_BAD_PATH 0xE6u
#define MEDIA_RESULT_M2_FS     0xE7u
#define MEDIA_RESULT_M2_OLD_FPGA 0xE8u
#define MEDIA_RESULT_M2_NOT_OPEN 0xE9u
#define MEDIA_RESULT_M2_RETRY    0xEAu /* concurrent now-playing snapshot */


/* SMM3 staging-only protocol over existing slot 3 FIFO:
 * BEGIN: size in write registers +8..B; ACK then send FIFO bytes.
 * COMMIT: CRC32 in +8..B; drain before commit; QUERY reply length 17.
 * ABORT releases staging region. No DOC binding is implemented here. */
#define MEDIA_CMD_SMM_CAPS      0x30u
#define MEDIA_CMD_SMM_BEGIN     0x31u
#define MEDIA_CMD_SMM_COMMIT    0x32u
#define MEDIA_CMD_SMM_QUERY     0x33u
#define MEDIA_CMD_SMM_ABORT     0x34u
/* READ: +8..B=file-relative offset; reply [length, up to 32 data bytes]. */
#define MEDIA_CMD_SMM_READ      0x35u
#define MEDIA_CMD_SMM_CHECK     0x36u /* args = expected received count */
#define MEDIA_CMD_SMM_GENERATE  0x37u /* 1 KiB synthetic write/readback */
#define MEDIA_CMD_SMM_SCAN      0x38u /* 1 KiB final readback */
#define MEDIA_CMD_SMM_STREAM_CAPS 0x39u /* result 55: lease capable */
#define MEDIA_CMD_SMM_BIND 0x3Au /* args = verified whole-file CRC */
#define MEDIA_CMD_SMM_UNBIND 0x3Bu /* stop gate, drain, release pin */
/* Direct source protocol: CAPS=56; M2 ARM then path NUL FIFO, START args
 * provider ID (1=SD), STEP until DONE=54. QUERY exposes size/CRC; existing
 * SMM_READ/BIND/UNBIND/ABORT use same verified allocation. */
#define MEDIA_CMD_NTP_DIRECT_CAPS 0x3Cu
#define MEDIA_CMD_NTP_DIRECT_START 0x3Du
#define MEDIA_CMD_NTP_DIRECT_STEP 0x3Eu
#define MEDIA_CMD_NTP_DIR_OPEN    0x40u /* M2 ARM + relative path, SD only */
#define MEDIA_CMD_NTP_DIR_CAPS    0x41u /* result 57 */
#define MEDIA_CMD_NTP_WAVE_CAPS   0x42u /* result 58 */
#define MEDIA_CMD_NTP_WAVE_BEGIN  0x43u /* ARM + offset24,length24,mode (0=tail8,1=no zero) */
#define MEDIA_CMD_NTP_WAVE_STEP   0x44u /* bounded check, 54=done */
#define MEDIA_CMD_NTP_PHASE       0x45u /* args=1 score ready,2 samples valid,3 upload done */
#define MEDIA_CMD_NTP_COPY_CAPS   0x46u /* result 59: opt-in native bank0 copy */
#define MEDIA_CMD_NTP_COPY_BEGIN  0x47u /* ARM + src24,len16,dest16 (bank0 byte offset) */
#define MEDIA_CMD_NTP_COPY_STEP   0x48u /* bounded verified copy, 54=done */
#define MEDIA_CMD_NTP_DIAG_CAPS   0x49u /* result 5A: R2 diagnostics */
#define MEDIA_CMD_NTP_DIAG_HOST   0x4Au /* args LE: stage, instrument, last command, status */
#define MEDIA_CMD_NTP_DIAG_HW     0x4Bu /* args LE: host flags, expected seq, observed ACK, GLU status */
#define MEDIA_CMD_NTP_DIRECT_READ 0x3Fu /* args=file offset, reply len <=128 then bytes */
/* Generic resource control: ARM + [AXB opcode, payload]; submit, poll.
 * Completed poll replies [length, payload] <=224 bytes. */
#define MEDIA_CMD_AX_CAPS 0x50u
#define MEDIA_CMD_AX_SUBMIT 0x51u
#define MEDIA_CMD_AX_POLL 0x52u
#define MEDIA_CMD_AX_PLAY 0x53u
#define MEDIA_CMD_AX_STOP 0x54u
#define MEDIA_CMD_AX_LOCAL 0x55u
#define MEDIA_RESULT_SMM_DONE   0x54u
#define MEDIA_RESULT_SMM_BUSY   0xF0u
#define MEDIA_RESULT_SMM_NOMEM  0xF1u
#define MEDIA_RESULT_SMM_VERIFY 0xF2u
#define MEDIA_RESULT_OK         0x00u
#define MEDIA_RESULT_PONG       0xA5u
#define MEDIA_RESULT_NO_SONG    0xE2u
#define MEDIA_RESULT_NO_BEGIN   0xE3u
#define MEDIA_RESULT_LENGTH     0xE4u
#define MEDIA_RESULT_UNKNOWN    0xEFu

typedef struct {
    bool online;
    uint8_t flags, command, sequence, acknowledged, result;
    uint16_t queued, free_bytes, overflows;
    uint16_t apple_reads, apple_writes;
    uint32_t expected_len, received;
    uint8_t xor8;
    bool test_active;
} media_mailbox_info_t;

/* Snapshot is diagnostic-only; one writer in the mailbox service task. */
void media_mailbox_get_info(media_mailbox_info_t *dst);
/* Request a log dump / in-FPGA FIFO loopback from the task, not from UI. */
void media_mailbox_request_probe(void);
void media_mailbox_request_selftest(void);
/* Async diagnostic request: serviced only at an idle NTP boundary. */
void media_mailbox_request_spi_mhz(unsigned mhz);
/* A7R1 asynchronous private SDRAM diagnostic, media task owns allocation. */
void media_mailbox_request_sdram_diag(bool start);
/* A4R4: nonblocking admission reservation, not a mutex. The single FTP
 * worker must pair each accepted filesystem command with leave. */
bool media_mailbox_mod_try_enter(void);
void media_mailbox_mod_leave(void);
bool media_mailbox_ftp_enter(void);
/* Read-only admission covers one broker request, not a network command. */
bool media_mailbox_ftp_enter_readonly(void);
void media_mailbox_ftp_leave(void);
/* -1 = NTP load active; 0 = normal; 1 = isolate FTP filesystem commands. */
int media_mailbox_toggle_ftp_guard(void);
/* Borrow a completed, same-folder MOD catalog without copying names. */
bool media_mailbox_mod_catalog_borrow(const char *root,catalog_track_ref_t *tracks,
    unsigned track_cap,char **chunks,unsigned chunk_cap,
    unsigned *out_tracks,unsigned *out_chunks);
void media_mailbox_mod_catalog_release(char *chunk);
void media_mailbox_task(void *arg);
#endif
