/* M8 A2R6 — no periodic instrumentation and no new packet-success hooks.
 * Reuse the SDK's existing LWIP_STATS, MEM_STATS and MEMP_STATS counters.
 * BL616 is single-core; the SDK's IRQ-save lock also protects the short
 * counter copy against task switches and USB interrupts. No logging inside.
 */
#include "net_diag.h"
#include "osd_console.h"
#include "lwip_alloc_guard.h"
#include "mm.h"
#include "lwip/opt.h"
#include "lwip/stats.h"
#include "lwip/memp.h"
#include <stdint.h>

#if !LWIP_STATS || !MEM_STATS || !MEMP_STATS
#error "A2R7 requires the existing lwIP heap and pool statistics"
#endif
#if !defined(A2_LWIPOPTS_USER_H) || MEM_SIZE != A2_NET_HEAP || MEMP_NUM_TCP_PCB != A2_NET_TCP
#error "A2R7 lwIP profile override is missing or inconsistent"
#endif

static uint32_t s_errors[NET_DIAG_ERROR_COUNT];

void net_diag_error(net_diag_error_t error)
{
    if ((unsigned)error >= NET_DIAG_ERROR_COUNT) return;
    uintptr_t flags=mm_lock_save();
    ++s_errors[error];
    mm_unlock_restore(flags);
}

typedef struct {
    unsigned used, peak, capacity, errors;
} net_stat_t;

static void copy_stat(net_stat_t *out,const struct stats_mem *in)
{
    if(in){
        out->used=(unsigned)in->used;
        out->peak=(unsigned)in->max;
        out->capacity=(unsigned)in->avail;
        out->errors=(unsigned)in->err;
    }
}

static const struct {
    const char *name;
    memp_t id;
} s_pools[]={
    {"PBUF",MEMP_PBUF_POOL},
    {"PREF",MEMP_PBUF},
    {"SEG",MEMP_TCP_SEG},
    {"TCP",MEMP_TCP_PCB},
    {"LISTEN",MEMP_TCP_PCB_LISTEN},
    {"UDP",MEMP_UDP_PCB},
    {"CONN",MEMP_NETCONN},
    {"INPKT",MEMP_TCPIP_MSG_INPKT},
    {"API",MEMP_TCPIP_MSG_API}
};
#define POOL_COUNT (sizeof(s_pools)/sizeof(s_pools[0]))

/* Snapshot values only. The lwIP allocator updates its own stats. If it is
 * interrupted partway through a multi-field update, the read can reflect
 * that transient state; do not modify or reset the SDK's counters. */
void net_diag_snapshot(void)
{
    net_stat_t heap={0},pool[POOL_COUNT]={0};
    unsigned rx_alloc,rx_input,tx,illegal;
#if LINK_STATS
    unsigned link_drop,link_mem;
#endif
#if TCP_STATS
    unsigned tcp_drop,tcp_mem;
#endif
    uintptr_t flags=mm_lock_save();
    copy_stat(&heap,&lwip_stats.mem);
    illegal=(unsigned)lwip_stats.mem.illegal;
    for(unsigned i=0;i<POOL_COUNT;++i)
        copy_stat(&pool[i],lwip_stats.memp[s_pools[i].id]);
    rx_alloc=(unsigned)s_errors[NET_DIAG_RX_ALLOC];
    rx_input=(unsigned)s_errors[NET_DIAG_RX_INPUT];
    tx=(unsigned)s_errors[NET_DIAG_TX];
#if LINK_STATS
    link_drop=(unsigned)lwip_stats.link.drop;
    link_mem=(unsigned)lwip_stats.link.memerr;
#endif
#if TCP_STATS
    tcp_drop=(unsigned)lwip_stats.tcp.drop;
    tcp_mem=(unsigned)lwip_stats.tcp.memerr;
#endif
    mm_unlock_restore(flags);

    /* All formatting, OSD ring and Telnet activity happens outside the
     * IRQ-save region. osd_log buffers; no immediate FPGA repaint. */
    osd_log("NET A2R7 U/C P=PEAK E=ERR");
    osd_log("NET HEAP %u/%u P=%u E=%u",heap.used,heap.capacity,heap.peak,heap.errors);
    for(unsigned i=0;i<POOL_COUNT;++i)
        osd_log("NET %s %u/%u P=%u E=%u",s_pools[i].name,pool[i].used,pool[i].capacity,pool[i].peak,pool[i].errors);
    osd_log("NET RX ALLOC=%u INPUT=%u",rx_alloc,rx_input);
    osd_log("NET TXERR=%u GUARD=%u",tx,lwip_alloc_failure_count());
    osd_log("NET HEAP ILLEGAL=%u",illegal);
#if LINK_STATS
    osd_log("NET LINK DROP=%u MEM=%u",link_drop,link_mem);
#endif
#if TCP_STATS
    osd_log("NET TCP DROP=%u MEM=%u",tcp_drop,tcp_mem);
#endif
    osd_log("NET OCRAM F=%u WRAM F=%u",(unsigned)kfree_size(MM_HEAP_OCRAM_0),(unsigned)kfree_size(MM_HEAP_WRAM_0));
    /* Check actual linked SDK pool sizes against app compile flags. */
    if(heap.capacity!=(unsigned)A2_NET_HEAP ||
       pool[0].capacity!=(unsigned)PBUF_POOL_SIZE ||
       pool[3].capacity!=(unsigned)A2_NET_TCP)
        osd_log("NET PROFILE MISMATCH - CHECK BUILD");
    osd_log("NET END");
}
