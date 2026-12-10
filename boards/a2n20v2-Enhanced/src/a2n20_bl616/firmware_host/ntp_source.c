#include "ntp_source.h"
#include "disk.h"
/* The disk task is the sole FatFS owner. Dedicated read-only NTP handle:
 * no sharing the FTP, MOD, instrument or mounted image file handles. */
static bool sd_open(const char *name,uint32_t *size){
    fs_req_t r={.op=FSOP_NTP_OPEN,.path=name};
    if(disk_fs_request(&r)!=0){
        /* A broker timeout may be reported after the open actually ran. */
        fs_req_t c={.op=FSOP_NTP_CLOSE};(void)disk_fs_request(&c);
        return false;
    }
    *size=r.size;return true;
}
static bool sd_read(uint8_t *data,uint16_t requested,uint16_t *actual){
    fs_req_t r={.op=FSOP_NTP_READ,.buf=data,.len=requested};
    if(disk_fs_request(&r)!=0||r.out>requested)return false;
    *actual=(uint16_t)r.out;return true;
}
static bool sd_close(void){
    fs_req_t r={.op=FSOP_NTP_CLOSE};
    return disk_fs_request(&r)==0;
}
static const ntp_source_ops_t sd={sd_open,sd_read,sd_close};
const ntp_source_ops_t *ntp_source_find(unsigned id){
    return id==NTP_SOURCE_SD?&sd:0;
}
