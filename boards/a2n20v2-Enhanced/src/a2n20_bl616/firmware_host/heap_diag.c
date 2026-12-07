/* M8 A2R3: no allocation probes, new tasks, or rendering-path calls.
 * malloc is the SDK heap_3 backend. mallinfo is committed arena telemetry,
 * NOT linker total free heap; keepcost is not the largest free block.
 * If the SDK lacks mallinfo, build with A2_HEAP_USE_MALLINFO=0.
 */
#include "heap_diag.h"
#include "FreeRTOS.h"
#include "task.h"
#include "osd_console.h"
#include <limits.h>
#ifndef A2_HEAP_USE_MALLINFO
#define A2_HEAP_USE_MALLINFO 1
#endif
#if A2_HEAP_USE_MALLINFO
#include <malloc.h>
#endif

static unsigned s_bytes[2],s_peak[2],s_ftp;
#if A2_HEAP_USE_MALLINFO
static unsigned s_min_free=UINT_MAX,s_max_used;
#endif

void heap_diag_catalog(heap_diag_catalog_t which,unsigned bytes)
{
    if((unsigned)which>=2u)return;
    taskENTER_CRITICAL();
    s_bytes[which]=bytes;
    if(bytes>s_peak[which])s_peak[which]=bytes;
    taskEXIT_CRITICAL();
}
void heap_diag_ftp(bool active)
{
    taskENTER_CRITICAL();
    s_ftp=active?1u:0u;
    taskEXIT_CRITICAL();
}
void heap_diag_snapshot(const char *where)
{
    unsigned j,jp,m,mp,ftp;
#if A2_HEAP_USE_MALLINFO
    /* Same task serialization as heap_3 and existing catalog malloc.
     * Do not format, log, probe, or scan stacks while scheduler is locked.
     * No claims about untouched linker arena or largest contiguous block. */
    vTaskSuspendAll();
    const struct mallinfo mi=mallinfo();
    const unsigned free_bytes=(unsigned)mi.fordblks;
    const unsigned used=(unsigned)mi.uordblks;
    const unsigned arena=(unsigned)mi.arena;
    const bool valid=arena>0u && arena<0x1000000u &&
                     free_bytes<=arena && used<=arena &&
                     free_bytes<=arena-used;
    if(valid){
        if(free_bytes<s_min_free)s_min_free=free_bytes;
        if(used>s_max_used)s_max_used=used;
    }
    const unsigned min_free=s_min_free,max_used=s_max_used;
    (void)xTaskResumeAll();
#endif
    taskENTER_CRITICAL();
    j=s_bytes[0];jp=s_peak[0];m=s_bytes[1];mp=s_peak[1];ftp=s_ftp;
    taskEXIT_CRITICAL();
    const unsigned stack=(unsigned)uxTaskGetStackHighWaterMark(NULL)*sizeof(StackType_t);
    osd_log("MEM %s STACKLOW=%uB",where,stack);
#if A2_HEAP_USE_MALLINFO
    if(valid){
        osd_log("MEM LIBC ARENA=%u USED=%u FREE=%u",arena,used,free_bytes);
        osd_log("MEM SAMPLED MINFREE=%u MAXUSED=%u",min_free,max_used);
    }else osd_log("MEM LIBC STATS UNAVAILABLE");
#else
    osd_log("MEM LIBC STATS DISABLED");
#endif
    osd_log("MEM JUKE=%u/%u M2=%u/%u FTP=%u",j,jp,m,mp,ftp);
}
void heap_diag_stack_report(void)
{
    /* Explicit menu action only. All names here are long-lived service tasks.
     * Serialize lookup and measurement per task; never hold scheduler lock
     * during console output. Stack scan cost scales with unused stack size. */
    static const char *const names[]={"xinput","w5100","disk","modpcm","media","ssi263","ftpd","ftps"};
    for(unsigned i=0;i<sizeof(names)/sizeof(names[0]);++i){
        vTaskSuspendAll();
        TaskHandle_t task=xTaskGetHandle(names[i]);
        unsigned bytes=task?(unsigned)uxTaskGetStackHighWaterMark(task)*sizeof(StackType_t):0u;
        (void)xTaskResumeAll();
        if(task)osd_log("MEM STACK %s LOW=%uB",names[i],bytes);
        else osd_log("MEM STACK %s NOT FOUND",names[i]);
    }
}
