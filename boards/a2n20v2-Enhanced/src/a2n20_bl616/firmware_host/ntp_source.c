#include "ntp_source.h"
#include "disk.h"
#include "osd_console.h"
#include <string.h>
/* The disk task is the sole FatFS owner. Dedicated read-only NTP handle:
 * no sharing the FTP, MOD, instrument or mounted image file handles. */
/* One small media-task-owned aggregate. No per-sector logging or heap. */
static struct {
    uint32_t n,claim,queue,run,max_run,max_wait;
} qos;
static void qos_record(const fs_req_t *r)
{
    uint32_t wait=r->claim_us+r->queue_us;
    qos.n++;qos.claim+=r->claim_us;qos.queue+=r->queue_us;qos.run+=r->service_us;
    if(wait>qos.max_wait)qos.max_wait=wait;
    if(r->service_us>qos.max_run)qos.max_run=r->service_us;
}
static void qos_report(void)
{
    osd_log("NTP R6 FS N=%lu CLAIM=%lu QUEUE=%lu RUN=%lu MS",
            (unsigned long)qos.n,(unsigned long)(qos.claim/1000u),
            (unsigned long)(qos.queue/1000u),(unsigned long)(qos.run/1000u));
    osd_log("NTP R6 FS MAXWAIT=%lu MAXRUN=%lu US",
            (unsigned long)qos.max_wait,(unsigned long)qos.max_run);
}
static bool sd_open(const char *name,uint32_t *size){
    memset(&qos,0,sizeof qos);
    fs_req_t r={.op=FSOP_NTP_OPEN,.path=name};
    int rc=disk_fs_request(&r);qos_record(&r);
    if(rc!=0){
        qos_report();
        /* A broker timeout may be reported after the open actually ran. */
        fs_req_t c={.op=FSOP_NTP_CLOSE};(void)disk_fs_request(&c);
        return false;
    }
    *size=r.size;return true;
}
static bool sd_read(uint8_t *data,uint16_t requested,uint16_t *actual){
    fs_req_t r={.op=FSOP_NTP_READ,.buf=data,.len=requested};
    int rc=disk_fs_request(&r);qos_record(&r);
    if(rc!=0||r.out>requested)return false;
    *actual=(uint16_t)r.out;return true;
}
static bool sd_close(void){
    fs_req_t r={.op=FSOP_NTP_CLOSE};
    int rc=disk_fs_request(&r);qos_record(&r);qos_report();
    return rc==0;
}
static const ntp_source_ops_t sd={sd_open,sd_read,sd_close};
const ntp_source_ops_t *ntp_source_find(unsigned id){
    return id==NTP_SOURCE_SD?&sd:0;
}
