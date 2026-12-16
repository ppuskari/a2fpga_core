/* M10 A1: single-flight, bounded AXB resource RPC, owned by media task.
 * No new task, SPI lock, dynamic application allocation, or PCM ownership.
 * Only compact catalog operations fit the 256-byte FPGA reply FIFO. */
#include "a2xbus_control.h"
#include "a2xbus_radio.h"
#include "a2xbus_wire.h"
#include "lwip/sockets.h"
#include "lwip/inet.h"
#include "lwip/err.h"
#include "lwip/netif.h"
#include "bflb_mtimer.h"
#include "osd_console.h"
#include <errno.h>
#include <string.h>

#ifndef A2XBUS_RADIO_IP
#define A2XBUS_RADIO_IP "0.0.0.0"
#endif
#ifndef A2XBUS_CONTROL_PORT
#define A2XBUS_CONTROL_PORT 48723
#endif
#ifndef A2XBUS_REMOTE_ROUTE
#define A2XBUS_REMOTE_ROUTE 0
#endif
#define CAP 224u
enum { IDLE, DISC_SEND, DISC_RECV, CONNECTING, TX, RXH, RXB, DONE, FAIL };
static unsigned state,pos,size,op;
static uint32_t seq,start,discovered_ip;
static uint32_t discovered_pcm;
static uint8_t discovery[60];
static int fd=-1;
static bool background;
static axctl_diag_t diag;
#define DGET(k) __atomic_load_n(&diag.k,__ATOMIC_RELAXED)
#define DSET(k,v) __atomic_store_n(&diag.k,(v),__ATOMIC_RELAXED)
#define DINC(k) DSET(k,DGET(k)+1u)
static uint32_t us(void){return (uint32_t)bflb_mtimer_get_time_us();}
static void maxdiag(uint32_t *p,uint32_t value){if(value>__atomic_load_n(p,__ATOMIC_RELAXED))__atomic_store_n(p,value,__ATOMIC_RELAXED);}
#if A2XBUS_REMOTE_ROUTE
static uint32_t route_enabled=1u;
#endif
#if A2XBUS_REMOTE_ROUTE
static uint32_t route_ack,route_tick;
#endif
static uint8_t h[AXB_HEADER],buf[CAP];
static uint32_t ms(void){return (uint32_t)bflb_mtimer_get_time_ms();}
static bool again(int e){return e==err_to_errno(ERR_WOULDBLOCK) ||
    e==err_to_errno(ERR_INPROGRESS) || e==err_to_errno(ERR_ALREADY) || e==EINTR;}
static void finish(unsigned s){if(s==FAIL)osd_log("AXCTL FAIL OP=%02X ST=%u ERR=%d",op,state,errno);if(fd>=0){lwip_close(fd);fd=-1;}state=s;}
uint32_t axctl_discovered_ip(void){return __atomic_load_n(&discovered_ip,__ATOMIC_ACQUIRE);}
uint16_t axctl_discovered_pcm(void){return (uint16_t)__atomic_load_n(&discovered_pcm,__ATOMIC_ACQUIRE);}
void axctl_cancel(void){
    if(background){
        if(state!=DONE && state!=FAIL){DINC(cancelled);DSET(end_us,us());}
        DSET(busy,0u);
    }
    finish(IDLE);background=false;
}
bool axctl_route_enable(bool enable){
#if A2XBUS_REMOTE_ROUTE
    __atomic_store_n(&route_enabled,enable?1u:0u,__ATOMIC_RELEASE);
    return true;
#else
    (void)enable;return false;
#endif
}
void axctl_diag_read(axctl_diag_t *out){
#if A2XBUS_REMOTE_ROUTE
    out->enabled=__atomic_load_n(&route_enabled,__ATOMIC_ACQUIRE);
#else
    out->enabled=0u;
#endif
    out->busy=DGET(busy);out->polls=DGET(polls);out->done=DGET(done);
    out->fail=DGET(fail);out->cancelled=DGET(cancelled);
    out->begin_us=DGET(begin_us);out->end_us=DGET(end_us);
    out->last_rtt_us=DGET(last_rtt_us);out->max_rtt_us=DGET(max_rtt_us);
    out->last_step_us=DGET(last_step_us);out->max_step_us=DGET(max_step_us);
    out->step_at_us=DGET(step_at_us);
}
static bool nonblock(int type){
    fd=lwip_socket(AF_INET,type,0);
    if(fd<0){finish(FAIL);return false;}
    unsigned long one=1;
    if(lwip_ioctl(fd,FIONBIO,&one)<0){finish(FAIL);return false;}
    return true;
}
static void connect_to(uint32_t ip){
    struct sockaddr_in a;
    memset(&a,0,sizeof a);a.sin_family=AF_INET;a.sin_port=htons(A2XBUS_CONTROL_PORT);a.sin_addr.s_addr=ip;
    if(!nonblock(SOCK_STREAM))return;
    int rc=lwip_connect(fd,(struct sockaddr*)&a,sizeof a);
    if(rc<0 && !again(errno)){finish(FAIL);return;}
    state=rc==0?TX:CONNECTING;
}
static bool submit(uint8_t opcode,const uint8_t *p,unsigned n){
    if(state!=IDLE && state!=DONE && state!=FAIL)return false;
    if(!((opcode==0x24u && n==0)||((opcode==0x25u||opcode==0x26u||opcode==0x27u) && n>=2 && n<=66)||(opcode==0x28u && n==5)||(opcode==0x2bu && n>=4 && n<=12 && !(n&3u))||(opcode==0x32u && n==4)||
         (opcode==0x22u && n==4)||(opcode==0x23u && n==0)))return false;
    struct in_addr a;
    if(n)memcpy(buf,p,n);
    size=n;op=opcode;pos=0;start=ms();++seq;if(!seq)++seq;
    axb_header(h,opcode,seq,buf,n);
    if(!background)osd_log("AXCTL SUBMIT OP=%02X N=%u",op,size);
    if(!netif_default || !inet_aton(A2XBUS_RADIO_IP,&a)){finish(FAIL);return true;}
    if(a.s_addr){connect_to(a.s_addr);return true;}
    uint32_t known=axctl_discovered_ip();
    if(known){connect_to(known);return true;}
    if(!nonblock(SOCK_DGRAM))return true;
    int yes=1;
    if(lwip_setsockopt(fd,SOL_SOCKET,SO_BROADCAST,&yes,sizeof yes)<0){finish(FAIL);return true;}
    axb_header(discovery,0x24,0,NULL,0);
    state=DISC_SEND;return true;
}
bool axctl_submit(uint8_t opcode,const uint8_t *p,unsigned n){
    if(opcode==0x32u)return false; /* internal only */
    if(background)axctl_cancel(); /* local Apple commands have priority */
    return submit(opcode,p,n);
}
static void poll_io(void){
    if(state==IDLE||state==DONE||state==FAIL)return;
    if((uint32_t)(ms()-start)>=5000u){finish(FAIL);return;}
    int r;
    switch(state){
    case DISC_SEND:{
        struct sockaddr_in dest;
        memset(&dest,0,sizeof dest);dest.sin_family=AF_INET;dest.sin_port=htons(A2XBUS_CONTROL_PORT);
        dest.sin_addr.s_addr=0xffffffffu;
        r=lwip_sendto(fd,discovery,AXB_HEADER,0,(struct sockaddr*)&dest,sizeof dest);
        if(r<0&&again(errno))return;
        if(r!=AXB_HEADER){finish(FAIL);return;}
        state=DISC_RECV;return;
    }
    case DISC_RECV:{
        struct sockaddr_in peer;socklen_t len=sizeof peer;
        r=lwip_recvfrom(fd,discovery,sizeof discovery,0,(struct sockaddr*)&peer,&len);
        if(r<0&&again(errno))return;
        if(r<0){finish(FAIL);return;}
        const uint8_t *d=discovery+AXB_HEADER;
        if(r!=60||peer.sin_port!=htons(A2XBUS_CONTROL_PORT)||!peer.sin_addr.s_addr||
           memcmp(discovery,"AXB1",4)||discovery[4]!=1||discovery[5]!=0x24||
           discovery[6]||discovery[7]!=1||axb_get32(discovery+8)!=0||
           axb_get32(discovery+12)!=40||axb_crc(d,40)!=axb_get32(discovery+16)||
           d[0]!=1||d[1]!=1||d[3]!=3||((unsigned)d[6]<<8|d[7])!=A2XBUS_CONTROL_PORT||
           !(d[4]||d[5]))return;
        __atomic_store_n(&discovered_pcm,(uint16_t)((unsigned)d[4]<<8|d[5]),__ATOMIC_RELEASE);
        __atomic_store_n(&discovered_ip,peer.sin_addr.s_addr,__ATOMIC_RELEASE);
        osd_log("AXCTL DISCOVERED %s",inet_ntoa(peer.sin_addr));
        lwip_close(fd);fd=-1;connect_to(peer.sin_addr.s_addr);return;
    }
    case CONNECTING:{
        fd_set w,e;FD_ZERO(&w);FD_ZERO(&e);FD_SET(fd,&w);FD_SET(fd,&e);
        struct timeval tv={0,0};
        r=lwip_select(fd+1,NULL,&w,&e,&tv);
        if(r<0){if(!again(errno))finish(FAIL);return;}if(!r)return;
        int err=0;socklen_t len=sizeof err;
        if(lwip_getsockopt(fd,SOL_SOCKET,SO_ERROR,&err,&len)<0||err){finish(FAIL);return;}
        state=TX;return;
    }
    case TX:{
        const uint8_t *p=pos<AXB_HEADER?h+pos:buf+pos-AXB_HEADER;
        unsigned left=pos<AXB_HEADER?AXB_HEADER-pos:AXB_HEADER+size-pos;
        r=lwip_send(fd,p,left,0);
        if(r<0&&again(errno))return;
        if(r<=0){finish(FAIL);return;}
        pos+=(unsigned)r;
        if(pos==AXB_HEADER+size){state=RXH;pos=0;}return;
    }
    case RXH:
        r=lwip_recv(fd,h+pos,AXB_HEADER-pos,0);
        if(r<0&&again(errno))return;
        if(r<=0){finish(FAIL);return;}
        pos+=(unsigned)r;if(pos<AXB_HEADER)return;
        size=axb_get32(h+12);
        if(memcmp(h,"AXB1",4)||h[4]!=1||h[5]!=op||h[6]||h[7]!=AXB_RESPONSE||
            axb_get32(h+8)!=seq||size>CAP||!size){finish(FAIL);return;}
        state=RXB;pos=0;return;
    case RXB:
        r=lwip_recv(fd,buf+pos,size-pos,0);
        if(r<0&&again(errno))return;
        if(r<=0){finish(FAIL);return;}
        pos+=(unsigned)r;if(pos<size)return;
        if(axb_crc(buf,size)!=axb_get32(h+16)){finish(FAIL);return;}
        if(!background)osd_log("AXCTL OK OP=%02X N=%u",op,size);finish(DONE);return;
    default:finish(FAIL);return;
    }
}
/* Route polling is explicitly compiled in, only against a fixed gateway.
 * Same media-task owner and static RPC buffers. Local commands preempt polls.
 * ACK means a request was forwarded to the audio owner, not audible output. */
static void axctl_poll_impl(void){
#if A2XBUS_REMOTE_ROUTE
    if(background && !__atomic_load_n(&route_enabled,__ATOMIC_ACQUIRE)){
        axctl_cancel();route_tick=ms();
    }
#endif
    poll_io();
#if A2XBUS_REMOTE_ROUTE
    if(background && (state==DONE || state==FAIL)){
        uint32_t end=us(),elapsed=end-DGET(begin_us);
        DSET(end_us,end);DSET(last_rtt_us,elapsed);
        maxdiag(&diag.max_rtt_us,elapsed);
        if(state==DONE && size==9){DINC(done);}else{DINC(fail);}
        if(state==DONE && size==9){
            uint32_t id=axb_get32(buf);
            uint8_t action=buf[4];
            if(id && id!=route_ack && (action==1 || action==2)){
                route_ack=id;
                if(action==1)axradio_request_restart();else axradio_request(false);
                osd_log("AXROUTE ACK=%08lX ACTION=%u",(unsigned long)id,(unsigned)action);
            }
        }
        axctl_cancel();route_tick=ms();
    }
    if(__atomic_load_n(&route_enabled,__ATOMIC_ACQUIRE) && state==IDLE && netif_default && (uint32_t)(ms()-route_tick)>=2000u){
        struct in_addr a;
        route_tick=ms();
        if(!inet_aton(A2XBUS_RADIO_IP,&a)||!a.s_addr)return;
        uint8_t ack[4]={(uint8_t)(route_ack>>24),(uint8_t)(route_ack>>16),(uint8_t)(route_ack>>8),(uint8_t)route_ack};
        background=true;DSET(begin_us,us());DINC(polls);DSET(busy,1u);
        if(!submit(0x32,ack,4)){background=false;DSET(busy,0u);DINC(fail);DSET(end_us,us());}
    }
#endif
}
/* Measure actual mailbox-task control service cost separately from RPC RTT.
 * No extra network calls and no per-poll logging. */
void axctl_poll(void){
    bool was_bg=background;
    uint32_t t=us();
    axctl_poll_impl();
    if(was_bg || background){
        uint32_t end=us(),elapsed=end-t;
        DSET(last_step_us,elapsed);DSET(step_at_us,end);
        maxdiag(&diag.max_step_us,elapsed);
    }
}
/* 0 idle/error, 1 busy, 2 successful. Caller copies data before release. */
unsigned axctl_result(const uint8_t **p,unsigned *n){
    if(background)return 0;
    if(state==DONE){*p=buf;*n=size;return 2;}
    return state==IDLE||state==FAIL?0:1;
}
