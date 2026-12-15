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
#endif
