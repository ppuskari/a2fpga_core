#include "smm_ntp_stage.h"
#include "fpga_spi.h"
#include <assert.h>
#include <string.h>
#include <stdio.h>
static uint8_t ram[SMM_CAPACITY];
static bool corrupt,force_bit5;
#ifdef A2_SMM_STREAM
static uint8_t lease_regs[11]={'N','T','S','1',0,0,0,0,0,0,2};
static bool hold_drain,hold_config;
static unsigned drop_once[11];
#endif
#ifdef A2_SMM_BURST
static bool corrupt_fast_write,corrupt_fast_read;
static unsigned fail_read_at=0;
#endif
void fpga_spi_xfer_write(uint8_t space,uint32_t addr,const uint8_t *data,uint16_t len){
#ifdef A2_SMM_STREAM
    if(space==FPGA_SPACE_LOCAL){
        assert(addr>=0x800500u&&addr+len<=0x80050bu);
        unsigned off=addr-0x800500u;
        if(off==10){
            if(*data==0x5a)lease_regs[10]=(lease_regs[10]&4u)|(hold_drain?0:2);
            if(*data==0xa5){
                if(drop_once[off]){drop_once[off]--;return;}
                if((lease_regs[10]&7)==6)lease_regs[10]=5;
            }
        }else if(off>=4 && off<=9){
            if(hold_config)return;
            if(drop_once[off]){drop_once[off]--;return;}
            if((lease_regs[10]&3)==2)memcpy(lease_regs+off,data,len);
            uint32_t base=(uint32_t)lease_regs[4]|((uint32_t)lease_regs[5]<<8)|((uint32_t)lease_regs[6]<<16);
            uint32_t size=(uint32_t)lease_regs[7]|((uint32_t)lease_regs[8]<<8)|((uint32_t)lease_regs[9]<<16);
            if(base>=SMM_BASE && !(base&511u) && size && base+size<=SMM_END)lease_regs[10]|=4;
            else lease_regs[10]&=(uint8_t)~4u;
        }
        return;
    }
#endif
    assert(space==FPGA_SPACE_SDRAM&&addr>=SMM_BASE&&addr<=SMM_END&&len<=SMM_END-addr);
    memcpy(ram+addr-SMM_BASE,data,len);
}
void fpga_spi_xfer_read(uint8_t space,uint32_t addr,uint8_t *data,uint16_t len){
#ifdef A2_SMM_STREAM
    if(space==FPGA_SPACE_LOCAL){
        assert(addr>=0x800500u&&addr+len<=0x80050bu);
        memcpy(data,lease_regs+addr-0x800500u,len);return;
    }
#endif
    assert(space==FPGA_SPACE_SDRAM&&addr>=SMM_BASE&&addr<=SMM_END&&len<=SMM_END-addr);
    memcpy(data,ram+addr-SMM_BASE,len);if(corrupt)data[0]^=1;
    if(force_bit5)for(unsigned i=0;i<len;i++)data[i]|=0x20u;
}
#ifdef A2_SMM_BURST
void fpga_spi_smm_burst_write(uint32_t addr,const uint8_t *data,uint16_t len){
    assert(len<=64u);fpga_spi_xfer_write(FPGA_SPACE_SDRAM,addr,data,len);
    if(corrupt_fast_write)ram[addr-SMM_BASE]^=1;
}
void fpga_spi_smm_burst_read(uint32_t addr,uint8_t *data,uint16_t len){
    assert(len<=32u);fpga_spi_xfer_read(FPGA_SPACE_SDRAM,addr,data,len);
    if(corrupt_fast_read || (fail_read_at && len>=fail_read_at))data[0]^=1;
}
#endif
int main(void){
    static const uint8_t check[]="123456789";
    assert(smm_ntp_begin(9));assert(smm_ntp_push(check,4));assert(smm_ntp_push(check+4,5));
    assert(smm_ntp_commit(0xcbf43926u));assert(smm_ntp_info().state==SMM_STAGE_READY);
    uint8_t out[32];
    assert(smm_ntp_read(0,out,sizeof out)==9&&!memcmp(out,check,9));
    assert(smm_ntp_read(8,out,sizeof out)==1&&out[0]=='9');
    assert(!smm_ntp_read(9,out,sizeof out)&&!smm_ntp_read(UINT32_MAX,out,sizeof out));
    smm_region_t lease;
    assert(smm_ntp_acquire(&lease)&&!smm_ntp_abort());
    assert(!smm_ntp_release(lease.handle^0x100u));
    assert(smm_ntp_read(0,out,sizeof out)==9&&!memcmp(out,check,9));
    assert(smm_ntp_release(lease.handle)&&!smm_ntp_release(lease.handle));
    assert(!smm_ntp_begin(9)&&!smm_ntp_push(check,9));assert(smm_ntp_abort());
    assert(!smm_ntp_read(0,out,sizeof out)&&!smm_ntp_acquire(&lease));
    assert(smm_ntp_begin(10));assert(smm_ntp_push(check,9));assert(!smm_ntp_commit(0xcbf43926u));assert(smm_ntp_info().state==SMM_STAGE_FAULT);smm_ntp_abort();
    assert(smm_ntp_begin(9));corrupt=true;assert(!smm_ntp_push(check,9));assert(smm_ntp_info().state==SMM_STAGE_FAULT);smm_ntp_abort();corrupt=false;
#ifdef A2_SMM_BURST
    assert(smm_ntp_begin(9));corrupt_fast_read=true;
    assert(smm_ntp_push(check,9)&&smm_ntp_commit(0xcbf43926u));
    assert(smm_ntp_info().burst_read_fallbacks==1&&smm_ntp_info().burst_write_fallbacks==0);
    assert(smm_ntp_scan_step()==0);assert(smm_ntp_scan_step()==1);
    assert(smm_ntp_info().scan_segment_retries==1&&smm_ntp_abort());corrupt_fast_read=false;
    assert(smm_ntp_begin(9));corrupt_fast_write=true;
    assert(smm_ntp_push(check,9)&&smm_ntp_commit(0xcbf43926u));
    assert(smm_ntp_info().burst_write_fallbacks==1);
    assert(smm_ntp_scan_step()==1&&smm_ntp_abort());corrupt_fast_write=false;
#endif
#ifdef A2_SMM_BURST
    uint8_t adaptive[64];memset(adaptive,0xa5,sizeof adaptive);
    assert(smm_ntp_begin(64u*5000u));fail_read_at=32;
    for(unsigned i=0;i<5000;i++)assert(smm_ntp_push(adaptive,sizeof adaptive));
    smm_stage_info_t a=smm_ntp_info();
    assert(a.burst_write_bytes==64u*5000u&&a.read_frames[2]>0&&a.read_misses[2]>0&&a.read_promotions>0);
    assert(smm_ntp_commit(a.crc));while(smm_ntp_scan_step()==0){}assert(smm_ntp_info().state==SMM_STAGE_READY);
    assert(smm_ntp_info().scan_segment_retries>0);
    assert(smm_ntp_abort());fail_read_at=0;
#endif
#ifdef A2_SMM_BURST
    /* A short failed read must not suppress independent 32-byte frames. */
    assert(smm_ntp_begin(72));corrupt_fast_read=true;
    assert(smm_ntp_push(adaptive,8));corrupt_fast_read=false;
    assert(smm_ntp_push(adaptive,64));a=smm_ntp_info();
    assert(a.read_misses[0]==1&&a.read_frames[3]==2);
    assert(smm_ntp_commit(a.crc));assert(smm_ntp_scan_step()==1);assert(smm_ntp_abort());
    /* Persistent stored corruption cannot be accepted even after full retry. */
    assert(smm_ntp_begin(64));assert(smm_ntp_push(adaptive,64));a=smm_ntp_info();
    assert(smm_ntp_commit(a.crc));ram[a.region.base-SMM_BASE]^=1;
    int scan_rc;do{scan_rc=smm_ntp_scan_step();}while(scan_rc==0);
    assert(scan_rc==-1&&smm_ntp_info().scan_full_retries==1);
    a=smm_ntp_info();assert(a.scan_bad_end==64 && a.scan_full_bad_end==64 && a.fault_reason==5);
    assert(a.scan_bad_actual!=a.scan_bad_expected && a.scan_full_bad_actual!=a.scan_full_bad_expected);
    assert(smm_ntp_abort());
#endif
    smm_region_t mod;assert(smm_alloc(SMM_MOD_SAMPLE,128*1024,2048,&mod));memset(ram+mod.base-SMM_BASE,0x69,mod.size);
    const uint32_t size=4608u*1024u;assert(smm_ntp_begin(size));
    uint8_t b[256];for(unsigned i=0;i<256;i++)b[i]=(uint8_t)i;
    for(uint32_t i=0;i<size;i+=sizeof b)assert(smm_ntp_push(b,sizeof b));
    /* CRC independently calculated for repeated 0..255. */
    assert(smm_ntp_commit(0xcde98fd4u));
    smm_stage_info_t st=smm_ntp_info();assert(st.received==size&&st.region.base>=mod.base+mod.size);
    for(uint32_t i=0;i<mod.size;i++)assert(ram[mod.base-SMM_BASE+i]==0x69);
    for(uint32_t i=0;i<size;i++)assert(ram[st.region.base-SMM_BASE+i]==(uint8_t)i);
    assert(smm_ntp_read(size-17u,out,sizeof out)==17u);
    for(unsigned i=0;i<17;i++)assert(out[i]==(uint8_t)(size-17u+i));
#ifdef A2_SMM_STREAM
    assert(!smm_stream_bind(st.crc)); /* no independent scan yet */
    int rc;do{rc=smm_ntp_scan_step();}while(!rc);
    assert(rc==1&&smm_ntp_info().scan_verified);
    assert(!smm_stream_bind(st.crc^1u));
    assert(smm_stream_bind_error()==4);
    hold_config=true;
    assert(!smm_stream_bind(st.crc)&&!smm_stream_bound());
    assert(smm_stream_bind_error()>=0x14&&smm_stream_bind_error()<=0x19);
    hold_config=false;
    for(unsigned i=4;i<=10;i++)drop_once[i]=1;
    assert(smm_stream_bind(st.crc)&&smm_stream_bound());
    assert(smm_stream_bind_error()==0&&smm_stream_bind_status()==5);
    assert(!smm_ntp_abort());
    assert(((uint32_t)lease_regs[4]|((uint32_t)lease_regs[5]<<8)|((uint32_t)lease_regs[6]<<16))==st.region.base);
    hold_drain=true;assert(!smm_stream_unbind()&&!smm_ntp_abort());
    hold_drain=false;assert(smm_stream_unbind()&&!smm_stream_bound());
#endif
    smm_ntp_abort();assert(smm_free(SMM_MOD_SAMPLE,mod.handle));
    smm_stats_t stats;smm_snapshot(&stats,NULL);assert(stats.free_bytes==SMM_CAPACITY);
    /* Private diagnostic: two write paths, independent read widths, exact
     * bit-5 high classification under fault injection. */
    assert(smm_diag_begin()&&!smm_diag_begin());
    while(smm_diag_step()==0){}
    assert(!smm_diag_active());
    const smm_diag_info_t *d=smm_diag_info();
    for(unsigned w=0;w<d->write_modes;w++)for(unsigned r=0;r<d->read_modes;r++){
        const smm_diag_count_t *c=&d->counts[w][r];
        assert(c->tested==SMM_DIAG_BYTES && !c->errors);
    }
    assert(smm_diag_begin());force_bit5=true;
    while(smm_diag_step()==0){}
    force_bit5=false;assert(!smm_diag_active());
    for(unsigned w=0;w<d->write_modes;w++)for(unsigned r=0;r<d->read_modes;r++){
        const smm_diag_count_t *c=&d->counts[w][r];
        assert(c->tested==SMM_DIAG_BYTES && c->errors==SMM_DIAG_BYTES/2u);
        assert(c->bit5_high==c->errors && !c->bit5_low && !c->other_bits);
        assert(c->first_actual==(uint8_t)(c->first_expected|0x20u));
    }
    assert(smm_diag_begin()&&smm_diag_abort()&&!smm_diag_active());
    smm_snapshot(&stats,NULL);assert(stats.free_bytes==SMM_CAPACITY);
    puts("PASS A7R1 private SDRAM diagnostic and bit-5 injection");
    puts("PASS 4.5MiB full staging, verified CRC32, relocated base, MOD canary, partial/corrupt failure and release");
}
