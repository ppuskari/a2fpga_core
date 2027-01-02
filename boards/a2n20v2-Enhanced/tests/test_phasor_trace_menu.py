"""Compile the actual MCU trace arm/export functions against SPI/storage mocks."""
from pathlib import Path
import subprocess
import tempfile

menu = (Path(__file__).resolve().parents[1]
        / "src/a2n20_bl616/firmware_host/menu.c").read_text()
start = menu.index("#define MB_TRACE_ADDR")
end = menu.index("static void rt_diag_build(void)", start)
source = menu[start:end]
harness = r'''
#include <stdint.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include <assert.h>
#define FPGA_SPACE_LOCAL 0
#define FSOP_TRACE_OPEN 1
#define FSOP_TRACE_WRITE 2
#define FSOP_TRACE_CLOSE 3
#define FR_OK 0
typedef struct { int op; char name[20]; void *buf; unsigned len,out; } fs_req_t;
static uint8_t header[8], exported[8+1024*8];
static unsigned index, pos, arm_count, width, nrecords;
static bool instrument_bank_busy(void){return false;}
static bool disk_remount_pending(void){return false;}
static void screen_refresh(void){}
static void set_status(const char *s){(void)s;}
static void fpga_spi_xfer_read(uint8_t space, uint32_t addr, uint8_t *p, uint16_t n){
    assert(space==0);
    if(addr==0x800420 && n==8) memcpy(p,header,8);
    else {
        assert(addr==0x800430 && n==width && index<nrecords);
        for(unsigned j=0;j<n;j++) p[j]=(uint8_t)(index*width+j);
    }
}
static void fpga_spi_xfer_write(uint8_t space,uint32_t addr,const uint8_t *p,uint16_t n){
    assert(space==0);
    if(addr==0x800424 && n==1){
        if(*p==0x5a) header[4]&=~1;
        else {arm_count++; header[4]|=1;}
    } else {
        assert(addr==0x800428 && n==2);
        index=p[0]|((unsigned)p[1]<<8);
    }
}
static int disk_fs_request(fs_req_t *r){
    if(r->op==FSOP_TRACE_OPEN){strcpy(r->name,"MBTRACE00.BIN"); pos=0;}
    else if(r->op==FSOP_TRACE_WRITE){
        assert(pos+r->len<=sizeof exported);
        memcpy(exported+pos,r->buf,r->len);
        pos+=r->len; r->out=r->len;
    } else assert(r->op==FSOP_TRACE_CLOSE);
    return FR_OK;
}
'''
tail = r'''
static void run(const char *magic,unsigned len,unsigned count,unsigned tick_code){
    memcpy(header,magic,4);
    header[4]=0x11; header[5]=count&255; header[6]=count>>8; header[7]=tick_code;
    width=len; nrecords=count; arm_count=0;
    if(len==4){
        mb_trace_arm_raw(0); assert(!arm_count);
        mb_trace_arm_slot(0); assert(arm_count==1);
    }else{
        mb_trace_arm_slot(0); assert(!arm_count);
        mb_trace_arm_raw(0); assert(arm_count==1);
    }
    mb_trace_export(0);
    assert(pos==8+count*len && !(header[4]&1) && !memcmp(exported,header,8));
    for(unsigned j=0;j<count*len;j++)assert(exported[8+j]==(uint8_t)j);
}
int main(void){
    run("PST1",4,512,2);
    run("PST1",4,256,16);
    run("PST1",4,256,0x88);
    unsigned saved_pos=pos;
    header[5]=1; header[6]=1; nrecords=0; // malformed 257-record header
    mb_trace_export(0); assert(pos==saved_pos); // must not open/read storage
    run("MBT2",8,1024,2);
    run("PST1",4,17,2); // partial final 16-record batch
    puts("PASS MCU PST1/MBT2 arm compatibility, freeze, exact export width and length");
}
'''
with tempfile.TemporaryDirectory() as td:
    p = Path(td)
    (p / "test.c").write_text(harness + source + tail)
    subprocess.run(["cc", "-std=c11", "-Wall", "-Wextra", "-Wno-unused-function",
                    "-o", str(p/"test"), str(p/"test.c")], check=True)
    subprocess.run([str(p/"test")], check=True)
