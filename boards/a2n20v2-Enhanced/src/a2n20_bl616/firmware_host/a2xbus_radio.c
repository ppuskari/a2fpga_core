/* M9 radio A1: AXB1 framed PCM stream, single owner of SPACE6 via modpcm.
 * No separate task, heap buffer, SDRAM allocation, or SPI lock across network
 * operations. Never run network receive in the local MOD playback path.
 * Each tick has bounded work; TCP receive-window provides backpressure. */
#include "a2xbus_radio.h"
#include "a2xbus_control.h"
#include "a2xbus_wire.h"
#include "lwip/sockets.h"
#include "lwip/inet.h"
#include "lwip/err.h"
#include "lwip/netif.h"
#include "fpga_spi.h"
#include "bflb_mtimer.h"
#include "osd_console.h"
#include "lwip_alloc_guard.h"
#include <errno.h>
#include <string.h>

#ifdef A2XBUS_BOOT_GATEWAY
#include "gs_gateway.h"
#undef A2XBUS_RADIO_IP
#define A2XBUS_RADIO_IP gs_gateway()
#elif !defined(A2XBUS_RADIO_IP)
#define A2XBUS_RADIO_IP "0.0.0.0"
#endif
#ifndef A2XBUS_RADIO_PORT
#define A2XBUS_RADIO_PORT 48722
#endif
#define RADIO_OPEN 0x10u
#define RADIO_PCM  0x11u
#define PCM_SPACE 6u
#define PCM_CTRL 0x800000u
#define PCM_ENABLE 0x800001u
#define PCM_FRAMES 2048u
#define BLOCK_FRAMES 256u
#define PREFILL_FRAMES 1536u
#define START_TIMEOUT 10000u
#define DATA_TIMEOUT 3000u
enum { IDLE, CONNECTING, SENDING, ACK_HEADER, ACK_DATA, DATA_HEADER, DATA_BODY, READY };
static unsigned request, active;
static int fd=-1;
static unsigned state, pos;
static uint32_t seq, last_ms, last_report, crc, blocks, rebuffer, alloc_base;
static uint16_t low, prev_udr;
/* Fixed-size instrumentation only. Timers use wrap-safe unsigned deltas.
 * Measure completed-frame availability, not literal on-wire packet arrival. */
static uint32_t task_at, rx_at, write_at, frame_begin;
static uint32_t task_max, rx_max, frame_max, write_max, spi_max, recv_max;
static uint32_t cumulative_udr, last_diag_poll, last_diag_done, diag_report_at;
static bool task_seen, rx_seen, write_seen, frame_wait;
static uint32_t us(void){return (uint32_t)bflb_mtimer_get_time_us();}
static void max32(uint32_t *v,uint32_t n){if(n>*v)*v=n;}
static void window_reset(void){
    task_max=rx_max=frame_max=write_max=spi_max=recv_max=0u;
}
static void diag_reset(void){
    task_at=rx_at=write_at=frame_begin=0u;
    task_seen=rx_seen=write_seen=frame_wait=false;
    cumulative_udr=0u;diag_report_at=us();
    window_reset();
    axctl_diag_t d;axctl_diag_read(&d);last_diag_poll=d.polls;last_diag_done=d.done;
}
static void diag_timing(const char *kind){
    axctl_diag_t d;axctl_diag_read(&d);
    osd_log("AXT %s T=%lu RX=%lu FR=%lu WR=%lu SPI=%lu RECV=%lu us",kind,
        (unsigned long)task_max,(unsigned long)rx_max,(unsigned long)frame_max,
        (unsigned long)write_max,(unsigned long)spi_max,(unsigned long)recv_max);
    osd_log("AXP EN=%u BUSY=%u N=%lu OK=%lu ERR=%lu CAN=%lu",
        (unsigned)d.enabled,(unsigned)d.busy,(unsigned long)(d.polls-last_diag_poll),
        (unsigned long)(d.done-last_diag_done),(unsigned long)d.fail,(unsigned long)d.cancelled);
    osd_log("AXP RTT=%lu MAX=%lu STEP=%lu MAX=%lu us",
        (unsigned long)d.last_rtt_us,(unsigned long)d.max_rtt_us,
        (unsigned long)d.last_step_us,(unsigned long)d.max_step_us);
    osd_log("AXP MODE=%s RETRY=%lu BAD=%lu TIMEOUT=%lu",d.transport==2?"UDP":"TCP",
        (unsigned long)d.udp_retry,(unsigned long)d.udp_bad,(unsigned long)d.udp_timeout);
    last_diag_poll=d.polls;last_diag_done=d.done;
}
static bool claimed, enabled;
static uint8_t header[AXB_HEADER], status[16];
static uint32_t ms(void) { return (uint32_t)bflb_mtimer_get_time_ms(); }
static bool again(int e) {
    return e==err_to_errno(ERR_WOULDBLOCK) || e==err_to_errno(ERR_INPROGRESS) ||
           e==err_to_errno(ERR_ALREADY) || e==EINTR;
}
void axradio_request(bool start) {
    __atomic_store_n(&request,start?1u:2u,__ATOMIC_RELEASE);
}
void axradio_request_restart(void) {
    __atomic_store_n(&request,3u,__ATOMIC_RELEASE);
}
bool axradio_active(void) {
    return __atomic_load_n(&active,__ATOMIC_ACQUIRE)!=0u ||
           (__atomic_load_n(&request,__ATOMIC_ACQUIRE)&1u)!=0u;
}
static void ctrl(uint32_t addr,uint8_t val) {
    fpga_spi_xfer_write(PCM_SPACE,addr,&val,1u);
}
static bool snapshot(void) {
    uint32_t t=us();
    fpga_spi_xfer_read(PCM_SPACE,PCM_CTRL,status,sizeof status);
    max32(&spi_max,us()-t);
    return status[0]==0x50 && status[1]==0x43 && status[2]==1u;
}
static uint16_t free_frames(void) {
    return (uint16_t)(status[6]|((uint16_t)status[7]<<8));
}
static uint16_t udr(void) {
    return (uint16_t)(status[8]|((uint16_t)status[9]<<8));
}
static void finish(const char *why,int err) {
    if(claimed) {ctrl(PCM_ENABLE,0);ctrl(PCM_CTRL,0xA5u);}
    if(fd>=0) {lwip_close(fd);fd=-1;}
    if(state!=IDLE) {
        osd_log("AXR END %s ERR=%d BLK=%lu RB=%lu ALLOC+%u",why,err,
                (unsigned long)blocks,(unsigned long)rebuffer,
                lwip_alloc_failure_count()-alloc_base);
        osd_log("AXR END UDRSUM=%lu",(unsigned long)cumulative_udr);
        diag_timing("END");
    }
    state=IDLE;claimed=enabled=false;pos=0;
    __atomic_store_n(&active,0u,__ATOMIC_RELEASE);
}
void axradio_preempt(void) {
    /* Executed only by modpcm immediately before a local playback request. */
    __atomic_exchange_n(&request,0u,__ATOMIC_ACQ_REL);
    if(state!=IDLE)finish("LOCAL MOD",0);
}
static void next(unsigned s) {state=s;pos=0;last_ms=ms();}
static void open_radio(void) {
    struct sockaddr_in a;
    memset(&a,0,sizeof a);
    a.sin_family=AF_INET;a.sin_port=htons(A2XBUS_RADIO_PORT);
    if(!netif_default || !inet_aton(A2XBUS_RADIO_IP,&a.sin_addr)) {
        osd_log("AXR NO NET OR ENDPOINT");return;
    }
    if(!a.sin_addr.s_addr){a.sin_addr.s_addr=axctl_discovered_ip();a.sin_port=htons(axctl_discovered_pcm());}
    if(!a.sin_addr.s_addr) {
        osd_log("AXR NO NET OR ENDPOINT");return;
    }
    __atomic_store_n(&active,1u,__ATOMIC_RELEASE);
    alloc_base=lwip_alloc_failure_count();blocks=rebuffer=0;low=PCM_FRAMES;
    seq=2;claimed=enabled=false;diag_reset();next(CONNECTING);
    osd_log("AXR A1 A5R2 DIAG %s:%u",inet_ntoa(a.sin_addr),(unsigned)ntohs(a.sin_port));
    fd=lwip_socket(AF_INET,SOCK_STREAM,0);
    if(fd<0){finish("SOCKET",errno);return;}
    unsigned long one=1;
    if(lwip_ioctl(fd,FIONBIO,&one)<0){finish("NONBLOCK",errno);return;}
    int rc=lwip_connect(fd,(struct sockaddr *)&a,sizeof a);
    if(rc<0 && !again(errno)){finish("CONNECT",errno);return;}
    if(rc==0) {
        axb_header(header,RADIO_OPEN,1,NULL,0);next(SENDING);
    }
}
static bool validate(uint8_t op,uint32_t s,uint32_t n) {
    return !memcmp(header,"AXB1",4) && header[4]==1 && header[5]==op &&
           header[6]==0 && header[7]==AXB_RESPONSE &&
           axb_get32(header+8)==s && axb_get32(header+12)==n;
}
/* Return 1 when entire buffer has arrived, 0 when incomplete, -1 on failure.
 * A partial frame never reaches the PCM FIFO. */
static int rx(uint8_t *p,unsigned n) {
    uint32_t t=us();
    int r=lwip_recv(fd,p+pos,n-pos,0);
    uint32_t end=us();max32(&recv_max,end-t);
    if(r<0 && again(errno))return 0;
    if(r<=0){finish(r==0?"EOF":"RECV",r==0?0:errno);return -1;}
    if(rx_seen)max32(&rx_max,end-rx_at);
    rx_at=end;rx_seen=true;
    pos+=(unsigned)r;last_ms=ms();return pos==n?1:0;
}
void axradio_poll(bool mod_busy,uint8_t *scratch) {
    unsigned cmd=__atomic_exchange_n(&request,0u,__ATOMIC_ACQ_REL);
    if(cmd==3u){if(state!=IDLE)finish("RESELECT",0);cmd=1u;}
    if(cmd==2u && state!=IDLE){finish("STOP",0);return;}
    if(mod_busy) {
        if(state!=IDLE)finish("LOCAL MOD",0);
        if(cmd==1u)osd_log("AXR BUSY: STOP MOD FIRST");
        return;
    }
    if(cmd==1u) {
        if(state!=IDLE)osd_log("AXR ALREADY ACTIVE");
        else open_radio();
    }
    if(state==IDLE)return;
    uint32_t now=us();
    if(task_seen)max32(&task_max,now-task_at);
    task_at=now;task_seen=true;
    if((uint32_t)(ms()-last_ms)>(claimed?DATA_TIMEOUT:START_TIMEOUT)) {
        finish("TIMEOUT",0);return;
    }
    /* At most six short steps per audio tick; no blocking select or recv. */
    for(unsigned steps=0;steps<6 && state!=IDLE;steps++) {
        switch(state) {
        case CONNECTING: {
            fd_set w,e;FD_ZERO(&w);FD_ZERO(&e);FD_SET(fd,&w);FD_SET(fd,&e);
            struct timeval tv={0,0};
            int r=lwip_select(fd+1,NULL,&w,&e,&tv);
            if(r<0){if(again(errno))return;finish("SELECT",errno);return;}
            if(!r)return;
            int err=0;socklen_t len=sizeof err;
            if(lwip_getsockopt(fd,SOL_SOCKET,SO_ERROR,&err,&len)<0){finish("SO_ERROR",errno);return;}
            if(err){finish("CONNECT",err);return;}
            axb_header(header,RADIO_OPEN,1,NULL,0);next(SENDING);
            break;
        }
        case SENDING: {
            int r=lwip_send(fd,header+pos,AXB_HEADER-pos,0);
            if(r<0 && again(errno))return;
            if(r<=0){finish("OPEN SEND",r<0?errno:0);return;}
            pos+=(unsigned)r;last_ms=ms();
            if(pos<AXB_HEADER)return;
            next(ACK_HEADER);break;
        }
        case ACK_HEADER:
            if(rx(header,AXB_HEADER)!=1)return;
            if(!validate(RADIO_OPEN,1,8)){finish("OPEN HEADER",0);return;}
            crc=axb_get32(header+16);next(ACK_DATA);break;
        case ACK_DATA:
            if(rx(scratch,8)!=1)return;
            if(axb_crc(scratch,8)!=crc || axb_get32(scratch)!=44100u ||
               scratch[4]!=2 || scratch[5]!=16 || scratch[6]!=1 || scratch[7]!=0) {
                finish("FORMAT",0);return;
            }
            if(!snapshot()){finish("FPGA PC V1 REQUIRED",0);return;}
            claimed=true;ctrl(PCM_ENABLE,0);ctrl(PCM_CTRL,0xA5u);
            osd_log("AXR OPEN 44100 S16LE STEREO");
            next(DATA_HEADER);break;
        case DATA_HEADER:
            if(!frame_wait){frame_begin=us();frame_wait=true;}
            if(rx(header,AXB_HEADER)!=1)return;
            if(!validate(RADIO_PCM,seq,AXB_MAX)){finish("PCM HEADER",0);return;}
            crc=axb_get32(header+16);next(DATA_BODY);break;
        case DATA_BODY:
            if(rx(scratch,AXB_MAX)!=1)return;
            if(axb_crc(scratch,AXB_MAX)!=crc){finish("PCM CRC",0);return;}
            max32(&frame_max,us()-frame_begin);frame_wait=false;
            next(READY);break;
        case READY: {
            if(!snapshot()){finish("PCM LINK",0);return;}
            uint16_t avail=free_frames();
            if(avail>PCM_FRAMES){finish("PCM STATUS",0);return;}
            if(status[10] || status[11]){finish("PCM OVERFLOW",0);return;}
            if(enabled) {
                uint16_t count=udr();
                uint16_t level=(uint16_t)(PCM_FRAMES-avail);
                if(level<low)low=level;
                if(count!=prev_udr) {
                    /* Do not let an empty FIFO click indefinitely. Rebuffer
                     * from this validated pending frame, then restart. */
                    uint16_t delta=(uint16_t)(count-prev_udr);
                    cumulative_udr+=delta;
                    rebuffer++;
                    /* Preserve observations before reset; log after muting. */
                    axctl_diag_t d;axctl_diag_read(&d);
                    uint32_t event=us();
                    uint32_t rxage=rx_seen?event-rx_at:0u;
                    uint32_t wrage=write_seen?event-write_at:0u;
                    uint32_t ctlage=d.polls?event-d.begin_us:0xffffffffu;
                    uint32_t endage=(d.done||d.fail||d.cancelled)?event-d.end_us:0xffffffffu;
                    uint32_t stepage=d.polls?event-d.step_at_us:0xffffffffu;
                    max32(&write_max,wrage);
                    ctrl(PCM_ENABLE,0);ctrl(PCM_CTRL,0xA5u);
                    enabled=false;
                    osd_log("AXRB N=%lu SEQ=%lu FREE=%u UDR=%u D=%u SUM=%lu",
                        (unsigned long)rebuffer,(unsigned long)seq,(unsigned)avail,
                        (unsigned)count,(unsigned)delta,(unsigned long)cumulative_udr);
                    osd_log("AXRB RXAGE=%lu WRAGE=%lu POLLAGE=%lu us",
                        (unsigned long)rxage,(unsigned long)wrage,(unsigned long)ctlage);
                    osd_log("AXRB PEND=%lu BUSY=%u EN=%u STEP=%lu SAGE=%lu",
                        (unsigned long)endage,(unsigned)d.busy,(unsigned)d.enabled,
                        (unsigned long)d.last_step_us,(unsigned long)stepage);
                    diag_timing("RB");window_reset();diag_report_at=us();
                    return;
                }
            }
            if(!enabled && PCM_FRAMES-avail>=PREFILL_FRAMES) {
                prev_udr=udr();ctrl(PCM_ENABLE,1);enabled=true;
                /* Retain interval low-water evidence across rebuffer. */
                last_report=ms();
                osd_log("AXR PLAY PREFILL=%u",(unsigned)(PCM_FRAMES-avail));
            }
            /* PC v1 free count bytes are not atomically latched in RTL.
             * While consuming, a low/high rollover can overstate free by
             * up to 255 frames. Leave that margin rather than overrun FIFO. */
            if(avail < BLOCK_FRAMES+(enabled?255u:0u))return;
            uint32_t t=us();
            fpga_spi_xfer_write(PCM_SPACE,0,scratch,AXB_MAX);
            uint32_t end=us();max32(&spi_max,end-t);
            if(write_seen)max32(&write_max,end-write_at);
            write_at=end;write_seen=true;
            ++blocks;++seq;
            if(enabled && (uint32_t)(ms()-last_report)>=10000u) {
                osd_log("AXR BLK=%lu LOW=%u UDR=%u RB=%lu ALLOC+%u",
                        (unsigned long)blocks,(unsigned)low,(unsigned)udr(),
                        (unsigned long)rebuffer,lwip_alloc_failure_count()-alloc_base);
                low=PCM_FRAMES;last_report=ms();
                /* Keep the original 10s report; heavier telemetry only at
                 * 30s or recovery to reduce observer-induced contention. */
                if((uint32_t)(us()-diag_report_at)>=30000000u){
                    osd_log("AXR UDRSUM=%lu",(unsigned long)cumulative_udr);
                    diag_timing("30S");window_reset();diag_report_at=us();
                }
            }
            next(DATA_HEADER);
            /* One block per tick. At 44.1 kHz it represents 5.8 ms. */
            return;
        }
        default:finish("STATE",0);return;
        }
    }
}
