#include "sdram_manager.h"
#include "mcu_mod_sample_store.h"
#include "mcu_mod_pattern_store.h"
#include "fpga_spi.h"
#include <assert.h>
#include <string.h>
#include <stdio.h>
static uint8_t mem[SMM_CAPACITY];
static unsigned writes,reads;
static void check(uint32_t addr,uint16_t n){
    assert(addr>=SMM_BASE&&n<=SMM_END-addr);
    smm_stats_t st;smm_region_t r[SMM_SLOTS];smm_snapshot(&st,r);
    unsigned ok=0;for(unsigned i=0;i<SMM_SLOTS;i++)if(r[i].handle&&(r[i].owner==SMM_MOD_SAMPLE||r[i].owner==SMM_MOD_PATTERN)&&addr>=r[i].base&&addr-r[i].base<=r[i].size&&n<=r[i].size-(addr-r[i].base))ok++;
    assert(ok==1);
}
void fpga_spi_xfer_write(uint8_t space,uint32_t addr,const uint8_t *data,uint16_t n){assert(space==FPGA_SPACE_SDRAM);check(addr,n);memcpy(mem+addr-SMM_BASE,data,n);writes++;}
void fpga_spi_xfer_read(uint8_t space,uint32_t addr,uint8_t *data,uint16_t n){assert(space==FPGA_SPACE_SDRAM);check(addr,n);memcpy(data,mem+addr-SMM_BASE,n);reads++;}
int main(void){
    smm_region_t ntp;smm_stats_t st;
    assert(smm_alloc(SMM_NTP,4608u*1024u,65536,&ntp));
    memset(mem+ntp.base-SMM_BASE,0x5a,ntp.size);
    uint32_t lengths[31]={8193,4097};uint8_t data[1024];memset(data,0x6b,sizeof data);
    assert(mod_store_begin(lengths));assert(mod_patterns_begin(4,2));
    assert(mod_store_base()>=ntp.base+ntp.size);
    assert(mod_store_stage(0,data,sizeof data));assert(mod_store_verify(0,data,32));
    assert(mod_patterns_stage(0,data,sizeof data));assert(mod_patterns_verify(0,data,32));
    assert((uint8_t)mod_store_read(NULL,(const mchar *)(uintptr_t)mod_store_base(),0,0)==0x6b);
    assert(*(uint8_t *)mod_patterns_get(NULL,0,4)==0x6b);
    mod_store_write(NULL,(const mchar *)(uintptr_t)mod_store_base(),0,(mchar)0x27);
    assert((uint8_t)mod_store_read(NULL,(const mchar *)(uintptr_t)mod_store_base(),0,0)==0x27);
    for(uint32_t i=0;i<ntp.size;i++)assert(mem[ntp.base-SMM_BASE+i]==0x5a);
    smm_snapshot(&st,NULL);assert(st.count==3);
    mod_patterns_release();mod_store_release();smm_snapshot(&st,NULL);assert(st.count==1&&st.used==ntp.size);
    uint32_t large[31]={1048576};assert(!mod_store_begin(large));
    assert(smm_free(SMM_NTP,ntp.handle));
    assert(mod_store_begin(large));mod_store_release();
    assert(mod_store_begin((uint32_t[31]){0}));assert(mod_store_base() && mod_store_capacity()==4);mod_store_release();
    smm_snapshot(&st,NULL);assert(st.count==0&&st.largest==SMM_CAPACITY);
    assert(reads&&writes);
    puts("PASS actual relocated MOD sample/pattern stores: NTP canary, cache fill/invert, release, exhaustion and silent module");
}
