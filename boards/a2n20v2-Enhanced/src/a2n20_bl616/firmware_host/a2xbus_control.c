/* M10 A1: single-flight, bounded AXB resource RPC, owned by media task.
 * No new task, SPI lock, dynamic application allocation, or PCM ownership.
 * Only compact catalog operations fit the 256-byte FPGA reply FIFO. */
#include "a2xbus_control.h"
#include "a2xbus_wire.h"
#include "lwip/sockets.h"
#include "lwip/inet.h"
#include "lwip/err.h"
#include "lwip/netif.h"
#include "bflb_mtimer.h"
#include <errno.h>
#include <string.h>

#ifndef A2XBUS_RADIO_IP
#define A2XBUS_RADIO_IP "0.0.0.0"
#endif
#ifndef A2XBUS_CONTROL_PORT
#define A2XBUS_CONTROL_PORT 48723
#endif
#define CAP 224u
enum { IDLE, CONNECTING, TX, RXH, RXB, DONE, FAIL };
static unsigned state,pos,size,op;
static uint32_t seq,start;
static int fd=-1;
static uint8_t h[AXB_HEADER],buf[CAP];
static uint32_t ms(void){return (uint32_t)bflb_mtimer_get_time_ms();}
static bool again(int e){return e==err_to_errno(ERR_WOULDBLOCK) ||
    e==err_to_errno(ERR_INPROGRESS) || e==err_to_errno(ERR_ALREADY) || e==EINTR;}
static void finish(unsigned s){if(fd>=0){lwip_close(fd);fd=-1;}state=s;}
void axctl_cancel(void){finish(IDLE);}
bool axctl_submit(uint8_t opcode,const uint8_t *p,unsigned n){
    if(state!=IDLE && state!=DONE && state!=FAIL)return false;
    if(!((opcode==0x24u && n==0)||(opcode==0x25u && n>=2 && n<=66)||
         (opcode==0x22u && n==4)||(opcode==0x23u && n==0)))return false;
    struct sockaddr_in a;
    memset(&a,0,sizeof a);a.sin_family=AF_INET;a.sin_port=htons(A2XBUS_CONTROL_PORT);
    if(!netif_default || !inet_aton(A2XBUS_RADIO_IP,&a.sin_addr) || !a.sin_addr.s_addr){state=FAIL;return true;}
    if(n)memcpy(buf,p,n);
    size=n;op=opcode;pos=0;start=ms();++seq;if(!seq)++seq;
    axb_header(h,opcode,seq,buf,n);
    fd=lwip_socket(AF_INET,SOCK_STREAM,0);
    if(fd<0){finish(FAIL);return true;}
    unsigned long one=1;
    if(lwip_ioctl(fd,FIONBIO,&one)<0){finish(FAIL);return true;}
    int rc=lwip_connect(fd,(struct sockaddr*)&a,sizeof a);
    if(rc<0 && !again(errno)){finish(FAIL);return true;}
    state=rc==0?TX:CONNECTING;return true;
}
void axctl_poll(void){
    if(state==IDLE||state==DONE||state==FAIL)return;
    if((uint32_t)(ms()-start)>=3000u){finish(FAIL);return;}
    int r;
    switch(state){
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
        finish(axb_crc(buf,size)==axb_get32(h+16)?DONE:FAIL);return;
    default:finish(FAIL);return;
    }
}
/* 0 idle/error, 1 busy, 2 successful. Caller copies data before release. */
unsigned axctl_result(const uint8_t **p,unsigned *n){
    if(state==DONE){*p=buf;*n=size;return 2;}
    return state==IDLE||state==FAIL?0:1;
}
