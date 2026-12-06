/* M7 A2: safe SD/USB FPGA image staging, before live reload.
 * SD is behind the FPGA; never read FatFS after erasing fabric.
 * Reuse the existing MCU OTA staging area, never Stage1, application,
 * or the final settings sector. FPGA erase/program is intentionally
 * disabled at this validation checkpoint.
 */
#include <stdint.h>
#include <stdbool.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include "ff.h"
#include "bflb_flash.h"
#include "disk.h"
#include "osd_console.h"
#include "fwupdate.h"
#include "fpgaupdate.h"

#define FPU_STAGE_ADDR 0x200000u
#define FPU_STAGE_END  0x3ff000u
#define FPU_MIN_SIZE   (256u * 1024u)
#define FPU_CHUNK      4096u

static volatile fpu_state_t s_state=FPU_IDLE;
static char s_path[132],s_msg[80];
static uint32_t s_size,s_off,s_crc,s_file_crc;
static bool s_dirty=true,s_file_open;
static FIL s_file;
static uint8_t s_buf[FPU_CHUNK];

static void set_msg(const char *fmt,...)
{
    va_list ap;
    va_start(ap,fmt);
    vsnprintf(s_msg,sizeof(s_msg),fmt,ap);
    va_end(ap);
    s_dirty=true;
}
static void fail(const char *why)
{
    if(s_file_open) { f_close(&s_file); s_file_open=false; }
    s_state=FPU_ERROR;
    set_msg("%s",why);
    osd_log("FPGA STAGE: %s",why);
}
static uint32_t crc_step(uint32_t c,const uint8_t *p,unsigned n)
{
    while(n--) {
        c^=*p++;
        for(unsigned i=0;i<8u;++i)
            c=(c>>1)^(0xedb88320u & (0u-(c&1u)));
    }
    return c;
}
static bool valid_header(const uint8_t *h,unsigned n)
{
    if(n<64u || !memcmp(h,"BFNP",4)) return false;
    for(unsigned i=0;i+10u<=64u;++i) {
        if(h[i]!=0xa5u || h[i+1]!=0xc3u) continue;
        uint32_t id=((uint32_t)h[i+6]<<24)|((uint32_t)h[i+7]<<16)|
                    ((uint32_t)h[i+8]<<8)|h[i+9];
        return id==0x0000081bu;
    }
    return false;
}

bool fpgaupdate_owns_stage(void)
{
    fpu_state_t state=s_state;
    return state==FPU_CHECKING || state==FPU_STAGING ||
           state==FPU_VERIFYING || state==FPU_READY ||
           state==FPU_INSTALL_REQ;
}
bool fpgaupdate_request(const char *path)
{
    fwu_state_t fwu=fwupdate_state();
    if(fwu!=FWU_IDLE && fwu!=FWU_ERROR) return false;
    if(fpgaupdate_owns_stage() || !path || !*path ||
       strlen(path)+4u>sizeof(s_path)) return false;
    snprintf(s_path,sizeof(s_path),"0:/%s",path);
    s_size=s_off=0u;
    s_crc=0xffffffffu;
    set_msg("CHECKING FPGA IMAGE...");
    s_state=FPU_CHECKING;
    return true;
}
void fpgaupdate_commit(void)
{
    /* No destructive command in A2. A future live-install phase must
     * coordinate all FPGA users before touching configuration flash. */
    if(s_state==FPU_READY) set_msg("STAGED OK - LIVE INSTALL NOT ENABLED");
}
void fpgaupdate_cancel(void)
{
    if(s_state==FPU_READY || s_state==FPU_ERROR) {
        s_state=FPU_IDLE;
        set_msg("");
    }
}
fpu_state_t fpgaupdate_state(void){ return s_state; }
const char *fpgaupdate_message(void){ return s_msg; }
bool fpgaupdate_dirty(void)
{
    static fpu_state_t last=FPU_IDLE;
    bool d=s_dirty || s_state!=last;
    s_dirty=false;
    last=s_state;
    return d;
}
static void check_file(void)
{
    uint32_t app=fwupdate_app_base();
    if(app!=0u && app!=0x40000u) { fail("UNKNOWN MCU FLASH LAYOUT"); return; }
    if(disk_remount_pending()) { fail("STORAGE REMOUNT PENDING"); return; }
    if(f_open(&s_file,s_path,FA_READ)!=FR_OK) { fail("CANNOT OPEN FILE"); return; }
    s_file_open=true;
    FSIZE_t size=f_size(&s_file);
    if(size<FPU_MIN_SIZE || size>FPU_STAGE_END-FPU_STAGE_ADDR) {
        fail("IMAGE TOO SMALL OR LARGER THAN OTA STAGE"); return;
    }
    s_size=(uint32_t)size;
    s_off=0u;
    s_crc=0xffffffffu;
    s_state=FPU_STAGING;
    set_msg("STAGING 0/%lu B",(unsigned long)s_size);
    osd_log("FPGA STAGE: %lu B FROM %s",(unsigned long)s_size,
            disk_backend_is_usb()?"USB":"SD");
}
static void stage_chunk(void)
{
    uint32_t n=s_size-s_off;
    if(n>FPU_CHUNK) n=FPU_CHUNK;
    UINT br=0;
    if(disk_remount_pending() || f_read(&s_file,s_buf,n,&br)!=FR_OK || br!=n) {
        fail("SOURCE READ ERROR"); return;
    }
    if(!s_off && !valid_header(s_buf,n)) {
        fail("NOT A GW2AR-18 GOWIN .BIN"); return;
    }
    /* s_off is sector-aligned except after the final chunk. The stage
     * capacity is an exact multiple of 4 KiB, excluding settings. */
    if(bflb_flash_erase(FPU_STAGE_ADDR+s_off,FPU_CHUNK)!=0 ||
       bflb_flash_write(FPU_STAGE_ADDR+s_off,s_buf,n)!=0) {
        fail("MCU STAGING FLASH ERROR"); return;
    }
    s_crc=crc_step(s_crc,s_buf,n);
    s_off+=n;
    set_msg("STAGING %lu/%lu B (%lu%%)",(unsigned long)s_off,
        (unsigned long)s_size,(unsigned long)((s_off*100u)/s_size));
    if(s_off==s_size) {
        FRESULT fr=f_close(&s_file);
        s_file_open=false;
        if(fr!=FR_OK) { fail("SOURCE CLOSE ERROR"); return; }
        s_file_crc=~s_crc;
        s_crc=0xffffffffu;
        s_off=0;
        s_state=FPU_VERIFYING;
        set_msg("VERIFYING STAGED IMAGE...");
    }
}
static void verify_chunk(void)
{
    uint32_t n=s_size-s_off;
    if(n>FPU_CHUNK) n=FPU_CHUNK;
    if(bflb_flash_read(FPU_STAGE_ADDR+s_off,s_buf,n)!=0) {
        fail("STAGING READBACK ERROR"); return;
    }
    s_crc=crc_step(s_crc,s_buf,n);
    s_off+=n;
    set_msg("VERIFYING %lu/%lu B (%lu%%)",(unsigned long)s_off,
        (unsigned long)s_size,(unsigned long)((s_off*100u)/s_size));
    if(s_off==s_size) {
        if(~s_crc!=s_file_crc) { fail("STAGING CRC MISMATCH"); return; }
        set_msg("STAGED %lu B CRC %08lX OK",(unsigned long)s_size,
                (unsigned long)s_file_crc);
        osd_log("FPGA: %s",s_msg);
        osd_log("FPGA: STAGE ONLY - RUNNING CORE UNCHANGED");
        s_state=FPU_READY;
    }
}
void fpgaupdate_poll(void)
{
    switch(s_state) {
    case FPU_CHECKING: check_file(); break;
    case FPU_STAGING: stage_chunk(); break;
    case FPU_VERIFYING: verify_chunk(); break;
    default: break;
    }
}
