/* M8 A2R4: Bouffalo SDK v2.3.27 allocator telemetry.
 * heap_3 -> libc malloc -> _malloc_r -> kmalloc -> TLSF.
 * Never call Newlib mallinfo: it links a competing allocator.
 * Lifecycle snapshots use the SDK's O(1) cached free-byte counts.
 * Full pool walks (largest free block) are explicit manual requests only.
 */
#include "heap_diag.h"
#ifdef A2_SMM_ENABLED
#include "sdram_manager.h"
#endif
#include "FreeRTOS.h"
#include "task.h"
#include "osd_console.h"
#include "mm.h"
#include <limits.h>

static unsigned s_bytes[2],s_peak[2],s_ftp;
static unsigned s_min_free[CONFIG_MM_HEAP_COUNT];
static unsigned s_seen[CONFIG_MM_HEAP_COUNT];
#ifndef A2_CATALOG_WRAM
#define A2_CATALOG_WRAM 1
#endif
/* Actual allocator-reported usable payload, not the logical name bytes.
 * Buckets: OCRAM, WRAM, other registered heap. */
static unsigned s_live[2][3],s_live_peak[2][3];
static unsigned s_wrmiss[2],s_fail[2];
static void heap_diag_sample(void);
static unsigned catalog_bucket(const void *ptr)
{
    const uintptr_t address=(uintptr_t)ptr;
    uintptr_t flags=mm_lock_save();
    unsigned bucket=2u;
    for(unsigned id=1;id<CONFIG_MM_HEAP_COUNT;++id){
        const mm_heap_t *h=g_mem_manager.heaps[id];
        if(h && h->is_active && address>=(uintptr_t)h->start_addr &&
           address<(uintptr_t)h->end_addr){
            bucket=id==MM_HEAP_OCRAM_0?0u:id==MM_HEAP_WRAM_0?1u:2u;
            break;
        }
    }
    mm_unlock_restore(flags);
    return bucket;
}
void *heap_diag_catalog_alloc(heap_diag_catalog_t which,size_t bytes)
{
    if((unsigned)which>=2u || !bytes)return NULL;
    /* Same task serialization as heap_3; SDK additionally locks its pools.
     * Keep cache alignment identical to SDK libc malloc for A/B comparison. */
    vTaskSuspendAll();
    void *ptr=NULL;
#if A2_CATALOG_WRAM
    ptr=kmalloc(bytes,MM_FLAG_HEAP_WRAM_0 | MM_FLAG_ALIGN_CACHE);
    if(!ptr)++s_wrmiss[which];
#endif
    if(!ptr)ptr=kmalloc(bytes,MM_FLAG_HEAP_ANY | MM_FLAG_ALIGN_CACHE);
    if(ptr){
        const unsigned bucket=catalog_bucket(ptr);
        const unsigned used=(unsigned)kmalloc_size(ptr);
        s_live[which][bucket]+=used;
        if(s_live[which][bucket]>s_live_peak[which][bucket])
            s_live_peak[which][bucket]=s_live[which][bucket];
    }else ++s_fail[which];
    heap_diag_sample();
    (void)xTaskResumeAll();
    return ptr;
}
void heap_diag_catalog_free(heap_diag_catalog_t which,void *ptr)
{
    if(!ptr || (unsigned)which>=2u)return;
    vTaskSuspendAll();
    const unsigned bucket=catalog_bucket(ptr);
    const unsigned used=(unsigned)kmalloc_size(ptr);
    kfree(ptr);
    if(used<=s_live[which][bucket])s_live[which][bucket]-=used;
    else s_live[which][bucket]=0u;
    heap_diag_sample();
    (void)xTaskResumeAll();
}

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
static void heap_diag_pool(unsigned id,bool detail,bool report)
{
    unsigned total=0u,avail=0u,minimum=0u,largest=0u,nodes=0u;
    bool active=false,have_detail=false;
    uintptr_t start=0,end=0;
    /* The SDK itself uses mm_lock_save around queries and nested locks
     * in mm_debug.c. No logging or allocation under this lock. */
    uintptr_t flags=mm_lock_save();
    mm_heap_t *heap=g_mem_manager.heaps[id];
    if(heap && heap->is_active && heap->allocator_id<CONFIG_MM_ALLOCATOR_COUNT){
        const mm_allocator_t *a=g_mem_manager.allocators[heap->allocator_id];
        if(a && a->get_free_size){
            active=true;
            start=(uintptr_t)heap->start_addr;
            end=(uintptr_t)heap->end_addr;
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
    if(!active || !report)return;
    /* Heap IDs are printed explicitly: OCRAM=2, WRAM=3 in SDK v2.3.27.
     * total-free includes allocator bookkeeping, not just user payload. */
    const char *name=id==MM_HEAP_OCRAM_0?"OCRAM":id==MM_HEAP_WRAM_0?"WRAM":id==MM_HEAP_PSRAM_0?"PSRAM":"OTHER";
    if(avail<=total){
        osd_log("MEM %s T=%u U=%u F=%u",name,total,total-avail,avail);
        osd_log("MEM %s SAMPLED MIN=%u",name,minimum);
        if(have_detail){
            osd_log("MEM %s MAXBLOCK=%u N=%u",name,largest,nodes);
            osd_log("MEM %s %08lx-%08lx",name,(unsigned long)start,(unsigned long)end);
        }
    }else osd_log("MEM %s STATS INVALID",name);
}
static void heap_diag_sample(void)
{
    for(unsigned i=1;i<CONFIG_MM_HEAP_COUNT;++i)heap_diag_pool(i,false,false);
}
static void catalog_report(void)
{
    unsigned live[2][3],peak[2][3],miss[2],fail[2];
    vTaskSuspendAll();
    for(unsigned i=0;i<2;++i){
        miss[i]=s_wrmiss[i];fail[i]=s_fail[i];
        for(unsigned j=0;j<3;++j){
            live[i][j]=s_live[i][j];peak[i][j]=s_live_peak[i][j];
        }
    }
    (void)xTaskResumeAll();
    for(unsigned i=0;i<2;++i){
        const char *name=i==0?"JUKE":"M2";
        osd_log("CAT %s O=%u W=%u X=%u",name,live[i][0],live[i][1],live[i][2]);
        osd_log("CAT %s PEAK O=%u W=%u",name,peak[i][0],peak[i][1]);
        osd_log("CAT %s W MISS=%u FAIL=%u",name,miss[i],fail[i]);
    }
}
void heap_diag_snapshot(const char *where)
{
    unsigned j,jp,m,mp,ftp;
    taskENTER_CRITICAL();
    j=s_bytes[0];jp=s_peak[0];m=s_bytes[1];mp=s_peak[1];ftp=s_ftp;
    taskEXIT_CRITICAL();
    const unsigned stack=(unsigned)uxTaskGetStackHighWaterMark(NULL)*sizeof(StackType_t);
    osd_log("MEM %s STACKLOW=%uB",where,stack);
    for(unsigned i=1;i<CONFIG_MM_HEAP_COUNT;++i)heap_diag_pool(i,false,true);
    osd_log("MEM JUKE=%u/%u M2=%u/%u FTP=%u",j,jp,m,mp,ftp);
}
void heap_diag_stack_report(void)
{
    /* Manual menu action only: full TLSF walks briefly mask IRQs.
     * Run once at idle first, then check PCM UDR under workload.
     * Largest raw free block is not an exact aligned malloc limit. */
    extern unsigned char __HeapBase,__HeapLimit,_heap_wifi_start,_heap_wifi_size;
    extern unsigned char __wifi_bss_start__,__wifi_bss_end__;
    osd_log("MEM POLICY WRAMFIRST=%u", (unsigned)A2_CATALOG_WRAM);
    osd_log("MAP OCRAM %08lx-%08lx",(unsigned long)(uintptr_t)&__HeapBase,(unsigned long)(uintptr_t)&__HeapLimit);
    osd_log("MAP WRAM %08lx +%lu",(unsigned long)(uintptr_t)&_heap_wifi_start,(unsigned long)(uintptr_t)&_heap_wifi_size);
    osd_log("MAP WIFI BSS=%lu",(unsigned long)((uintptr_t)&__wifi_bss_end__-(uintptr_t)&__wifi_bss_start__));
    for(unsigned i=1;i<CONFIG_MM_HEAP_COUNT;++i)heap_diag_pool(i,true,true);
    catalog_report();
#ifdef A2_SMM_ENABLED
    smm_stats_t stat;
    smm_region_t regions[SMM_SLOTS];
    smm_snapshot(&stat,regions);
    osd_log("SMM T=%lu U=%lu F=%lu",(unsigned long)stat.total,(unsigned long)stat.used,(unsigned long)stat.free_bytes);
    osd_log("SMM MAX=%lu PEAK=%lu",(unsigned long)stat.largest,(unsigned long)stat.peak);
    osd_log("SMM N=%u FAIL=%lu",stat.count,(unsigned long)stat.failures);
    for(unsigned i=0;i<SMM_SLOTS;i++)if(regions[i].handle)
        osd_log("SMM O=%u %06lX +%lu",regions[i].owner,(unsigned long)regions[i].base,(unsigned long)regions[i].size);
#endif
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
