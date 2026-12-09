#include "smm_ntp_stage.h"
#include "fpga_spi.h"
#include <string.h>
static smm_stage_info_t stage;
static uint32_t crc_state;
bool smm_ntp_begin(uint32_t bytes){
    if(stage.state!=SMM_STAGE_IDLE||bytes<9u)return false;
    if(!smm_alloc(SMM_NTP,bytes,512,&stage.region))return false;
    stage.received=0;stage.crc=0;crc_state=UINT32_MAX;stage.state=SMM_STAGE_RECEIVING;return true;
}
bool smm_ntp_push(const uint8_t *data,uint16_t bytes){
    if(stage.state!=SMM_STAGE_RECEIVING)return false;
    if(!data||!bytes||bytes>stage.region.size-stage.received){smm_ntp_fault();return false;}
    /* Read back every byte before updating CRC or publishing new length.
     * Use the proven bytewise SPI SDRAM path, no fast burst assumption. */
    uint8_t got[32];
    while(bytes){
        uint16_t n=bytes>sizeof got?sizeof got:bytes;
        uint32_t addr=stage.region.base+stage.received;
        fpga_spi_xfer_write(FPGA_SPACE_SDRAM,addr,data,n);
        fpga_spi_xfer_read(FPGA_SPACE_SDRAM,addr,got,n);
        if(memcmp(got,data,n)){smm_ntp_fault();return false;}
        for(unsigned i=0;i<n;i++){
            crc_state^=got[i];
            for(unsigned j=0;j<8;j++)crc_state=(crc_state>>1)^((0u-(crc_state&1u))&UINT32_C(0xedb88320));
        }
        stage.received+=n;stage.crc=crc_state^UINT32_MAX;bytes-=n;data+=n;
    }
    return true;
}
bool smm_ntp_commit(uint32_t expected_crc){
    if(stage.state!=SMM_STAGE_RECEIVING)return false;
    if(stage.received!=stage.region.size||stage.crc!=expected_crc){smm_ntp_fault();return false;}
    stage.state=SMM_STAGE_READY;return true;
}
void smm_ntp_fault(void){if(stage.state==SMM_STAGE_RECEIVING)stage.state=SMM_STAGE_FAULT;}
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
