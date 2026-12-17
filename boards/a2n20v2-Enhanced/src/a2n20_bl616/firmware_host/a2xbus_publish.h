#ifndef A2XBUS_PUBLISH_H
#define A2XBUS_PUBLISH_H
#include <stdbool.h>
bool axpub_request(bool start);
void axpub_task(void *arg);
/* Bounded owner-only poll; also used by the native regression harness. */
bool axpub_poll(void);
#endif
