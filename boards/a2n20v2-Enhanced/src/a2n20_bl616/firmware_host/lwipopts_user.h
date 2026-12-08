/* Host-only A2R7. SDK v2.3.27 opt.h explicitly supports this header.
 * Include stock SDK config first, then override unguarded defines before
 * lwIP derives pool sizes. MEMP_NUM_NETCONN depends on MEMP_NUM_TCP_PCB.
 * No changes to TCP windows, timeouts, stacks, DMA or alignment.
 */
#ifndef A2_LWIPOPTS_USER_H
#define A2_LWIPOPTS_USER_H
#include "lwipopts.h"
#ifndef A2_NET_HEAP
#error "A2R7 network profile must be supplied by host CMake"
#endif
#ifndef A2_NET_TCP
#error "A2R7 TCP profile must be supplied by host CMake"
#endif
#undef MEM_SIZE
#define MEM_SIZE A2_NET_HEAP
#undef MEMP_NUM_TCP_PCB
#define MEMP_NUM_TCP_PCB A2_NET_TCP
#endif
