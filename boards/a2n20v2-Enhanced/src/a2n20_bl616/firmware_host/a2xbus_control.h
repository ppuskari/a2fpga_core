#ifndef A2XBUS_CONTROL_H
#define A2XBUS_CONTROL_H
#include <stdbool.h>
#include <stdint.h>
bool axctl_submit(uint8_t op,const uint8_t *p,unsigned n);
void axctl_poll(void);
void axctl_cancel(void);
unsigned axctl_result(const uint8_t **p,unsigned *n);
uint32_t axctl_discovered_ip(void);
uint16_t axctl_discovered_pcm(void);
/* Atomic, approximate cross-task telemetry; all durations in microseconds. */
typedef struct {
    uint32_t enabled, busy, polls, done, fail, cancelled;
    uint32_t begin_us, end_us, last_rtt_us, max_rtt_us;
    uint32_t last_step_us, max_step_us, step_at_us;
} axctl_diag_t;
bool axctl_route_enable(bool enable);
void axctl_diag_read(axctl_diag_t *out);
#endif
