/* M10 A1: bounded TCP bench for Pi coprocessor transport.
 * Wire protocol A2P1: 4-byte magic, op, 3 zero bytes, uint32 LE length.
 * Echo(1): payload echoed. Download(2): response then pattern.
 * Upload(3): pattern then ACK only after full validation by the Pi.
 * No FPGA access, no file access, no audio path changes. One opt-in worker.
 */
#include "pi_link.h"
#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include <errno.h>
#include "FreeRTOS.h"
#include "task.h"
#include "lwip/sockets.h"
#include "lwip/inet.h"
#include "bflb_mtimer.h"
#include "osd_console.h"

#define PI_PORT 19777u
#define PI_BYTES (1024u*1024u)
#define PI_CHUNK 1024u
#define PI_STACK_BYTES 4096u
#define PI_ECHOS 16u
#define PI_ECHO_BYTES 32u
#define PI_TIMEOUT_US (30ull*1000000ull)
#define PI_CONNECT_US (5ull*1000000ull)

static StackType_t s_stack[PI_STACK_BYTES/sizeof(StackType_t)];
static StaticTask_t s_tcb;
static TaskHandle_t s_worker;
static bool s_busy;
static uint8_t s_buf[PI_CHUNK]; /* one owner, no payload-sized heap allocation */

static uint64_t now_us(void) { return bflb_mtimer_get_time_us(); }
static uint8_t pattern(uint32_t n)
{
    return (uint8_t)((n*31u) ^ (n>>8) ^ (n>>16));
}
static void pack(uint8_t h[12], uint8_t op, uint32_t n)
{
    memcpy(h,"A2P1",4); h[4]=op; h[5]=h[6]=h[7]=0;
    for (unsigned i=0;i<4;i++) h[8+i]=(uint8_t)(n>>(8*i));
}
static bool wait_ready(int fd, bool write, uint64_t deadline)
{
    for (;;) {
        uint64_t now=now_us();
        if(now>=deadline) return false;
        uint64_t left=deadline-now;
        if(left>1000000u) left=1000000u;
        struct timeval tv={.tv_sec=(long)(left/1000000u),.tv_usec=(long)(left%1000000u)};
        fd_set f; FD_ZERO(&f); FD_SET(fd,&f);
        int rc=lwip_select(fd+1,write?NULL:&f,write?&f:NULL,NULL,&tv);
        if(rc>0) return true;
        if(rc<0 && errno!=EINTR) return false;
    }
}
static bool transfer(int fd, uint8_t *p, size_t n, bool write, uint64_t deadline)
{
    while(n && now_us()<deadline) {
        int rc=write?lwip_send(fd,p,n,0):lwip_recv(fd,p,n,0);
        if(rc>0) {p+=rc;n-=(size_t)rc;continue;}
        if(rc==0) return false;
        if(errno==EINTR) continue;
        if(errno!=EAGAIN && errno!=EWOULDBLOCK) return false;
        if(!wait_ready(fd,write,deadline)) return false;
    }
    return n==0;
}
static bool send_header(int fd,uint8_t op,uint32_t n,uint64_t deadline)
{
    uint8_t h[12];pack(h,op,n);return transfer(fd,h,sizeof h,true,deadline);
}
static bool recv_header(int fd,uint8_t op,uint32_t n,uint64_t deadline)
{
    uint8_t h[12],expect[12];pack(expect,op,n);
    return transfer(fd,h,sizeof h,false,deadline)&&!memcmp(h,expect,sizeof h);
}
static int connect_pi(void)
{
    int fd=lwip_socket(AF_INET,SOCK_STREAM,0);
    if(fd<0)return -1;
    uint32_t one=1;
    if(lwip_ioctl(fd,FIONBIO,&one)<0) goto fail;
    /* Avoid Nagle/delayed-ACK dominating small request RTT measurements. */
    int nodelay=1;
    (void)lwip_setsockopt(fd,IPPROTO_TCP,TCP_NODELAY,&nodelay,sizeof nodelay);
    struct sockaddr_in sa;
    memset(&sa,0,sizeof sa);
    sa.sin_family=AF_INET;sa.sin_port=PP_HTONS(PI_PORT);
    sa.sin_addr.s_addr=PP_HTONL(0xc0a84d01u); /* 192.168.77.1 */
    int rc=lwip_connect(fd,(struct sockaddr *)&sa,sizeof sa);
    if(rc!=0) {
        if(errno!=EINPROGRESS && errno!=EWOULDBLOCK && errno!=EALREADY) goto fail;
        if(!wait_ready(fd,true,now_us()+PI_CONNECT_US))goto fail;
        int error=0; socklen_t len=sizeof error;
        if(lwip_getsockopt(fd,SOL_SOCKET,SO_ERROR,&error,&len)!=0 || error)goto fail;
    }
    return fd;
fail:
    lwip_close(fd);
    return -1;
}
static bool test_echo(int fd)
{
    uint64_t sum=0,max=0,min=UINT64_MAX;
    for(unsigned i=0;i<PI_ECHOS;i++){
        for(unsigned j=0;j<PI_ECHO_BYTES;j++)s_buf[j]=pattern(i*PI_ECHO_BYTES+j);
        uint64_t start=now_us(),deadline=start+PI_CONNECT_US;
        if(!send_header(fd,1,PI_ECHO_BYTES,deadline) ||
           !transfer(fd,s_buf,PI_ECHO_BYTES,true,deadline) ||
           !recv_header(fd,0x81,PI_ECHO_BYTES,deadline) ||
           !transfer(fd,s_buf,PI_ECHO_BYTES,false,deadline))return false;
        for(unsigned j=0;j<PI_ECHO_BYTES;j++)if(s_buf[j]!=pattern(i*PI_ECHO_BYTES+j))return false;
        uint64_t us=now_us()-start;sum+=us;if(us<min)min=us;if(us>max)max=us;
    }
    osd_log("PI RTT AVG %lu US MAX %lu",(unsigned long)(sum/PI_ECHOS),(unsigned long)max);
    osd_log("PI RTT MIN %lu US N=%u",(unsigned long)min,PI_ECHOS);
    return true;
}
static bool test_bulk(int fd,bool upload)
{
    uint8_t op=upload?3:2;
    uint64_t start=now_us(),deadline=start+PI_TIMEOUT_US;
    if(!send_header(fd,op,PI_BYTES,deadline))return false;
    if(!upload&&!recv_header(fd,0x82,PI_BYTES,deadline))return false;
    for(uint32_t off=0;off<PI_BYTES;off+=PI_CHUNK){
        if(upload)for(unsigned j=0;j<PI_CHUNK;j++)s_buf[j]=pattern(off+j);
        if(!transfer(fd,s_buf,PI_CHUNK,upload,deadline))return false;
        if(!upload)for(unsigned j=0;j<PI_CHUNK;j++)if(s_buf[j]!=pattern(off+j))return false;
        taskYIELD(); /* other equal-priority tasks; higher priorities preempt */
    }
    if(upload&&!recv_header(fd,0x83,PI_BYTES,deadline))return false;
    uint64_t elapsed=now_us()-start;
    if(!elapsed)elapsed=1;
    uint32_t kib=(uint32_t)(((uint64_t)PI_BYTES*1000000u)/(elapsed*1024u));
    osd_log("PI %s %lu KIB/S %lu MS OK",upload?"TX":"RX",(unsigned long)kib,(unsigned long)(elapsed/1000u));
    return true;
}
static void worker(void *arg)
{
    (void)arg;
    for(;;){
        ulTaskNotifyTake(pdTRUE,portMAX_DELAY);
        osd_log("PI A1: CONNECT 192.168.77.1:19777");
        int fd=connect_pi();
        const char *result="CONNECT FAILED";
        if(fd>=0){
            result="ECHO FAILED";
            if(test_echo(fd)){
                result="RX FAILED";
                if(test_bulk(fd,false)){
                    result="TX FAILED";
                    if(test_bulk(fd,true))result="ALL TESTS PASS";
                }
            }
            lwip_close(fd);
        }
        osd_log("PI A1: %s",result);
        __atomic_store_n(&s_busy,false,__ATOMIC_RELEASE);
    }
}
bool pi_link_start(void)
{
    if(__atomic_exchange_n(&s_busy,true,__ATOMIC_ACQ_REL))return false;
    if(!s_worker)s_worker=xTaskCreateStatic(worker,"pilink",PI_STACK_BYTES/sizeof(StackType_t),NULL,tskIDLE_PRIORITY+2,s_stack,&s_tcb);
    if(!s_worker){__atomic_store_n(&s_busy,false,__ATOMIC_RELEASE);return false;}
    xTaskNotifyGive(s_worker);
    return true;
}
