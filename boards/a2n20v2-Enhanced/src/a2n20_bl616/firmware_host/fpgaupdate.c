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
#include <strings.h>
#include "ff.h"
#include "bflb_flash.h"
#include "disk.h"
#include "osd_console.h"
#include "fwupdate.h"
#include "fpgaupdate.h"
#include "gowin_fs_decode.h"
#include "gowin_binx.h"

#define FPU_STAGE_ADDR 0x200000u
#define FPU_STAGE_END  0x3ff000u
#define FPU_MIN_SIZE   (256u * 1024u)
#define FPU_CHUNK      4096u
#define FPU_CAPACITY   (FPU_STAGE_END-FPU_STAGE_ADDR)
/* Allow 8 ASCII bits per byte plus generous line/comment overhead. */
#define FPU_FS_MAX     (24u*1024u*1024u)

static volatile fpu_state_t s_state=FPU_IDLE;
static char s_path[132],s_msg[80];
static uint32_t s_size,s_off,s_crc,s_file_crc;
static uint32_t s_source_size,s_source_off,s_fill;
static bool s_ascii,s_binx;
static gowin_fs_decoder_t s_decoder;
static bool s_dirty=true,s_file_open;
static FIL s_file;
static uint8_t s_buf[FPU_CHUNK],s_input[FPU_CHUNK];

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
    const char *ext=strrchr(path,'.');
    if(!ext || (strcasecmp(ext,".fs") && strcasecmp(ext,".bin") &&
                strcasecmp(ext,".binx"))) return false;
    s_ascii=!strcasecmp(ext,".fs");
    s_binx=!strcasecmp(ext,".binx");
    snprintf(s_path,sizeof(s_path),"0:/%s",path);
    s_size=s_off=s_source_size=s_source_off=s_fill=0u;
    memset(&s_decoder,0,sizeof(s_decoder));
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
    if(s_binx) {
        uint8_t prefix[2];
        UINT br=0;
        uint32_t metadata,payload;
        if(size<2u || f_read(&s_file,prefix,2u,&br)!=FR_OK || br!=2u ||
           !gowin_binx_layout(prefix,(uint64_t)size,FPU_MIN_SIZE,
                             FPU_CAPACITY,&metadata,&payload)) {
            fail("INVALID BINX HEADER OR PAYLOAD SIZE"); return;
        }
        /* The metadata fits in the existing read buffer. After reading it
         * the file cursor points exactly at the raw configuration payload. */
        if(metadata>sizeof(s_input) ||
           f_read(&s_file,s_input,metadata,&br)!=FR_OK || br!=metadata ||
           !gowin_binx_metadata_valid(s_input,metadata)) {
            fail("INVALID BINX METADATA"); return;
        }
        s_source_size=payload;
        osd_log("FPGA BINX: HEADER %lu B PAYLOAD %lu B",
                (unsigned long)(metadata+2u),(unsigned long)payload);
    } else {
        if(size<(s_ascii?8u*FPU_MIN_SIZE:FPU_MIN_SIZE) ||
           size>(s_ascii?FPU_FS_MAX:FPU_CAPACITY)) {
            fail("SOURCE SIZE OUT OF RANGE"); return;
        }
        s_source_size=(uint32_t)size;
    }
    s_source_off=s_off=s_fill=0u;
    s_crc=0xffffffffu;
    s_state=FPU_STAGING;
    set_msg("%s 0%% - STAGING FPGA",s_ascii?"DECODING FS":s_binx?"COPYING BINX":"COPYING BIN");
    osd_log("FPGA STAGE: %s %lu B FROM %s",s_ascii?"FS":s_binx?"BINX":"BIN",
            (unsigned long)s_source_size,disk_backend_is_usb()?"USB":"SD");
}
/* Write a complete sector or the last partial sector. Only the packed
 * binary occupies the reserved stage; never erase the settings sector. */
static bool flush_stage(void)
{
    uint32_t n=s_fill;
    if(!n) return true;
    if(s_off>=FPU_CAPACITY || n>FPU_CAPACITY-s_off) {
        fail("DECODED IMAGE LARGER THAN OTA STAGE"); return false;
    }
    if(!s_off && !valid_header(s_buf,n)) {
        fail("NOT A GW2AR-18 GOWIN BITSTREAM"); return false;
    }
    if(bflb_flash_erase(FPU_STAGE_ADDR+s_off,FPU_CHUNK)!=0 ||
       bflb_flash_write(FPU_STAGE_ADDR+s_off,s_buf,n)!=0) {
        fail("MCU STAGING FLASH ERROR"); return false;
    }
    s_crc=crc_step(s_crc,s_buf,n);
    s_off+=n;
    s_fill=0u;
    return true;
}

static void stage_chunk(void)
{
    /* One bounded FatFS read per disk poll. For FS, a 4 KiB source
     * read yields at most 512 packed bytes. Parser state survives across
     * reads (including partial bytes, comments, and CRLF boundaries). */
    uint32_t n=s_source_size-s_source_off;
    if(n>FPU_CHUNK) n=FPU_CHUNK;
    UINT br=0;
    if(disk_remount_pending() ||
       f_read(&s_file,s_input,n,&br)!=FR_OK || br!=n) {
        fail("SOURCE READ ERROR"); return;
    }
    for(unsigned i=0;i<br;++i) {
        uint8_t byte=s_input[i];
        if(s_ascii) {
            int rc=gowin_fs_feed(&s_decoder,byte,&byte);
            if(rc<0) { fail("MALFORMED FS BITSTREAM"); return; }
            if(rc==0) continue;
        }
        if(s_off+s_fill>=FPU_CAPACITY) {
            fail("DECODED IMAGE LARGER THAN OTA STAGE"); return;
        }
        s_buf[s_fill++]=byte;
        if(s_fill==FPU_CHUNK && !flush_stage()) return;
    }
    s_source_off+=br;
    set_msg("%s %lu%% - %lu B PACKED",s_ascii?"DECODING FS":s_binx?"COPYING BINX":"COPYING BIN",
            (unsigned long)(((uint64_t)s_source_off*100u)/s_source_size),
            (unsigned long)(s_off+s_fill));
    if(s_source_off==s_source_size) {
        if(s_ascii && gowin_fs_finish(&s_decoder)<0) {
            fail("TRUNCATED FS BYTE OR COMMENT"); return;
        }
        if(s_off+s_fill<FPU_MIN_SIZE) {
            fail("DECODED IMAGE TOO SMALL"); return;
        }
        if(!flush_stage()) return;
        FRESULT fr=f_close(&s_file);
        s_file_open=false;
        if(fr!=FR_OK) { fail("SOURCE CLOSE ERROR"); return; }
        s_size=s_off;
        s_file_crc=~s_crc;
        s_crc=0xffffffffu;
        s_off=0u;
        s_state=FPU_VERIFYING;
        osd_log("FPGA: PACKED %lu B CRC %08lX",(unsigned long)s_size,
                (unsigned long)s_file_crc);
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
