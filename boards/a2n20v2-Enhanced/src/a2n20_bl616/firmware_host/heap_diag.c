/* M8 A2R4: Bouffalo SDK v2.3.27 allocator telemetry.
 * heap_3 -> libc malloc -> _malloc_r -> kmalloc -> TLSF.
 * Never call Newlib mallinfo: it links a competing allocator.
 * Lifecycle snapshots use the SDK's O(1) cached free-byte counts.
 * Full pool walks (largest free block) are explicit manual requests only.
 */
#include "heap_diag.h"
#include "FreeRTOS.h"
#include "task.h"
#include "osd_console.h"
#include "mm.h"
#include <limits.h>

static unsigned s_bytes[2],s_peak[2],s_ftp;
static unsigned s_min_free[CONFIG_MM_HEAP_COUNT];
static unsigned s_seen[CONFIG_MM_HEAP_COUNT];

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
static void heap_diag_pool(unsigned id,bool detail)
{
    unsigned total=0u,avail=0u,minimum=0u,largest=0u,nodes=0u;
    bool active=false,have_detail=false;
    /* The SDK itself uses mm_lock_save around queries and nested locks
     * in mm_debug.c. No logging or allocation under this lock. */
    uintptr_t flags=mm_lock_save();
    mm_heap_t *heap=g_mem_manager.heaps[id];
    if(heap && heap->is_active && heap->allocator_id<CONFIG_MM_ALLOCATOR_COUNT){
        const mm_allocator_t *a=g_mem_manager.allocators[heap->allocator_id];
        if(a && a->get_free_size){
            active=true;
            total=(unsigned)heap->total_size;
            avail=(unsigned)a->get_free_size(heap);
            if(!s_seen[id] || avail<s_min_free[id])s_min_free[id]=avail;
            s_seen[id]=1u;
            minimum=s_min_free[id];
            if(detail && a->get_usage_info){
                struct mm_usage_info info={0};
                a->get_usage_info(heap,&info);
                largest=(unsigned)info.max_free_size;
                nodes=(unsigned)info.free_node;
                have_detail=true;
            }
        }
    }
    mm_unlock_restore(flags);
    if(!active)return;
    /* Heap IDs are printed explicitly: OCRAM=2, WRAM=3 in SDK v2.3.27.
     * total-free includes allocator bookkeeping, not just user payload. */
    const char *name=id==MM_HEAP_OCRAM_0?"OCRAM":id==MM_HEAP_WRAM_0?"WRAM":id==MM_HEAP_PSRAM_0?"PSRAM":"OTHER";
    if(avail<=total){
        osd_log("MEM %s T=%u U=%u F=%u",name,total,total-avail,avail);
        osd_log("MEM %s SAMPLED MIN=%u",name,minimum);
        if(have_detail)osd_log("MEM %s MAXBLOCK=%u N=%u",name,largest,nodes);
    }else osd_log("MEM %s STATS INVALID",name);
}
void heap_diag_snapshot(const char *where)
{
    unsigned j,jp,m,mp,ftp;
    taskENTER_CRITICAL();
    j=s_bytes[0];jp=s_peak[0];m=s_bytes[1];mp=s_peak[1];ftp=s_ftp;
    taskEXIT_CRITICAL();
    const unsigned stack=(unsigned)uxTaskGetStackHighWaterMark(NULL)*sizeof(StackType_t);
    osd_log("MEM %s STACKLOW=%uB",where,stack);
    for(unsigned i=1;i<CONFIG_MM_HEAP_COUNT;++i)heap_diag_pool(i,false);
    osd_log("MEM JUKE=%u/%u M2=%u/%u FTP=%u",j,jp,m,mp,ftp);
}
void heap_diag_stack_report(void)
{
    /* Manual menu action only: full TLSF walks briefly mask IRQs.
     * Run once at idle first, then check PCM UDR under workload.
     * Largest raw free block is not an exact aligned malloc limit. */
    for(unsigned i=1;i<CONFIG_MM_HEAP_COUNT;++i)heap_diag_pool(i,true);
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
