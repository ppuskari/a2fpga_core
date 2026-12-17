#ifndef A2XBUS_PUBLISH_H
#define A2XBUS_PUBLISH_H
#include <stdbool.h>
#include <stdint.h>
bool axpub_request(bool start);
bool axpub_request_mod(void);
void axpub_mod_submit(const uint8_t *pcm,unsigned n);
void axpub_task(void *arg);
/* Bounded owner-only poll; also used by the native regression harness. */
bool axpub_poll(void);
#endif
