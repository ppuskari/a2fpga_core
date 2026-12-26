/* A7R2: selectable local-core or local MOD PCM publication to the existing A6 registry.
 * A single lower-priority owner task; no SPI lock held during networking.
 * No socket, capture, or polling while idle. Never touches receiver control.
 * Every immutable capture bank is verified against its FPGA CRC before POP. */
#include "a2xbus_publish.h"
#include "a2xbus_wire.h"
#include "fpga_spi.h"
#include "bflb_mtimer.h"
#include "osd_console.h"
#include "lwip/sockets.h"
#include "lwip/inet.h"
#include "lwip/err.h"
#include "lwip/netif.h"
#include "lwip_alloc_guard.h"
#include "mm.h"
#include <FreeRTOS.h>
#include "task.h"
#include <errno.h>
#include <string.h>

#ifdef A2XBUS_BOOT_GATEWAY
#include "gs_gateway.h"
#undef A2XBUS_PUBLISH_IP
#define A2XBUS_PUBLISH_IP gs_gateway()
#elif !defined(A2XBUS_PUBLISH_IP)
#define A2XBUS_PUBLISH_IP "0.0.0.0"
#endif
#ifndef A2XBUS_PUBLISH_PORT
#define A2XBUS_PUBLISH_PORT 48725
#endif
#define CAP_STATUS 0x900000u
#define CAP_POP    0x900001u
#define CAP_READY  1u
#define CAP_EN     2u
#define CAP_RUN    4u
#define PUB_OPEN   0x14u
#define PUB_PCM    0x13u
#define PUB_TIMEOUT 5000u
#define PUB_RETRY_MIN 1000u
#define PUB_RETRY_MAX 5000u
enum { IDLE, WAIT_RETRY, FLUSH, CONNECTING, SEND_OPEN, ACK_HEADER, ACK_DATA, CAPTURE, SEND_PCM };
static const uint8_t format[8]={0,0,0xac,0x44,2,16,1,0};
static uint8_t status[10], packet[AXB_HEADER+AXB_MAX];
static unsigned request, available;
#define MOD_BANKS 4u
static uint8_t *mod_ring;
static unsigned mod_epoch, mod_wr, mod_rd, mod_drops, mod_inflight;
static unsigned mod_tags[MOD_BANKS];
static unsigned mod_drop_base;
static bool mod_mode;
/* A single producer (MOD task), single consumer (publisher). No blocking,
 * no allocation/SPI/socket calls in the producer. The even/odd epoch
 * prevents a late block from leaking across stop/reconnect/source changes.
 * WRAM is allocated on demand and returned after the producer quiesces. */
void axpub_mod_submit(const uint8_t *pcm,unsigned n){
    unsigned epoch=__atomic_load_n(&mod_epoch,__ATOMIC_SEQ_CST);
    if(!(epoch&1u)||n!=AXB_MAX)return;
    __atomic_store_n(&mod_inflight,1u,__ATOMIC_SEQ_CST);
    if(epoch!=__atomic_load_n(&mod_epoch,__ATOMIC_SEQ_CST))goto done;
    unsigned w=__atomic_load_n(&mod_wr,__ATOMIC_RELAXED);
    unsigned r=__atomic_load_n(&mod_rd,__ATOMIC_ACQUIRE);
    if(w-r>=MOD_BANKS){__atomic_fetch_add(&mod_drops,1u,__ATOMIC_RELAXED);goto done;}
    unsigned slot=w%MOD_BANKS;
    memcpy(mod_ring+slot*AXB_MAX,pcm,AXB_MAX);
    mod_tags[slot]=epoch;
    __atomic_store_n(&mod_wr,w+1u,__ATOMIC_RELEASE);
 done:
    __atomic_store_n(&mod_inflight,0u,__ATOMIC_SEQ_CST);
}
static void mod_disable(void){
    unsigned e=__atomic_load_n(&mod_epoch,__ATOMIC_RELAXED);
    if(e&1u)__atomic_store_n(&mod_epoch,e+1u,__ATOMIC_SEQ_CST);
}
static void mod_release_idle(void){
    if(mod_ring && !(__atomic_load_n(&mod_epoch,__ATOMIC_SEQ_CST)&1u) &&
       !__atomic_load_n(&mod_inflight,__ATOMIC_SEQ_CST)){
        kfree(mod_ring);mod_ring=NULL;
    }
}
static void mod_enable(void){
    unsigned e=__atomic_load_n(&mod_epoch,__ATOMIC_RELAXED);
    __atomic_store_n(&mod_rd,__atomic_load_n(&mod_wr,__ATOMIC_ACQUIRE),__ATOMIC_RELEASE);
    mod_drop_base=__atomic_load_n(&mod_drops,__ATOMIC_RELAXED);
    __atomic_store_n(&mod_epoch,(e|1u),__ATOMIC_SEQ_CST);
}
static bool mod_pop(uint8_t *pcm){
    unsigned r=__atomic_load_n(&mod_rd,__ATOMIC_RELAXED);
    unsigned w=__atomic_load_n(&mod_wr,__ATOMIC_ACQUIRE);
    if(r==w)return false;
    unsigned slot=r%MOD_BANKS;
    bool live=mod_tags[slot]==__atomic_load_n(&mod_epoch,__ATOMIC_RELAXED);
    if(live)memcpy(pcm,mod_ring+slot*AXB_MAX,AXB_MAX);
    __atomic_store_n(&mod_rd,r+1u,__ATOMIC_RELEASE);
    return live;
}
static unsigned state, pos;
static int fd=-1;
static uint32_t seq, last_ms, report_ms, blocks, dropped, alloc_base, spi_errors, spi_max;
static uint16_t last_drops;
static bool claimed, bulk_ok, wanted;
static uint32_t retry_at, retry_ms=PUB_RETRY_MIN, reconnects;
static uint32_t now_ms(void){return (uint32_t)bflb_mtimer_get_time_ms();}
static uint32_t now_us(void){return (uint32_t)bflb_mtimer_get_time_us();}
static bool again(int e){
    return e==err_to_errno(ERR_WOULDBLOCK)||e==err_to_errno(ERR_INPROGRESS)||
           e==err_to_errno(ERR_ALREADY)||e==EINTR;
}
static void ctrl(uint32_t addr,uint8_t v){fpga_spi_xfer_write(FPGA_SPACE_PCM,addr,&v,1);}
static unsigned le16(const uint8_t *p){return (unsigned)p[0]|((unsigned)p[1]<<8);}
static bool snapshot(void){
    fpga_spi_xfer_read(FPGA_SPACE_PCM,CAP_STATUS,status,sizeof status);
    return status[0]=='A' && status[1]=='C' && status[2]==1 && status[9]==4 &&
           status[8]<=4 && ((status[3]&CAP_READY)!=0)==(status[8]!=0);
}
static uint16_t crc16(const uint8_t *p,unsigned n){
    uint16_t crc=0xffff;
    while(n--){
        crc^=(uint16_t)(*p++)<<8;
        for(unsigned k=0;k<8;k++) crc=(uint16_t)((crc<<1)^((crc&0x8000)?0x1021:0));
    }
    return crc;
}
bool axpub_request(bool start){
    if(!__atomic_load_n(&available,__ATOMIC_ACQUIRE))return false;
    __atomic_store_n(&request,start?1u:2u,__ATOMIC_RELEASE);
    return true;
}
bool axpub_request_mod(void){
    if(!__atomic_load_n(&available,__ATOMIC_ACQUIRE))return false;
    __atomic_store_n(&request,3u,__ATOMIC_RELEASE);return true;
}
static void stats(const char *why){
    if(mod_mode)dropped=__atomic_load_n(&mod_drops,__ATOMIC_RELAXED)-mod_drop_base;
    osd_log("AXPUB %s BLK=%lu DROP=%lu CRC=%lu SPI=%lu us %s ALLOC+%u",
        why,(unsigned long)blocks,(unsigned long)dropped,(unsigned long)spi_errors,
        (unsigned long)spi_max,mod_mode?"MOD":(bulk_ok?"BULK":"BYTE"),
        lwip_alloc_failure_count()-alloc_base);
}
static void finish(const char *why,int err){
    mod_disable();
    if(claimed)ctrl(CAP_STATUS,0);
    if(fd>=0){lwip_close(fd);fd=-1;}
    if(state!=IDLE && state!=WAIT_RETRY){stats("END");osd_log("AXPUB END %s ERR=%d",why,err);}
    state=IDLE;claimed=false;pos=0;
    if(!wanted)mod_release_idle();
    if(wanted){
        retry_at=now_ms()+retry_ms;state=WAIT_RETRY;
        osd_log("AXPUB RETRY IN %lu MS",(unsigned long)retry_ms);
        retry_ms=retry_ms<PUB_RETRY_MAX/2u?retry_ms*2u:PUB_RETRY_MAX;
    }
}
static void next(unsigned s){state=s;pos=0;last_ms=now_ms();}
static void open_packet(void){
    memcpy(packet+AXB_HEADER,format,sizeof format);
    axb_header(packet,PUB_OPEN,1,format,sizeof format);
    next(SEND_OPEN);
}
static void connect_pub(void){
    struct sockaddr_in a;
    memset(&a,0,sizeof a);a.sin_family=AF_INET;a.sin_port=htons(A2XBUS_PUBLISH_PORT);
    if(!netif_default || !inet_aton(A2XBUS_PUBLISH_IP,&a.sin_addr) || !a.sin_addr.s_addr){
        finish("NO NET OR ENDPOINT",0);return;
    }
    fd=lwip_socket(AF_INET,SOCK_STREAM,0);
    if(fd<0){finish("SOCKET",errno);return;}
    unsigned long one=1;
    if(lwip_ioctl(fd,FIONBIO,&one)<0){finish("NONBLOCK",errno);return;}
#ifdef TCP_NODELAY
    int nodelay=1;
    if(lwip_setsockopt(fd,IPPROTO_TCP,TCP_NODELAY,&nodelay,sizeof nodelay)<0){
        finish("NODELAY",errno);return;
    }
#endif
    next(CONNECTING);
    int rc=lwip_connect(fd,(struct sockaddr *)&a,sizeof a);
    if(rc<0 && !again(errno)){finish("CONNECT",errno);return;}
    if(!rc)open_packet();
}
static bool send_step(unsigned count,unsigned s){
    int n=lwip_send(fd,packet+pos,count-pos,0);
    if(n<0 && again(errno))return false;
    if(n<=0){finish("SEND",n<0?errno:0);return false;}
    pos+=(unsigned)n;last_ms=now_ms();
    if(pos!=count)return false;
    if(state==SEND_PCM){++blocks;++seq;}
    next(s);return true;
}
static int recv_step(uint8_t *p,unsigned count){
    int n=lwip_recv(fd,p+pos,count-pos,0);
    if(n<0 && again(errno))return 0;
    if(n<=0){finish("ACK RECV",n<0?errno:0);return -1;}
    pos+=(unsigned)n;last_ms=now_ms();return pos==count?1:0;
}
static bool read_bank(uint16_t want){
    uint32_t start=now_us();
    for(unsigned attempt=0;attempt<2;attempt++){
        for(uint16_t i=0;i<AXB_MAX;i+=128)
            fpga_spi_capture_chunk(i,packet+AXB_HEADER+i,bulk_ok);
        if(crc16(packet+AXB_HEADER,AXB_MAX)==want){
            uint32_t elapsed=now_us()-start;if(elapsed>spi_max)spi_max=elapsed;
            return true;
        }
        ++spi_errors;
        if(!bulk_ok)break;
        bulk_ok=false;osd_log("AXPUB SPI CRC RETRY BYTEWISE");
    }
    return false;
}
/* One bounded state step. Returns true when immediate progress is possible. */
bool axpub_poll(void){
    if(!wanted || !mod_mode)mod_release_idle();
    unsigned cmd=__atomic_exchange_n(&request,0u,__ATOMIC_ACQ_REL);
    if(cmd==2){wanted=false;if(state!=IDLE)finish("STOP",0);return false;}
    if(cmd==1 || cmd==3){
        bool next_mod=cmd==3;
        if(state!=IDLE && state!=WAIT_RETRY && next_mod!=mod_mode){
            wanted=false;finish("SOURCE SWITCH",0);
        }
        if(state==IDLE || state==WAIT_RETRY){
            mod_mode=next_mod;
            wanted=true;retry_ms=PUB_RETRY_MIN;reconnects=0;state=IDLE;
        }
    }
    if(state==WAIT_RETRY){
        if((int32_t)(now_ms()-retry_at)<0)return false;
        ++reconnects;state=IDLE;
        osd_log("AXPUB RECONNECT %lu",(unsigned long)reconnects);
    }
    if(state==IDLE && wanted){
        if(mod_mode){
            if(!mod_ring)mod_ring=kmalloc(MOD_BANKS*AXB_MAX,MM_FLAG_HEAP_WRAM_0|MM_FLAG_ALIGN_CACHE);
            if(!mod_ring){wanted=false;osd_log("AXPUB MOD DISABLED: NO 4096 WRAM");return false;}
            blocks=dropped=spi_errors=spi_max=0;
            mod_drop_base=__atomic_load_n(&mod_drops,__ATOMIC_RELAXED);
            alloc_base=lwip_alloc_failure_count();seq=2;connect_pub();
            return state!=IDLE && state!=WAIT_RETRY;
        }
        // Hardware capability/CRC faults require deliberate operator restart.
        if(!snapshot()){wanted=false;osd_log("AXPUB FPGA AC V1 REQUIRED");return false;}
        claimed=true;blocks=dropped=spi_errors=spi_max=0;bulk_ok=true;
        alloc_base=lwip_alloc_failure_count();seq=2;ctrl(CAP_STATUS,0);next(FLUSH);
    }
    if(state==IDLE)return false;
    if((uint32_t)(now_ms()-last_ms)>PUB_TIMEOUT){finish("TIMEOUT",0);return false;}
    switch(state){
    case FLUSH:
        if(!snapshot()){wanted=false;finish("CAP LINK",0);return false;}
        if(status[3]&(CAP_EN|CAP_RUN))return false;
        if(status[3]&CAP_READY){ctrl(CAP_POP,0xa5);return true;}
        last_drops=(uint16_t)le16(status+4);connect_pub();return state!=IDLE;
    case CONNECTING:{
        fd_set w,e;FD_ZERO(&w);FD_ZERO(&e);FD_SET(fd,&w);FD_SET(fd,&e);
        struct timeval tv={0,0};int rc=lwip_select(fd+1,NULL,&w,&e,&tv);
        if(rc<0){if(!again(errno))finish("SELECT",errno);return false;}
        if(!rc)return false;
        int err=0;socklen_t len=sizeof err;
        if(lwip_getsockopt(fd,SOL_SOCKET,SO_ERROR,&err,&len)<0){finish("SO_ERROR",errno);return false;}
        if(err){finish("CONNECT",err);return false;}open_packet();return true;}
    case SEND_OPEN:return send_step(AXB_HEADER+sizeof format,ACK_HEADER);
    case ACK_HEADER:
        if(recv_step(packet,AXB_HEADER)!=1)return false;
        if(memcmp(packet,"AXB1",4)||packet[4]!=1||packet[5]!=PUB_OPEN||
           packet[6]!=0||packet[7]!=AXB_RESPONSE||axb_get32(packet+8)!=1||
           axb_get32(packet+12)!=sizeof format||axb_get32(packet+16)!=axb_crc(format,sizeof format)){
            wanted=false;finish("ACK HEADER",0);return false;}
        next(ACK_DATA);return true;
    case ACK_DATA:
        if(recv_step(packet+AXB_HEADER,sizeof format)!=1)return false;
        if(memcmp(packet+AXB_HEADER,format,sizeof format)){wanted=false;finish("FORMAT",0);return false;}
        if(mod_mode)mod_enable();else ctrl(CAP_STATUS,1);
        retry_ms=PUB_RETRY_MIN;report_ms=now_ms();next(CAPTURE);
        osd_log(mod_mode?"AXPUB OPEN A7R2 44100 S16LE LOCAL MOD":"AXPUB OPEN A7R2 44100 S16LE LOCAL CORE");return true;
    case CAPTURE:{
        if(mod_mode){
            if((uint32_t)(now_ms()-report_ms)>=5000u){stats("RUN");report_ms=now_ms();}
            if(!mod_pop(packet+AXB_HEADER))return false;
            axb_header(packet,PUB_PCM,seq,packet+AXB_HEADER,AXB_MAX);
            next(SEND_PCM);return true;
        }
        if(!snapshot()){wanted=false;finish("CAP LINK",0);return false;}
        unsigned n=le16(status+4);
        dropped+=(uint16_t)(n-last_drops);last_drops=(uint16_t)n;
        if((uint32_t)(now_ms()-report_ms)>=5000u){stats("RUN");report_ms=now_ms();spi_max=0;}
        if(!(status[3]&CAP_READY))return false;
        if(!read_bank((uint16_t)le16(status+6))){wanted=false;finish("CAP CRC",0);return false;}
        // Data already private in the packet; free FPGA bank before network I/O.
        ctrl(CAP_POP,0xa5);
        axb_header(packet,PUB_PCM,seq,packet+AXB_HEADER,AXB_MAX);
        next(SEND_PCM);return true;}
    case SEND_PCM:return send_step(AXB_HEADER+AXB_MAX,CAPTURE);
    default:wanted=false;finish("INVALID",0);return false;
    }
}
void axpub_task(void *arg){
    (void)arg;
    __atomic_store_n(&available,1u,__ATOMIC_RELEASE);
    for(;;){
        // No blocking network calls or SPI across task yield. Cap immediate
        // work to four complete steps; high-priority audio/USB remain free.
        for(unsigned i=0;i<4;i++)if(!axpub_poll())break;
        vTaskDelay(1);
    }
}
