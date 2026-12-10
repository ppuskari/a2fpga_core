#include "ntp_direct.h"
#include "ntp_source.h"
#include "smm_ntp_stage.h"
#include <string.h>
/* Static bounded buffer; never allocate an entire song in BL616 SRAM. */
static uint8_t data[1024];
static const ntp_source_ops_t *src;
static uint32_t size,pos,crc;
static bool owned,scanning,opened;
static uint8_t error;
static uint32_t source_crc(uint32_t c,const uint8_t *p,unsigned n){
    while(n--){
        c^=*p++;
        for(unsigned b=0;b<8;b++)
            c=(c>>1)^((c&1u)?0xedb88320u:0u);
    }
    return c;
}
bool ntp_direct_active(void){return owned||opened;}
uint8_t ntp_direct_error(void){return error;}
static bool close_source(void){
    if(!opened)return true;
    if(!src->close())return false;
    opened=false;return true;
}
bool ntp_direct_cancel(void){
    if(!close_source())return false;
    if(owned&&!smm_ntp_abort())return false;
    src=0;owned=scanning=false;return true;
}
static int fail(uint8_t e){
    error=e;
    if(!ntp_direct_cancel())error=NTP_DIRECT_ERR_CANCEL;
    return NTP_DIRECT_ERROR;
}
bool ntp_direct_begin(unsigned source,const char *path){
    if(owned||opened||smm_ntp_info().state!=SMM_STAGE_IDLE)return false;
    error=0;src=ntp_source_find(source);
    if(!src){error=NTP_DIRECT_ERR_PROVIDER;return false;}
    if(!path||!path[0]||!src->open(path,&size)){
        error=NTP_DIRECT_ERR_OPEN;src=0;return false;
    }
    opened=true;
    if(size<9u||size>SMM_CAPACITY){fail(NTP_DIRECT_ERR_SIZE);return false;}
    if(!smm_ntp_begin(size)){fail(NTP_DIRECT_ERR_ALLOC);return false;}
    owned=true;scanning=false;pos=0;crc=UINT32_MAX;return true;
}
int ntp_direct_step(void){
    if(!owned)return fail(NTP_DIRECT_ERR_CANCEL);
    if(scanning){
        int rc=smm_ntp_scan_step();
        if(rc<0)return fail(NTP_DIRECT_ERR_SCAN);
        if(!rc)return NTP_DIRECT_MORE;
        owned=scanning=false;src=0;return NTP_DIRECT_DONE;
    }
    /* At most two 1KiB reads per step, then return to mailbox service. */
    for(unsigned chunk=0;chunk<2 && pos<size;chunk++){
        uint32_t left=size-pos;
        uint16_t n=left<sizeof data?(uint16_t)left:(uint16_t)sizeof data;
        uint16_t got=0;
        if(!src->read(data,n,&got)||got!=n)return fail(NTP_DIRECT_ERR_READ);
        if(!pos && (memcmp(data,"nfc!",4)||data[4]>2||data[5]!=4))
            return fail(NTP_DIRECT_ERR_FORMAT);
        crc=source_crc(crc,data,n);
        if(!smm_ntp_push(data,n))return fail(NTP_DIRECT_ERR_WRITE);
        pos+=n;
    }
    if(pos<size)return NTP_DIRECT_MORE;
    if(!close_source())return fail(NTP_DIRECT_ERR_CLOSE);
    if(!smm_ntp_commit(crc^UINT32_MAX))return fail(NTP_DIRECT_ERR_COMMIT);
    scanning=true;return NTP_DIRECT_MORE;
}
