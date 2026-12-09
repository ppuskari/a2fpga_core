#include "sdram_manager.h"
#include <string.h>
#ifdef SMM_FREERTOS
#include "FreeRTOS.h"
#include "task.h"
#define LOCK() taskENTER_CRITICAL()
#define UNLOCK() taskEXIT_CRITICAL()
#else
/* Single-threaded host regression only. */
#define LOCK() ((void)0)
#define UNLOCK() ((void)0)
#endif
static bool allocations_blocked;
void smm_block_allocations(void){LOCK();allocations_blocked=true;UNLOCK();}
static smm_region_t live[SMM_SLOTS];
static uint16_t pins[SMM_SLOTS];
static uint32_t generation[SMM_SLOTS],used,peak,failures;
static uint32_t largest_gap(void)
{
    uint32_t p=SMM_BASE,best=0;
    while(p<SMM_END){
        uint32_t next=SMM_END,end=0;
        for(unsigned i=0;i<SMM_SLOTS;i++)if(live[i].handle && live[i].base>=p && live[i].base<next){
            next=live[i].base;end=next+live[i].size;
        }
        if(next-p>best)best=next-p;
        if(!end)break;
        p=end;
    }
    return best;
}
bool smm_alloc(uint8_t owner,uint32_t bytes,uint32_t align,smm_region_t *out)
{
    if(!out)return false;
    memset(out,0,sizeof *out);
    LOCK();
    if(allocations_blocked||!owner||owner>SMM_MEDIA||!bytes||bytes>SMM_CAPACITY||align<4u||align>65536u||(align&(align-1u)))goto fail;
    unsigned slot=SMM_SLOTS;
    for(unsigned i=0;i<SMM_SLOTS;i++)
        if(!live[i].handle && generation[i]<0x00ffffffu){slot=i;break;}
    if(slot==SMM_SLOTS)goto fail;
    uint32_t p=(SMM_BASE+align-1u)&~(align-1u);
    while(p<SMM_END && bytes<=SMM_END-p){
        uint32_t skip=p;
        for(unsigned i=0;i<SMM_SLOTS;i++)if(live[i].handle &&
            p<live[i].base+live[i].size && live[i].base<p+bytes &&
            live[i].base+live[i].size>skip)skip=live[i].base+live[i].size;
        if(skip==p){
            smm_region_t r={p,bytes,(++generation[slot]<<8)|(slot+1u),owner};
            live[slot]=r;used+=bytes;if(used>peak)peak=used;
            *out=r;UNLOCK();return true;
        }
        p=(skip+align-1u)&~(align-1u);
    }
fail:
    if(failures!=UINT32_MAX)++failures;
    UNLOCK();return false;
}
static int lookup(uint8_t owner,smm_handle_t handle)
{
    unsigned i=handle&255u;
    if(!i||i>SMM_SLOTS||!handle||!owner)return -1;
    --i;
    return live[i].handle==handle && live[i].owner==owner?(int)i:-1;
}
bool smm_get(uint8_t owner,smm_handle_t handle,smm_region_t *out)
{
    if(!out)return false;
    LOCK();int i=lookup(owner,handle);
    if(i>=0)*out=live[i];else memset(out,0,sizeof *out);
    UNLOCK();return i>=0;
}
bool smm_free(uint8_t owner,smm_handle_t handle)
{
    LOCK();int i=lookup(owner,handle);
    if(i>=0 && pins[i])i=-1;
    if(i>=0){used-=live[i].size;memset(&live[i],0,sizeof live[i]);}
    UNLOCK();return i>=0;
}
bool smm_pin(uint8_t owner,smm_handle_t handle)
{
    LOCK();int i=lookup(owner,handle);
    if(i>=0 && pins[i]==UINT16_MAX)i=-1;
    if(i>=0)++pins[i];
    UNLOCK();return i>=0;
}
bool smm_unpin(uint8_t owner,smm_handle_t handle)
{
    LOCK();int i=lookup(owner,handle);
    if(i>=0 && !pins[i])i=-1;
    if(i>=0)--pins[i];
    UNLOCK();return i>=0;
}
void smm_snapshot(smm_stats_t *out,smm_region_t regions[SMM_SLOTS])
{
    if(!out)return;
    LOCK();
    *out=(smm_stats_t){SMM_CAPACITY,used,SMM_CAPACITY-used,largest_gap(),peak,failures,0};
    for(unsigned i=0;i<SMM_SLOTS;i++)if(live[i].handle)++out->count;
    if(regions)memcpy(regions,live,sizeof live);
    UNLOCK();
}
