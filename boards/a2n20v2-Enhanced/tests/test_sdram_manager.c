#include "sdram_manager.h"
#include <assert.h>
#include <stdio.h>
static uint32_t rng=1;
static uint32_t random32(void){rng=rng*1664525u+1013904223u;return rng;}
int main(void){
    smm_region_t a,b,c,old,arr[SMM_SLOTS];smm_stats_t s;
    smm_snapshot(&s,arr);assert(s.total==4980736u && s.free_bytes==s.total && s.largest==s.total);
    assert(smm_alloc(SMM_NTP,4608u*1024u,65536,&a));
    assert(smm_alloc(SMM_MOD_SAMPLE,128u*1024u,2048,&b));
    assert(!smm_alloc(SMM_RAMDISK,256u*1024u,512,&c));
    assert(!smm_free(SMM_MOD_SAMPLE,a.handle));old=a;
    assert(!smm_pin(SMM_MOD_SAMPLE,a.handle));
    assert(smm_pin(SMM_NTP,a.handle)&&smm_pin(SMM_NTP,a.handle));
    assert(!smm_free(SMM_NTP,a.handle));
    assert(smm_unpin(SMM_NTP,a.handle)&&!smm_free(SMM_NTP,a.handle));
    assert(smm_unpin(SMM_NTP,a.handle)&&!smm_unpin(SMM_NTP,a.handle));
    assert(smm_free(SMM_NTP,a.handle));
    assert(smm_alloc(SMM_NTP,4608u*1024u,65536,&a));
    assert(a.handle!=old.handle && !smm_free(SMM_NTP,old.handle));
    assert(smm_free(SMM_NTP,a.handle)&&smm_free(SMM_MOD_SAMPLE,b.handle));
    assert(!smm_alloc(0,4,4,&a)&&!smm_alloc(3,0,4,&a)&&!smm_alloc(3,4,3,&a));
    assert(!smm_alloc(3,UINT32_MAX,4,&a));
    smm_region_t active[16]={0};
    for(unsigned k=0;k<30000;k++){
        unsigned i=(random32()>>16)%16;
        if(active[i].handle){assert(smm_free(active[i].owner,active[i].handle));active[i].handle=0;}
        else {uint32_t n=1u+(random32()>>8)%700000u;uint32_t al=4u<<((random32()>>16)%15);if(smm_alloc((uint8_t)(i%5+1),n,al,&active[i]))assert(!(active[i].base&(al-1u)));}
        smm_snapshot(&s,arr);uint32_t total=0;unsigned count=0;
        for(unsigned j=0;j<16;j++)if(arr[j].handle){
            assert(arr[j].base>=SMM_BASE && arr[j].size<=SMM_END-arr[j].base);
            total+=arr[j].size;count++;
            for(unsigned l=j+1;l<16;l++)if(arr[l].handle)
                assert(arr[j].base+arr[j].size<=arr[l].base||arr[l].base+arr[l].size<=arr[j].base);
        }
        assert(total==s.used && s.free_bytes+s.used==s.total && s.largest<=s.free_bytes && count==s.count);
    }
    for(unsigned i=0;i<16;i++)if(active[i].handle)assert(smm_free(active[i].owner,active[i].handle));
    smm_snapshot(&s,arr);assert(s.count==0&&s.largest==SMM_CAPACITY);
    puts("PASS 4.5MiB NTP + 128KiB MOD, rejection, ownership, stale handles, 30000 randomized operations and gap recovery");
}
