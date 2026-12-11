#include "ntp_source.h"
#include "disk.h"
#include "osd_console.h"
#include <string.h>
/* The disk task is the sole FatFS owner. Dedicated read-only NTP handle:
 * no sharing the FTP, MOD, instrument or mounted image file handles. */
/* One small media-task-owned aggregate. No per-sector logging or heap. */
static struct {
    uint32_t n,claim,queue,run,max_run,max_wait;
} qos, report;
static bool report_pending;
/* Synchronous requests owned exclusively by MEDIA. Never reuse before
 * broker returns (including an executing request that overruns a deadline). */
static fs_req_t request;
static void qos_record(const fs_req_t *r)
{
    uint32_t wait=r->claim_us+r->queue_us;
    qos.n++;qos.claim+=r->claim_us;qos.queue+=r->queue_us;qos.run+=r->service_us;
    if(wait>qos.max_wait)qos.max_wait=wait;
    if(r->service_us>qos.max_run)qos.max_run=r->service_us;
}
static void qos_report(void){report=qos;report_pending=true;}
void ntp_source_diag_poll(void)
{
    if(!report_pending)return;
    report_pending=false;
    osd_log("NTP R6 FS N=%lu CLAIM=%lu QUEUE=%lu RUN=%lu MS",
            (unsigned long)report.n,(unsigned long)(report.claim/1000u),
            (unsigned long)(report.queue/1000u),(unsigned long)(report.run/1000u));
    osd_log("NTP R6 FS MAXWAIT=%lu MAXRUN=%lu US",
            (unsigned long)report.max_wait,(unsigned long)report.max_run);
}
static bool sd_open(const char *name,uint32_t *size){
    memset(&qos,0,sizeof qos);
    memset(&request,0,sizeof request);
    request.op=FSOP_NTP_OPEN;request.path=name;
    int rc=disk_fs_request(&request);qos_record(&request);
    if(rc!=0){
        qos_report();
        /* R6 never returns early for a running request. A failed open
         * must not introduce an unnecessary nested close request. */
        return false;
    }
    *size=request.size;return true;
}
static bool sd_read(uint8_t *data,uint16_t requested,uint16_t *actual){
    memset(&request,0,sizeof request);
    request.op=FSOP_NTP_READ;request.buf=data;request.len=requested;
    int rc=disk_fs_request(&request);qos_record(&request);
    if(rc!=0||request.out>requested)return false;
    *actual=(uint16_t)request.out;return true;
}
static bool sd_close(void){
    memset(&request,0,sizeof request);request.op=FSOP_NTP_CLOSE;
    int rc=disk_fs_request(&request);qos_record(&request);qos_report();
    return rc==0;
}
static const ntp_source_ops_t sd={sd_open,sd_read,sd_close};
const ntp_source_ops_t *ntp_source_find(unsigned id){
    return id==NTP_SOURCE_SD?&sd:0;
}
