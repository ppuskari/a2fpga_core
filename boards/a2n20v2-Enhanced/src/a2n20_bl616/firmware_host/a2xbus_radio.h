#ifndef A2XBUS_RADIO_H
#define A2XBUS_RADIO_H
#include <stdbool.h>
#include <stdint.h>
/* Mailbox producers may be other tasks. All socket/PCM operations are
 * performed exclusively by mod_audio_task, never by the producers.
 * The caller supplies its existing 1024-byte MOD PCM scratch buffer. */
void axradio_request(bool start);
void axradio_request_restart(void);
bool axradio_active(void);
void axradio_poll(bool mod_busy, uint8_t *scratch);
void axradio_preempt(void);
#endif
