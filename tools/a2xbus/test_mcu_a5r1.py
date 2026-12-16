"""Native compile and fault injection of the actual MCU radio/control C sources.
This is not a BL616 SDK build. Stubs model sockets, timer and PCM status/reset.
"""
import subprocess
import tempfile
from pathlib import Path

ROOT=Path(__file__).resolve().parents[2]
FW=ROOT/"boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host"
STUBS={
"lwip/sockets.h":r"""
#pragma once
#include <sys/socket.h>
#include <sys/select.h>
#include <sys/ioctl.h>
#include <netinet/in.h>
#include <arpa/inet.h>
int lwip_socket(int,int,int);
int lwip_ioctl(int,long,void *);
int lwip_connect(int,const struct sockaddr *,socklen_t);
int lwip_close(int);
int lwip_send(int,const void *,size_t,int);
int lwip_recv(int,void *,size_t,int);
int lwip_sendto(int,const void *,size_t,int,const struct sockaddr *,socklen_t);
int lwip_recvfrom(int,void *,size_t,int,struct sockaddr *,socklen_t *);
int lwip_select(int,fd_set *,fd_set *,fd_set *,struct timeval *);
int lwip_getsockopt(int,int,int,void *,socklen_t *);
int lwip_setsockopt(int,int,int,const void *,socklen_t);
""",
"lwip/inet.h":"#include <arpa/inet.h>\n",
"lwip/err.h":r"""
#pragma once
#include <errno.h>
enum { ERR_WOULDBLOCK=EWOULDBLOCK,ERR_INPROGRESS=EINPROGRESS,ERR_ALREADY=EALREADY };
static inline int err_to_errno(int e){return e;}
""",
"lwip/netif.h":"extern void *netif_default;\n",
"bflb_mtimer.h":"#include <stdint.h>\nuint64_t bflb_mtimer_get_time_us(void);\nuint64_t bflb_mtimer_get_time_ms(void);\n",
"fpga_spi.h":r"""
#pragma once
#include <stdint.h>
void fpga_spi_xfer_write(uint8_t,uint32_t,const uint8_t *,uint16_t);
void fpga_spi_xfer_read(uint8_t,uint32_t,uint8_t *,uint16_t);
"""
}
HARNESS=r"""
#include "a2xbus_control.h"
#include "a2xbus_radio.h"
#include "a2xbus_wire.h"
#include "lwip/sockets.h"
#include <assert.h>
#include <stdbool.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>

static uint64_t clock_us;
static unsigned level,underruns,prefills,resets,rb_logs;
static bool enabled,saw_42,saw_49,saw_60ms;
static unsigned route_acks;
static unsigned radio_seq=2,ctl_seq,ctl_op;
static unsigned rp,rn,cp,cn;
static uint8_t rb[AXB_HEADER+AXB_MAX],cb[AXB_HEADER+224];
void *netif_default=(void *)1;
uint64_t bflb_mtimer_get_time_us(void){return clock_us;}
uint64_t bflb_mtimer_get_time_ms(void){return clock_us/1000;}
unsigned lwip_alloc_failure_count(void){return 0;}
void osd_log(const char *fmt,...){
    char s[256];va_list ap;va_start(ap,fmt);vsnprintf(s,sizeof s,fmt,ap);va_end(ap);
    if(strstr(s,"AXR PLAY PREFILL="))prefills++;
    if(strstr(s,"AXROUTE ACK="))route_acks++;
    if(strstr(s,"AXRB N=")){
        rb_logs++;
        if(strstr(s,"FREE=2048 UDR=42 D=42 SUM=42"))saw_42=true;
        if(strstr(s,"UDR=7 D=7 SUM=49"))saw_49=true;
        assert(!enabled && !underruns); /* diagnostic emitted after preserving raw values, then reset */
    }
    if(strstr(s,"AXT RB")){const char *p=strstr(s," T=");if(p && strtoul(p+3,NULL,10)>=60000)saw_60ms=true;}
}
static void frame(uint8_t *b,unsigned op,unsigned seq,const uint8_t *data,unsigned n){
    axb_header(b,(uint8_t)op,seq,data,n);b[7]=1;memcpy(b+AXB_HEADER,data,n);
}
int lwip_ioctl(int f,long r,void *p){(void)f;(void)r;(void)p;return 0;}
/* Map fake descriptors to the destination port at connect. Actual C keeps
 * distinct sockets; test only one at a time during the connect call. */
static int next_fd=3;
static unsigned ports[64],udp_opens,udp_closes,udp_sends,udp_reads,udp_seq,udp_fd;
static unsigned udp_behavior,udp_send_at;
static bool udp_pending;
static uint32_t udp_ack;
int lwip_socket(int a,int b,int c){(void)a;(void)c;int fd=next_fd++;if(b==SOCK_DGRAM){udp_fd=fd;udp_opens++;}return fd;}
int lwip_connect(int f,const struct sockaddr *sa,socklen_t n){
    (void)n;ports[f]=ntohs(((const struct sockaddr_in *)sa)->sin_port);return 0;
}
int lwip_close(int f){if(f==udp_fd){udp_closes++;udp_pending=false;}return 0;}
int lwip_send(int f,const void *v,size_t n,int flags){
    (void)flags;const uint8_t *p=v;
    if(ports[f]==48722){
        assert(n==AXB_HEADER && p[5]==0x10);
        const uint8_t format[]={0,0,0xac,0x44,2,16,1,0};
        frame(rb,0x10,1,format,8);rp=0;rn=28;radio_seq=2;
    }else if(n==AXB_HEADER){
        ctl_op=p[5];ctl_seq=axb_get32(p+8);
    }else{
        uint8_t data[9]={0};assert(ctl_op==0x32 && n==4);
        frame(cb,0x32,ctl_seq,data,9);cp=0;cn=29;
    }
    clock_us+=50;return (int)n;
}
int lwip_recv(int f,void *out,size_t n,int flags){
    (void)flags;
    uint8_t *b;unsigned *p,*end;
    if(ports[f]==48722){
        if(rp==rn){
            uint8_t data[AXB_MAX]={0};frame(rb,0x11,radio_seq++,data,sizeof data);
            rp=0;rn=sizeof rb;
        }
        b=rb;p=&rp;end=&rn;
    }else{b=cb;p=&cp;end=&cn;}
    if(n>*end-*p)n=*end-*p;
    if(!n){errno=EWOULDBLOCK;return -1;}
    memcpy(out,b+*p,n);*p+=(unsigned)n;clock_us+=50;return (int)n;
}
int lwip_sendto(int f,const void *p,size_t n,int x,const struct sockaddr *a,socklen_t l){
    (void)x;(void)l;assert(f==udp_fd && n==24);
    assert(((const struct sockaddr_in *)a)->sin_port==htons(48723));
    const uint8_t *b=p;assert(b[5]==0x32 && axb_get32(b+12)==4 && axb_crc(b+20,4)==axb_get32(b+16));
    udp_seq=axb_get32(b+8);udp_ack=axb_get32(b+20);udp_sends++;udp_send_at++;
    udp_pending=udp_behavior!=2 && (udp_behavior!=1||udp_send_at>=2);
    clock_us+=50;return (int)n;
}
int lwip_recvfrom(int f,void *p,size_t n,int x,struct sockaddr *a,socklen_t *l){
    (void)x;assert(f==udp_fd && n>=29 && *l>=sizeof(struct sockaddr_in));
    if(!udp_pending){errno=EWOULDBLOCK;return -1;}
    struct sockaddr_in *peer=(struct sockaddr_in *)a;
    memset(peer,0,sizeof *peer);peer->sin_family=AF_INET;peer->sin_port=htons(48723);
    peer->sin_addr.s_addr=inet_addr("192.168.7.74");*l=sizeof *peer;
    uint8_t data[9]={0};axb_put32(data,0x12345678);data[4]=1;axb_put32(data+5,1);
    unsigned current=udp_seq;
    /* Wrong sequence, wrong sender, CRC mismatch; only fourth is accepted. */
    if(udp_behavior==1 && udp_reads<3){
        if(udp_reads==0)current--;
        if(udp_reads==1)peer->sin_addr.s_addr=inet_addr("192.168.7.99");
    }else udp_pending=false;
    frame(p,0x32,current,data,9);
    if(udp_behavior==1 && udp_reads==2)((uint8_t*)p)[16]^=1;
    udp_reads++;clock_us+=50;return 29;
}
int lwip_select(int f,fd_set *r,fd_set *w,fd_set *e,struct timeval *t){
    (void)f;(void)r;(void)w;(void)e;(void)t;return 1;
}
int lwip_getsockopt(int f,int l,int o,void *p,socklen_t *n){
    (void)f;(void)l;(void)o;(void)n;*(int *)p=0;return 0;
}
int lwip_setsockopt(int f,int l,int o,const void *p,socklen_t n){
    (void)f;(void)l;(void)o;(void)p;(void)n;return 0;
}
void fpga_spi_xfer_read(uint8_t space,uint32_t addr,uint8_t *out,uint16_t n){
    assert(space==6 && addr==0x800000 && n==16);
    memset(out,0,n);out[0]=0x50;out[1]=0x43;out[2]=1;
    unsigned free=2048-level;out[6]=free;out[7]=free>>8;
    out[8]=underruns;out[9]=underruns>>8;clock_us+=50;
}
void fpga_spi_xfer_write(uint8_t space,uint32_t addr,const uint8_t *data,uint16_t n){
    assert(space==6);
    if(addr==0x800001){assert(n==1);enabled=data[0]!=0;}
    else if(addr==0x800000){assert(n==1 && data[0]==0xa5);level=underruns=0;resets++;}
    else{assert(addr==0 && n==1024 && level<=1792);level+=256;}
    clock_us+=50;
}
static uint8_t scratch[1024];
static void tick(unsigned ms){
    clock_us+=(uint64_t)ms*1000;
    if(enabled){unsigned used=ms*44;level=used>=level?0:level-used;}
    axradio_poll(false,scratch);
}
static void until_prefill(unsigned target){
    for(unsigned i=0;i<1000 && prefills<target;i++)tick(1);
    assert(prefills==target && enabled);
}
int main(void){
    axctl_diag_t d;axctl_diag_read(&d);assert(d.enabled==1 && d.polls==0 && d.transport==2);
    axradio_request(true);until_prefill(1);
    /* Deliberately inject an observed hardware underrun after a long task gap. */
    level=0;underruns=42;tick(60);
    for(unsigned i=0;i<10 && !rb_logs;i++)tick(1);
    assert(rb_logs==1 && saw_42 && saw_60ms);
    until_prefill(2);
    level=0;underruns=7;tick(60);
    for(unsigned i=0;i<10 && rb_logs<2;i++)tick(1);
    assert(rb_logs==2 && saw_49);
    until_prefill(3);
    /* Route control is independent of PCM. Cancel an in-flight background
     * poll, keep radio active, wait beyond poll cadence, then resume. */
    clock_us=2000000;axctl_poll();axctl_diag_read(&d);
    assert(d.polls==1 && d.busy);
    assert(axctl_route_enable(false));axctl_poll();axctl_diag_read(&d);
    assert(!d.enabled && !d.busy && d.cancelled==1 && axradio_active());
    clock_us+=3000000;axctl_poll();axctl_diag_read(&d);assert(d.polls==1);
    assert(axctl_route_enable(true));udp_behavior=1;udp_send_at=0;udp_reads=0;
    for(unsigned i=0;i<60;i++){clock_us+=10000;axctl_poll();}
    axctl_diag_read(&d);
    assert(d.enabled && !d.busy && d.polls==2 && d.done==1 && d.last_rtt_us>0 && d.max_step_us>0);
    assert(d.udp_retry==1 && d.udp_bad==3 && route_acks==1 && udp_opens==2 && udp_closes==1);
    /* Duplicate command ID in a fresh valid response must not redispatch.
     * Socket remains open across the two exchanges; ACK ID is retained. */
    udp_behavior=0;clock_us+=2100000;
    for(unsigned i=0;i<10;i++){clock_us+=10000;axctl_poll();}
    axctl_diag_read(&d);
    assert(d.done==2 && route_acks==1 && udp_ack==0x12345678 && udp_opens==2);
    /* Drop every reply. Bounded retries and timeout, no automatic TCP. */
    udp_behavior=2;clock_us+=2100000;
    for(unsigned i=0;i<110;i++){clock_us+=10000;axctl_poll();}
    axctl_diag_read(&d);
    assert(d.udp_timeout==1 && d.udp_retry==3 && d.fail==1 && !d.busy && d.transport==2);
    assert(axctl_route_transport(1));
    clock_us+=2100000;
    for(unsigned i=0;i<10;i++){clock_us+=10000;axctl_poll();}
    axctl_diag_read(&d);
    assert(d.transport==1 && d.done==3 && udp_closes==2 && route_acks==1);
    assert(axradio_active());axradio_request(false);axradio_poll(false,scratch);
    assert(!axradio_active() && !enabled);
    puts("PASS A5R2 MCU native: underrun telemetry, UDP retry/peer/CRC/sequence checks, duplicate suppression, timeout, socket reuse, TCP fallback");
    return 0;
}
"""
def main():
    with tempfile.TemporaryDirectory() as tmp:
        root=Path(tmp)
        for name,body in STUBS.items():
            p=root/name;p.parent.mkdir(parents=True,exist_ok=True);p.write_text(body)
        harness=root/"harness.c"
        harness.write_text(HARNESS)
        binary=root/"test_mcu"
        subprocess.run(["cc","-std=gnu11","-O2","-Werror=implicit-function-declaration",
            "-DA2XBUS_REMOTE_ROUTE=1",'-DA2XBUS_RADIO_IP="192.168.7.74"',
            "-I",str(root),"-I",str(FW),str(FW/"a2xbus_control.c"),
            str(FW/"a2xbus_radio.c"),str(harness),"-o",str(binary)],check=True)
        subprocess.run([str(binary)],check=True)
if __name__=="__main__":main()
