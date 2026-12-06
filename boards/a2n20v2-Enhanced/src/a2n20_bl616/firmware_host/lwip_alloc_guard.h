#ifndef _LWIP_ALLOC_GUARD_H
#define _LWIP_ALLOC_GUARD_H
#include <stdbool.h>
bool lwip_alloc_failure_recoverable(void);
unsigned lwip_alloc_failure_count(void);
#endif
