/* M9 A1.2: bounded, on-demand Ethernet transport diagnostic.
 * No new task, no FPGA/SDRAM/SD/SPI access, no persistent socket.
 * The one shared buffer is owned exclusively by the Telnet task.
 * Server closes idle connections after 5 s; each probe negotiates anew.
 */
#include "a2xbus_client.h"
#include "a2xbus_wire.h"
#include "lwip/sockets.h"
#include "lwip/err.h" /* use SDK-linked err_to_errno, not newlib socket constants */
#include "lwip/inet.h"
#include "lwip/netif.h"
#include "bflb_mtimer.h"
#include "usb_osal.h"
#include "osd_console.h"
#include "lwip_alloc_guard.h"
#include <errno.h>
#include <string.h>
#include <stdint.h>

#ifdef A2XBUS_BOOT_GATEWAY
#include "gs_gateway.h"
#undef A2XBUS_SERVER_IP
#define A2XBUS_SERVER_IP gs_gateway()
#elif !defined(A2XBUS_SERVER_IP)
#define A2XBUS_SERVER_IP "0.0.0.0"
#endif
#ifndef A2XBUS_SERVER_PORT
#define A2XBUS_SERVER_PORT 48721
#endif

#define RPC_MS 2000u
#define RUN_MS 60000u
static uint8_t payload[AXB_MAX];
enum { OK=0, TIMEOUT=-1, IO=-2, HEADER=-3, CRC=-4, DATA=-5, CAPS=-6 };
static uint32_t now_ms(void) {
    return (uint32_t)(bflb_mtimer_get_time_us()/1000u);
}
static uint32_t deadline(uint32_t run_end) {
    uint32_t now=now_ms();
    int32_t left=(int32_t)(run_end-now);
    return left <= (int32_t)RPC_MS ? run_end : now+RPC_MS;
}
/* BL616 SDK v2.3.27 compiles lwIP with LWIP_PROVIDE_ERRNO.
 * Its socket error numbers differ from newlib's <errno.h> (e.g.
 * EINPROGRESS=115 in lwIP, 119 in newlib). errno storage is provided
 * by __errno() in the SDK, but comparisons must use lwIP's mapping.
 * Do not globally redefine errno macros or modify the SDK. */
static int pending(int e) {
    return e==err_to_errno(ERR_INPROGRESS) ||
           e==err_to_errno(ERR_ALREADY) ||
           e==err_to_errno(ERR_WOULDBLOCK);
}
static int transient(void) {
    return pending(errno) || errno==EINTR;
}
static int ready(int fd, int writing, uint32_t end) {
    for (;;) {
        int32_t left=(int32_t)(end-now_ms());
        if(left<=0) return TIMEOUT;
        fd_set fds;
        FD_ZERO(&fds);
        FD_SET(fd,&fds);
        struct timeval tv;
        tv.tv_sec=left/1000;
        tv.tv_usec=(left%1000)*1000;
        int r=lwip_select(fd+1,writing?NULL:&fds,writing?&fds:NULL,NULL,&tv);
        if(r>0 && FD_ISSET(fd,&fds)) return OK;
        if(r==0) return TIMEOUT;
        if(r<0 && errno!=EINTR) return IO;
    }
}
static int transfer(int fd, uint8_t *p, uint32_t n, int writing, uint32_t end) {
    while(n) {
        int r=ready(fd,writing,end);
        if(r) return r;
        r=writing?lwip_send(fd,p,n,0):lwip_recv(fd,p,n,0);
        if(r<0 && transient()) continue;
        if(r==0) {errno=err_to_errno(ERR_RST);return IO;}
        if(r<0) return IO;
        p+=r; n-=(uint32_t)r;
    }
    return OK;
}
static int rpc(int fd,uint8_t op,uint32_t seq,uint32_t n,uint32_t *out,uint32_t end) {
    uint8_t h[AXB_HEADER];
    axb_header(h,op,seq,payload,n);
    int r=transfer(fd,h,sizeof(h),1,end);
    if(!r) r=transfer(fd,payload,n,1,end);
    if(!r) r=transfer(fd,h,sizeof(h),0,end);
    if(r) return r;
    if(memcmp(h,"AXB1",4)||h[4]!=1||h[5]!=op||h[6]||h[7]!=AXB_RESPONSE||
       axb_get32(h+8)!=seq) return HEADER;
    *out=axb_get32(h+12);
    if(*out>AXB_MAX) return HEADER;
    r=transfer(fd,payload,*out,0,end);
    if(r) return r;
    return axb_crc(payload,*out)==axb_get32(h+16)?OK:CRC;
}
void a2xbus_probe(unsigned count) {
    struct sockaddr_in a;
    memset(&a,0,sizeof(a));
    a.sin_family=AF_INET;
    a.sin_port=htons(A2XBUS_SERVER_PORT);
    if(!netif_default || !inet_aton(A2XBUS_SERVER_IP,&a.sin_addr) ||
       a.sin_addr.s_addr==0 || !count || count>1000) {
        osd_log("AXB: NO NET OR SERVER CONFIG");
        return;
    }
    uint32_t start=now_ms(), run_end=start+RUN_MS;
    unsigned done=0, bytes=0;
    uint32_t min=UINT32_MAX,max=0,sum=0,n=0,caps=0;
    int rc=IO,fd=-1,err=0;
    unsigned alloc=lwip_alloc_failure_count();
    const char *stage="SOCKET";
    osd_log("AXB A1.2R1 %s:%u N=%u",A2XBUS_SERVER_IP,(unsigned)A2XBUS_SERVER_PORT,count);
    osd_log("AXB ERRMAP PROGRESS=%d LIBC=%d",err_to_errno(ERR_INPROGRESS),EINPROGRESS);
    fd=lwip_socket(AF_INET,SOCK_STREAM,0);
    if(fd<0) goto finish;
    stage="NONBLOCK";
    unsigned long one=1;
    if(lwip_ioctl(fd,FIONBIO,&one)<0) goto finish;
    stage="CONNECT";
    if(lwip_connect(fd,(struct sockaddr *)&a,sizeof(a))<0) {
        err=errno;
        if(!pending(err)) goto finish;
        stage="CONNECT WAIT";
        err=0;
        rc=ready(fd,1,deadline(run_end));
        if(rc) goto finish;
        stage="CONNECT SOERR";
        socklen_t len=sizeof(err);
        rc=IO;
        if(lwip_getsockopt(fd,SOL_SOCKET,SO_ERROR,&err,&len)<0) {
            err=errno;
            goto finish;
        }
        if(err) goto finish;
    }
    osd_log("AXB TCP CONNECT OK");
    { int on=1; (void)lwip_setsockopt(fd,IPPROTO_TCP,TCP_NODELAY,&on,sizeof(on)); }
    stage="HELLO";
    rc=rpc(fd,AXB_HELLO,1,0,&n,deadline(run_end));
    if(rc) goto finish;
    if(n!=8 || ((caps=axb_get32(payload))&3u)!=3u ||
       axb_get32(payload+4)<AXB_MAX) {rc=CAPS;goto finish;}
    osd_log("AXB HELLO OK CAP=%08X MAX=%u",(unsigned)caps,(unsigned)axb_get32(payload+4));
    stage="ECHO";
    for(unsigned i=0;i<count;i++) {
        static const uint16_t lengths[]={0,64,512,1024};
        uint32_t size=lengths[i&3u];
        if((int32_t)(run_end-now_ms())<=0) {rc=TIMEOUT;break;}
        for(uint32_t j=0;j<size;j++) payload[j]=(uint8_t)(i+j);
        uint32_t t=(uint32_t)bflb_mtimer_get_time_us();
        rc=rpc(fd,AXB_ECHO,i+2,size,&n,deadline(run_end));
        if(rc) break;
        if(n!=size) {rc=DATA;break;}
        for(uint32_t j=0;j<size;j++) if(payload[j]!=(uint8_t)(i+j)) {rc=DATA;break;}
        if(rc) break;
        uint32_t rtt=(uint32_t)bflb_mtimer_get_time_us()-t;
        if(rtt<min) min=rtt;
        if(rtt>max) max=rtt;
        sum+=rtt; bytes+=size; done++;
        usb_osal_msleep(1); /* yield between frames; outside RPC measurement */
    }
finish:
    if(rc && !err && rc==IO) err=errno;
    if(fd>=0) lwip_close(fd);
    osd_log("AXB %s STAGE=%s RC=%d ERR=%d",rc?"FAIL":"PASS",stage,rc,err);
    osd_log("AXB ECHO %u/%u BYTES=%u MS=%u",done,count,bytes,(unsigned)(now_ms()-start));
    if(done) osd_log("AXB RTT US MIN/AVG/MAX %u/%u/%u",(unsigned)min,(unsigned)(sum/done),(unsigned)max);
    osd_log("AXB ALLOC FAIL +%u",lwip_alloc_failure_count()-alloc);
}
