"""Compile and exercise the actual A7 publisher using native mocks.
No BL616 SDK, physical SPI or timing claim is implied."""
from pathlib import Path
import tempfile
import subprocess
from test_mcu_a5r1 import STUBS, FW

HARNESS=r"""
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdarg.h>
#include "a2xbus_publish.c"
static uint64_t clock_us;
static unsigned writes,pops,sockets,closes,frames,txlen,rxpos,rxlen,spi_reads,expect_seq;
static bool old_fpga,sim_enabled,sim_ready,corrupt_fast,corrupt_slow,network_fail;
static uint8_t wire_tx[AXB_HEADER+AXB_MAX],ack[28],expected[AXB_MAX];
void *netif_default=(void *)1;
uint64_t bflb_mtimer_get_time_us(void){return clock_us;}
uint64_t bflb_mtimer_get_time_ms(void){return clock_us/1000;}
unsigned lwip_alloc_failure_count(void){return 0;}
void osd_log(const char *fmt,...){(void)fmt;}
void vTaskDelay(unsigned t){(void)t;}
void fpga_spi_xfer_write(uint8_t space,uint32_t a,const uint8_t *p,uint16_t n){
    assert(space==6 && n==1);++writes;
    if(a==CAP_STATUS){sim_enabled=*p!=0;if(sim_enabled)sim_ready=true;}
    else {assert(a==CAP_POP&&*p==0xa5&&sim_ready);sim_ready=false;++pops;}
}
void fpga_spi_xfer_read(uint8_t space,uint32_t a,uint8_t *p,uint16_t n){
    assert(space==6&&a==CAP_STATUS&&n==10);++spi_reads;memset(p,0,n);
    p[0]=old_fpga?'P':'A';p[1]='C';p[2]=1;
    p[3]=(sim_enabled?6:0)|(sim_ready?1:0);
    unsigned crc=crc16(expected,sizeof expected);
    p[6]=crc&255;p[7]=crc>>8;p[8]=sim_ready?1:0;p[9]=4;
}
void fpga_spi_capture_chunk(uint16_t off,uint8_t *p,bool fast){
    assert(sim_enabled&&sim_ready&&off+128u<=AXB_MAX);
    memcpy(p,expected+off,128);
    if(off==0&&(fast?corrupt_fast:corrupt_slow))p[0]^=0x11;
}
int lwip_socket(int a,int b,int c){(void)a;(void)b;(void)c;++sockets;return 3;}
int lwip_close(int f){assert(f==3);++closes;return 0;}
int lwip_ioctl(int f,long a,void *p){(void)f;(void)a;(void)p;return 0;}
int lwip_connect(int f,const struct sockaddr *p,socklen_t n){
    (void)f;(void)n;assert(ntohs(((const struct sockaddr_in *)p)->sin_port)==48725);return 0;
}
int lwip_select(int f,fd_set*a,fd_set*b,fd_set*c,struct timeval*d){
    (void)f;(void)a;(void)b;(void)c;(void)d;return 1;
}
int lwip_getsockopt(int f,int l,int o,void*p,socklen_t*n){
    (void)f;(void)l;(void)o;(void)n;*(int*)p=0;return 0;
}
int lwip_setsockopt(int f,int l,int o,const void*p,socklen_t n){
    (void)f;(void)l;(void)o;(void)p;(void)n;return 0;
}
int lwip_send(int f,const void *p,size_t n,int flags){
    (void)flags;assert(f==3);
    if(network_fail){errno=ECONNRESET;return -1;}
    if(n>113)n=113;
    assert(txlen+n<=sizeof wire_tx);
    memcpy(wire_tx+txlen,p,n);txlen+=(unsigned)n;
    if(txlen>=AXB_HEADER){
        unsigned len=axb_get32(wire_tx+12);
        if(txlen==AXB_HEADER+len){
            const uint8_t *body=wire_tx+AXB_HEADER;
            assert(!memcmp(wire_tx,"AXB1",4)&&wire_tx[4]==1&&wire_tx[6]==0&&wire_tx[7]==0);
            assert(axb_get32(wire_tx+16)==axb_crc(body,len));
            if(wire_tx[5]==PUB_OPEN){
                assert(len==8&&axb_get32(wire_tx+8)==1&&!memcmp(body,format,8));
                axb_header(ack,PUB_OPEN,1,format,8);ack[7]=1;memcpy(ack+20,format,8);
                rxpos=0;rxlen=28;expect_seq=2;
            }else{
                assert(wire_tx[5]==PUB_PCM&&len==AXB_MAX&&axb_get32(wire_tx+8)==expect_seq++);
                assert(!memcmp(body,expected,AXB_MAX));++frames;
            }
            txlen=0;
        }
    }
    return (int)n;
}
int lwip_recv(int f,void *p,size_t n,int flags){
    (void)f;(void)flags;if(n>5)n=5;if(n>rxlen-rxpos)n=rxlen-rxpos;
    if(!n){errno=EWOULDBLOCK;return -1;}
    memcpy(p,ack+rxpos,n);rxpos+=(unsigned)n;return (int)n;
}
static void ticks(unsigned n){while(n--){axpub_poll();clock_us+=1000;}}
int main(void){
    for(unsigned i=0;i<AXB_MAX;i++)expected[i]=(uint8_t)(i*37u+13u);
    assert(crc16((const uint8_t*)"123456789",9)==0x29b1);
    available=1;
    old_fpga=true;assert(axpub_request(true));ticks(10);
    assert(!writes&&!sockets&&state==IDLE);
    old_fpga=false;sim_ready=true;corrupt_fast=true;
    assert(axpub_request(true));ticks(100);
    assert(state==CAPTURE&&frames==1&&pops==2&&sockets==1&&spi_errors==1&&!bulk_ok);
    assert(axpub_request(false));ticks(1);assert(state==IDLE&&!sim_enabled&&closes==1);
    corrupt_slow=true;assert(axpub_request(true));ticks(100);
    assert(state==IDLE&&!sim_enabled&&closes==2&&frames==1&&pops==2);
    assert(spi_errors==2); /* corrupt immutable bank never acknowledged */
    corrupt_fast=corrupt_slow=false;
    assert(axpub_request(true));ticks(100);assert(state==CAPTURE&&frames==2&&sockets==3);
    sim_ready=true;network_fail=true;ticks(100);
    assert(state==WAIT_RETRY&&!sim_enabled&&closes==3);
    network_fail=false;ticks(1500);
    assert(state==CAPTURE&&frames==3&&sockets==4&&reconnects==1);
    sim_ready=true;network_fail=true;ticks(100);
    assert(state==WAIT_RETRY&&!sim_enabled&&closes==4);
    assert(axpub_request(false));ticks(6000);
    assert(state==IDLE&&!wanted&&sockets==4);
    puts("PASS A7R1 disconnect, backoff reconnect and cancellation");
    old_fpga=true;network_fail=false;
    unsigned w0=writes,rd0=spi_reads,f0=frames;
    axpub_mod_submit(expected,AXB_MAX);assert(!mod_ring);
    assert(axpub_request_mod());ticks(100);
    assert(state==CAPTURE&&mod_mode&&mod_ring&&writes==w0&&spi_reads==rd0);
    for(unsigned i=0;i<MOD_BANKS+1;i++)axpub_mod_submit(expected,AXB_MAX);
    assert(mod_wr-mod_rd==MOD_BANKS&&mod_drops==1);
    ticks(100);assert(frames==f0+MOD_BANKS&&writes==w0&&spi_reads==rd0);
    axpub_mod_submit(expected,AXB_MAX);
    network_fail=true;ticks(10);assert(state==WAIT_RETRY);
    network_fail=false;ticks(1500);assert(state==CAPTURE);
    ticks(20);assert(frames==f0+MOD_BANKS); /* no stale queued block */
    axpub_mod_submit(expected,AXB_MAX);ticks(30);
    assert(frames==f0+MOD_BANKS+1);
    assert(axpub_request(false));ticks(2);
    assert(state==IDLE&&!mod_ring&&!wanted&&writes==w0&&spi_reads==rd0);
    assert(axpub_request_mod());ticks(50);assert(state==CAPTURE&&mod_ring);
    old_fpga=false;
    assert(axpub_request(true));ticks(100);assert(!mod_mode&&claimed&&!mod_ring);
    assert(axpub_request(false));ticks(2);assert(state==IDLE);
    puts("PASS A7R2 MOD SPSC queue, overflow, no SPI, reconnect, source switch and WRAM release");
    puts("PASS A7 native publisher: old FPGA gate, stale bank flush, partial TCP, CRC fallback, stop and bad bank fail-closed");
    return 0;
}
"""

def run():
    with tempfile.TemporaryDirectory() as tmp:
        root=Path(tmp)
        stubs=dict(STUBS)
        stubs["fpga_spi.h"] += "\n#include <stdbool.h>\n#define FPGA_SPACE_PCM 6\nvoid fpga_spi_capture_chunk(uint16_t,uint8_t *,bool);\n"
        stubs["FreeRTOS.h"]="#pragma once\n"
        stubs["mm.h"]="#pragma once\n#include <stdlib.h>\n#define MM_FLAG_HEAP_WRAM_0 1\n#define MM_FLAG_ALIGN_CACHE 2\nstatic inline void *kmalloc(size_t n,unsigned f){(void)f;return malloc(n);}\nstatic inline void kfree(void *p){free(p);}\n"
        stubs["task.h"]="#pragma once\nvoid vTaskDelay(unsigned);\n"
        for name,body in stubs.items():
            p=root/name;p.parent.mkdir(parents=True,exist_ok=True);p.write_text(body)
        h=root/"harness.c";h.write_text(HARNESS)
        out=root/"a7"
        subprocess.run(["cc","-std=gnu11","-Wall","-Wextra","-Werror","-O2",
            '-DA2XBUS_PUBLISH_IP="192.168.7.74"',"-I",str(root),"-I",str(FW),str(h),"-o",str(out)],check=True)
        subprocess.run([str(out)],check=True)

if __name__=="__main__":run()
