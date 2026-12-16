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
#include <string.h>
#include <errno.h>

static uint64_t clock_us;
static unsigned level,underruns,prefills,resets,rb_logs;
static bool enabled,saw_42,saw_49,saw_60ms;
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
    if(strstr(s,"AXRB N=")){
        rb_logs++;
        if(strstr(s,"FREE=2048 UDR=42 D=42 SUM=42"))saw_42=true;
        if(strstr(s,"UDR=7 D=7 SUM=49"))saw_49=true;
        assert(!enabled && !underruns); /* diagnostic emitted after preserving raw values, then reset */
    }
    if(strstr(s,"AXT RB") && strstr(s,"T=60000"))saw_60ms=true;
}
static void frame(uint8_t *b,unsigned op,unsigned seq,const uint8_t *data,unsigned n){
    axb_header(b,(uint8_t)op,seq,data,n);b[7]=1;memcpy(b+AXB_HEADER,data,n);
}
int lwip_socket(int a,int b,int c){(void)a;(void)b;(void)c;return 3;}
int lwip_ioctl(int f,long r,void *p){(void)f;(void)r;(void)p;return 0;}
/* Map fake descriptors to the destination port at connect. Actual C keeps
 * distinct sockets; test only one at a time during the connect call. */
static int next_fd=3;
static unsigned ports[64];
int fake_socket(int a,int b,int c){(void)a;(void)b;(void)c;return next_fd++;}
int lwip_connect(int f,const struct sockaddr *sa,socklen_t n){
    (void)n;ports[f]=ntohs(((const struct sockaddr_in *)sa)->sin_port);return 0;
}
int lwip_close(int f){(void)f;return 0;}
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
    (void)f;(void)p;(void)n;(void)x;(void)a;(void)l;return -1;
}
int lwip_recvfrom(int f,void *p,size_t n,int x,struct sockaddr *a,socklen_t *l){
    (void)f;(void)p;(void)n;(void)x;(void)a;(void)l;return -1;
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
    axctl_diag_t d;axctl_diag_read(&d);assert(d.enabled==1 && d.polls==0);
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
    assert(axctl_route_enable(true));
    for(unsigned i=0;i<10;i++){clock_us+=10000;axctl_poll();}
    axctl_diag_read(&d);
    assert(d.enabled && !d.busy && d.polls==2 && d.done==1 && d.last_rtt_us>0 && d.max_step_us>0);
    assert(axradio_active());axradio_request(false);axradio_poll(false,scratch);
    assert(!axradio_active() && !enabled);
    puts("PASS A5R1 MCU native: injected underruns 42+7 retained, task gap, route cancellation/resume, PCM independence");
    return 0;
}
"""
def main():
    with tempfile.TemporaryDirectory() as tmp:
        root=Path(tmp)
        for name,body in STUBS.items():
            p=root/name;p.parent.mkdir(parents=True,exist_ok=True);p.write_text(body)
        # Rename the production's socket references to a stub which assigns
        # unique descriptors. Other mocked APIs retain their existing names.
        sockets=root/"lwip/sockets.h"
        sockets.write_text(sockets.read_text()+"\n#define lwip_socket fake_socket\nint fake_socket(int,int,int);\n")
        # Avoid macro collision with the obsolete harness dummy function.
        harness=root/"harness.c"
        harness.write_text(HARNESS.replace("int lwip_socket(int a,int b,int c){(void)a;(void)b;(void)c;return 3;}\n",""))
        binary=root/"test_mcu"
        subprocess.run(["cc","-std=gnu11","-O2","-Werror=implicit-function-declaration",
            "-DA2XBUS_REMOTE_ROUTE=1",'-DA2XBUS_RADIO_IP="192.168.7.74"',
            "-I",str(root),"-I",str(FW),str(FW/"a2xbus_control.c"),
            str(FW/"a2xbus_radio.c"),str(harness),"-o",str(binary)],check=True)
        subprocess.run([str(binary)],check=True)
if __name__=="__main__":main()
