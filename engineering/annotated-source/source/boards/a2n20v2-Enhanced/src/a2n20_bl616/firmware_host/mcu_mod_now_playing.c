// EDU: EDUCATIONAL READING COPY - NOT A BUILD TARGET
// EDU: Baseline: 83b407a5c2a4d93fc513930e039e699ea4886719
// EDU: Original path: boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/mcu_mod_now_playing.c
// EDU: Original blob: bdecefde446843948a2dba2838ca07ad2abc9fb8
// EDU: Remove only EDU-marked lines to recover the original fetched source.
// EDU: One writer, several readers. Publish with a generation count: odd during a write, even when stable.
// EDU: Readers copy atomic fields and accept a snapshot only if the generation remains the same and even.
// EDU: This seqlock-style protocol avoids blocking the real-time player on an OSD or ProDOS browser, and
// EDU: avoids allocating or issuing SPI calls just to display the current track. Generation wrap is
// EDU: harmless for normal read durations, but do not add another independent writer.
// EDU: Original code and notices follow.
#include "mcu_mod_now_playing.h"
#include <stddef.h>

/* Single producer (modpcm), multiple readers (menu/diagnostics).
 * Odd generation marks publication in progress; even means complete.
 * Atomic byte transfers avoid data races even when a reader overlaps a
 * filename update. No mutex, allocation, or SPI traffic on this path. */
static uint32_t s_generation;
static char s_path[MOD_NOW_PLAYING_PATH_MAX];
static unsigned s_track,s_total;
static bool s_active;

// EDU: Begin odd generation, copy bounded path and associated track/total/active fields, then publish even
// EDU: generation with the ordering used by the implementation.
void mod_now_playing_publish(const char *path,unsigned track,unsigned total)
{
    const bool active=path && path[0];
    size_t n=0u;
    if(active)
        while(n+1u<sizeof(s_path) && path[n])++n;
    const uint32_t g=__atomic_load_n(&s_generation,__ATOMIC_RELAXED);
    __atomic_store_n(&s_generation,g+1u,__ATOMIC_RELEASE);
    for(size_t i=0;i<sizeof(s_path);i++)
        __atomic_store_n(&s_path[i],(active && i<n) ? path[i] : '\0',
                         __ATOMIC_RELAXED);
    __atomic_store_n(&s_track,active?track:0u,__ATOMIC_RELAXED);
    __atomic_store_n(&s_total,active?total:0u,__ATOMIC_RELAXED);
    __atomic_store_n(&s_active,active,__ATOMIC_RELAXED);
    __atomic_store_n(&s_generation,g+2u,__ATOMIC_RELEASE);
}
// EDU: Publish inactive state through the same coherent protocol.
void mod_now_playing_clear(void)
{
    mod_now_playing_publish(NULL,0u,0u);
}
// EDU: Expose change generation for cheap UI polling.
uint32_t mod_now_playing_generation(void)
{
    return __atomic_load_n(&s_generation,__ATOMIC_ACQUIRE);
}
// EDU: Retry or reject an inconsistent read; never present a filename from one track and index from
// EDU: another.
bool mod_now_playing_snapshot(mod_now_playing_t *out)
{
    if(!out)return false;
    for(unsigned tries=0;tries<3;tries++) {
        const uint32_t before=__atomic_load_n(&s_generation,__ATOMIC_ACQUIRE);
        if(before&1u)continue;
        mod_now_playing_t copy;
        for(size_t i=0;i<sizeof(copy.path);i++)
            copy.path[i]=__atomic_load_n(&s_path[i],__ATOMIC_RELAXED);
        copy.track=__atomic_load_n(&s_track,__ATOMIC_RELAXED);
        copy.total=__atomic_load_n(&s_total,__ATOMIC_RELAXED);
        copy.active=__atomic_load_n(&s_active,__ATOMIC_RELAXED);
        __atomic_thread_fence(__ATOMIC_ACQUIRE);
        const uint32_t after=__atomic_load_n(&s_generation,__ATOMIC_ACQUIRE);
        if(before!=after || (after&1u))continue;
        copy.path[sizeof(copy.path)-1u]=0;
        *out=copy;
        return true;
    }
    return false;
}
