#ifndef A2_STORAGE_QOS_H
#define A2_STORAGE_QOS_H
#include <stdbool.h>
#include <stdint.h>
/* One background turn after eight foreground grants while both demand
 * service. Arbitration is at request boundaries, not across FatFS calls. */
#define FS_QOS_FG_BURST 8u
static inline bool fs_qos_allowed(bool foreground,unsigned fg,unsigned bg,unsigned streak)
{
    if(!fg || !bg)return true;
    return foreground ? streak<FS_QOS_FG_BURST : streak>=FS_QOS_FG_BURST;
}
static inline unsigned fs_qos_next_streak(bool foreground,unsigned bg,unsigned streak)
{
    if(!foreground || !bg)return 0u;
    return streak<FS_QOS_FG_BURST ? streak+1u : FS_QOS_FG_BURST;
}
/* Wrap-safe for deadlines less than half the uint32 timer range. */
static inline bool fs_qos_lease_live(uint32_t now,uint32_t since,uint32_t duration)
{
    return (uint32_t)(now-since)<duration;
}
#endif
