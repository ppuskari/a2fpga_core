#include "smm_ntp_stage.h"
#include "fpga_spi.h"
#include <string.h>
static smm_stage_info_t stage;
static uint32_t crc_state, scan_crc, scan_pos;
#ifdef A2_SMM_BURST
static bool burst_write_ok;
static unsigned read_level, good_frames;
static const uint16_t read_size[4]={0,8,16,32};
/* Adaptive reads only on source-known, unpublished staging data. The
 * independent final scan stays on the hardware-validated R3 transport. */
static void checked_read(uint32_t addr,const uint8_t *expected,uint8_t *got,uint16_t n){
    while(n){
        unsigned level=read_level;
        while(level && read_size[level]>n)level--;
        uint16_t k=level?read_size[level]:n;
        stage.read_frames[level]++;
        if(level){
            fpga_spi_smm_burst_read(addr,got,k);
            stage.burst_read_bytes+=k;
            if(memcmp(got,expected,k)){
                stage.read_misses[level-1]++;
                stage.burst_read_fallbacks++;
                read_level=level-1;good_frames=0;
                fpga_spi_xfer_read(FPGA_SPACE_SDRAM,addr,got,k);
                /* Do not publish or advance the recovery streak on a miss. */
            }else if(++good_frames>=4096u && read_level<3u){
                read_level++;good_frames=0;stage.read_promotions++;
            }
        }else{
            fpga_spi_xfer_read(FPGA_SPACE_SDRAM,addr,got,k);
            if(!memcmp(got,expected,k)){
                if(++good_frames>=4096u && read_level<3u){
                    read_level++;good_frames=0;stage.read_promotions++;
                }
            }else good_frames=0;
        }
        addr+=k;expected+=k;got+=k;n-=k;
    }
}
#endif
static uint32_t crc_byte(uint32_t crc,uint8_t b){
    crc^=b;
    for(unsigned j=0;j<8;j++)crc=(crc>>1)^((0u-(crc&1u))&UINT32_C(0xedb88320));
    return crc;
}
bool smm_ntp_begin(uint32_t bytes){
    if(stage.state!=SMM_STAGE_IDLE||bytes<9u)return false;
    if(!smm_alloc(SMM_NTP,bytes,512,&stage.region))return false;
    stage.received=0;stage.crc=0;stage.read_retries=0;
    stage.burst_write_bytes=stage.burst_read_bytes=0;
    stage.burst_write_fallbacks=stage.burst_read_fallbacks=0;
#ifdef A2_SMM_BURST
    burst_write_ok=true;read_level=3;good_frames=0;
#endif
    stage.fault_reason=0;scan_pos=0;scan_crc=UINT32_MAX;crc_state=UINT32_MAX;stage.state=SMM_STAGE_RECEIVING;return true;
}
bool smm_ntp_push(const uint8_t *data,uint16_t bytes){
    if(stage.state!=SMM_STAGE_RECEIVING)return false;
    if(!data||!bytes||bytes>stage.region.size-stage.received){stage.fault_reason=2;smm_ntp_fault();return false;}
    /* Verify every frame before publishing its length. Burst modes are independent
     * and fail closed to R3 bytewise transactions on the first mismatch. */
    uint8_t got[64];
    while(bytes){
        uint16_t n=bytes>sizeof got?sizeof got:bytes;
        uint32_t addr=stage.region.base+stage.received;
#ifdef A2_SMM_BURST
        bool used_fast_write=burst_write_ok && n>=8u;
        if(used_fast_write){
            fpga_spi_smm_burst_write(addr,data,n);
            stage.burst_write_bytes+=n;
        }else
#endif
        fpga_spi_xfer_write(FPGA_SPACE_SDRAM,addr,data,n);
#ifdef A2_SMM_BURST
        checked_read(addr,data,got,n);
#else
        fpga_spi_xfer_read(FPGA_SPACE_SDRAM,addr,got,n);
#endif
        if(memcmp(got,data,n)){
            unsigned i=0;while(i<n && got[i]==data[i])i++;
            stage.fault_addr=addr+i;stage.fault_expected=data[i];stage.fault_actual=got[i];
            /* Retry read only: never hide an uncertain write by rewriting. */
            for(unsigned attempt=0;attempt<2 && memcmp(got,data,n);attempt++){
                stage.read_retries++;
                fpga_spi_xfer_read(FPGA_SPACE_SDRAM,addr,got,n);
            }
#ifdef A2_SMM_BURST
            /* Only this unpublished, exclusively owned destination can be
             * rewritten. Record a separate write fallback; never retry writes
             * to a READY allocation or hide a persistent bytewise mismatch. */
            if(memcmp(got,data,n) && used_fast_write){
                burst_write_ok=false;stage.burst_write_fallbacks++;
                read_level=0;good_frames=0;
                fpga_spi_xfer_write(FPGA_SPACE_SDRAM,addr,data,n);
                fpga_spi_xfer_read(FPGA_SPACE_SDRAM,addr,got,n);
                for(unsigned attempt=0;attempt<2 && memcmp(got,data,n);attempt++){
                    stage.read_retries++;
                    fpga_spi_xfer_read(FPGA_SPACE_SDRAM,addr,got,n);
                }
            }
#endif
            if(memcmp(got,data,n)){
                i=0;while(i<n && got[i]==data[i])i++;
                stage.fault_addr=addr+i;stage.fault_expected=data[i];stage.fault_actual=got[i];
                stage.fault_reason=1;smm_ntp_fault();return false;
            }
        }
        for(unsigned i=0;i<n;i++)crc_state=crc_byte(crc_state,got[i]);
        stage.received+=n;stage.crc=crc_state^UINT32_MAX;bytes-=n;data+=n;
    }
    return true;
}
bool smm_ntp_commit(uint32_t expected_crc){
    if(stage.state!=SMM_STAGE_RECEIVING)return false;
    if(stage.received!=stage.region.size||stage.crc!=expected_crc){stage.fault_reason=3;smm_ntp_fault();return false;}
    stage.state=SMM_STAGE_READY;return true;
}
void smm_ntp_fault(void){if(stage.state==SMM_STAGE_RECEIVING){if(!stage.fault_reason)stage.fault_reason=4;stage.state=SMM_STAGE_FAULT;}}
bool smm_ntp_abort(void){
    if(stage.region.handle&&!smm_free(SMM_NTP,stage.region.handle))return false;
    memset(&stage,0,sizeof stage);crc_state=0;return true;
}
bool smm_ntp_acquire(smm_region_t *out){
    if(!out||stage.state!=SMM_STAGE_READY)return false;
    if(!smm_pin(SMM_NTP,stage.region.handle))return false;
    *out=stage.region;return true;
}
bool smm_ntp_release(smm_handle_t handle){
    return stage.state==SMM_STAGE_READY&&handle==stage.region.handle&&smm_unpin(SMM_NTP,handle);
}
smm_stage_info_t smm_ntp_info(void){return stage;}

uint16_t smm_ntp_read(uint32_t offset,uint8_t *data,uint16_t capacity){
    if(stage.state!=SMM_STAGE_READY||!data||!capacity||capacity>SMM_NTP_READ_MAX||offset>=stage.region.size)return 0;
    uint32_t left=stage.region.size-offset;
    uint16_t n=left<capacity?(uint16_t)left:capacity;
    fpga_spi_xfer_read(FPGA_SPACE_SDRAM,stage.region.base+offset,data,n);
    return n;
}

/* Synthetic diagnostic: exercise the same allocated SDRAM path without MLI or FIFO data. */
int smm_ntp_generate_step(void){
    if(stage.state!=SMM_STAGE_RECEIVING)return -1;
    uint8_t b[64];
    for(unsigned k=0;k<16 && stage.received<stage.region.size;k++){
        uint32_t left=stage.region.size-stage.received;
        uint16_t n=left<sizeof b?(uint16_t)left:sizeof b;
        for(unsigned i=0;i<n;i++){uint32_t x=stage.received+i;b[i]=(uint8_t)(x^(x>>8)^(x>>16)^(x>>24));}
        if(!smm_ntp_push(b,n))return -1;
    }
    return stage.received==stage.region.size?1:0;
}
/* Full second pass from SDRAM, in bounded steps. No publication changes until a failure. */
int smm_ntp_scan_step(void){
    if(stage.state!=SMM_STAGE_READY)return -1;
    uint8_t b[32];
    for(unsigned k=0;k<32 && scan_pos<stage.region.size;k++){
        uint32_t left=stage.region.size-scan_pos;
        uint16_t n=left<sizeof b?(uint16_t)left:sizeof b;
        fpga_spi_xfer_read(FPGA_SPACE_SDRAM,stage.region.base+scan_pos,b,n);
        for(unsigned i=0;i<n;i++)scan_crc=crc_byte(scan_crc,b[i]);
        scan_pos+=n;
    }
    if(scan_pos<stage.region.size)return 0;
    if((scan_crc^UINT32_MAX)!=stage.crc){stage.fault_reason=5;stage.fault_addr=stage.region.base;stage.state=SMM_STAGE_FAULT;return -1;}
    return 1;
}
