// EDU: EDUCATIONAL READING COPY - NOT A BUILD TARGET
// EDU: Baseline: 83b407a5c2a4d93fc513930e039e699ea4886719
// EDU: Original path: boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/fpgaupdate.c
// EDU: Original blob: 0e6b1a6364d1ff8e7e26d4b7feeeb23e5e044cc5
// EDU: Remove only EDU-marked lines to recover the original fetched source.
// EDU: Two-phase FPGA update is more reliable than reading the image from SD after reconfiguration begins:
// EDU: SD is behind the FPGA being erased. Stage input in MCU flash [0x200000,0x3FF000), capacity 2,093,056
// EDU: bytes. Accept supported .fs textual, .binx container, and raw .bin formats by validating/decoding
// EDU: the image, not copying 7 MB text blindly. Verify staged CRC, then program the separate FPGA
// EDU: configuration flash through JTAG, read back and compare before reload. Share OTA staging with MCU
// EDU: updater, never erase stage1, application or settings while installing gateware. On success publish
// EDU: receipt and use the tested MCU warm restart to restore services. This differs from upstream's live
// EDU: in-place service replay. Power interruption during erase/program can still require PC recovery; do
// EDU: not promise transactional rollback across power loss.
// EDU: Original code and notices follow.
/* M7 A3: stage SD/USB FPGA image, program external config flash, reload,
 * then restart the MCU through its proven warm entry. SD is behind FPGA:
 * after SRAM erase all bytes must come from the verified MCU OTA stage.
 * No MCU application or settings flash erase occurs during FPGA install.
 */
#include <stdint.h>
#include <stdbool.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <strings.h>
#include "ff.h"
#include "bflb_flash.h"
#include "bflb_irq.h"
#include "bflb_mtimer.h"
#include "usb_osal.h"
#include "fpga_spi.h"
#include "fpga_jtag.h"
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
#define FPU_PAGE       256u
#define FPU_BLOCK      65536u
#define FPU_IDCODE     0x0000081Bu
#define FPU_RECEIPT_OK 0xFAu
#define FPU_RECEIPT_ABORT 0xFBu

static volatile fpu_state_t s_state=FPU_IDLE;
static char s_path[132],s_msg[80];
static uint32_t s_size,s_off,s_crc,s_file_crc;
static uint32_t s_source_size,s_source_off,s_fill;
static bool s_ascii,s_binx;
static gowin_fs_decoder_t s_decoder;
static bool s_dirty=true,s_file_open;
static FIL s_file;
static uint8_t s_buf[FPU_CHUNK],s_input[FPU_CHUNK];
static uint8_t s_page_tx[4u+FPU_PAGE],s_page_back[FPU_PAGE];

// EDU: Update bounded status text for the on-screen installer.
static void set_msg(const char *fmt,...)
{
    va_list ap;
    va_start(ap,fmt);
    vsnprintf(s_msg,sizeof(s_msg),fmt,ap);
    va_end(ap);
    s_dirty=true;
}
// EDU: Move to failure state and keep the actionable error rather than treating partial programming as
// EDU: success.
static void fail(const char *why)
{
    if(s_file_open) { f_close(&s_file); s_file_open=false; }
    s_state=FPU_ERROR;
    set_msg("%s",why);
    osd_log("FPGA STAGE: %s",why);
}
// EDU: Compute running CRC32 across streamed chunks.
static uint32_t crc_step(uint32_t c,const uint8_t *p,unsigned n)
{
    while(n--) {
        c^=*p++;
        for(unsigned i=0;i<8u;++i)
            c=(c>>1)^(0xedb88320u & (0u-(c&1u)));
    }
    return c;
}
// EDU: Reject incompatible file content before touching configuration flash.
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

// EDU: Expose shared staging ownership to prevent overlapping MCU/FPGA update operations.
bool fpgaupdate_owns_stage(void)
{
    fpu_state_t state=s_state;
    return state==FPU_CHECKING || state==FPU_STAGING ||
           state==FPU_VERIFYING || state==FPU_READY ||
           state==FPU_INSTALL_REQ;
}
// EDU: Start file validation/staging, not destructive programming.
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
// EDU: Request install only after preparation and explicit confirmation.
void fpgaupdate_commit(void)
{
    if(s_state==FPU_READY) {
        set_msg("PREPARING FPGA INSTALL...");
        s_state=FPU_INSTALL_REQ;
    }
}
// EDU: Release a non-installing update's staged operation safely.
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
// EDU: Inspect format and determine how the candidate must be decoded.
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
// EDU: Write accumulated decoded bytes into the bounded MCU flash staging area.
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

// EDU: Read/parse a chunk incrementally and accumulate CRC without a full image in RAM.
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
// EDU: Read back staged data and update verification CRC; all bytes must exist before FPGA access is
// EDU: disrupted.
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
        osd_log("FPGA: READY FOR INSTALL - RUNNING CORE UNCHANGED");
        s_state=FPU_READY;
    }
}
/* ---- external W25Q64 flash via the existing Gowin JTAG bridge ---- */
// EDU: Read status from the target configuration flash through the JTAG bridge.
static uint8_t w25_status(void)
{
    uint8_t tx[2]={0x05u,0},rx[2]={0,0xff};
    fpga_jtag_spi_xfer(tx,rx,2u);
    return rx[1];
}

/* Timer-based bounded polls. IRQs and the RTOS are stopped during this
 * terminal phase: do not use usb_osal_msleep or normal SPI locks here. */
// EDU: Wait for flash WIP to clear with a deadline.
static bool w25_wait(uint32_t timeout_ms)
{
    uint64_t deadline=bflb_mtimer_get_time_ms()+timeout_ms;
    do {
        if(!(w25_status()&1u)) return true;
        bflb_mtimer_delay_ms(1);
    } while(bflb_mtimer_get_time_ms()<deadline);
    return false;
}

// EDU: Enable the flash's next program/erase operation explicitly.
static bool w25_write_enable(void)
{
    if(!w25_wait(3000u)) return false;
    uint8_t tx=0x06u;
    fpga_jtag_spi_xfer(&tx,NULL,1u);
    uint8_t status=w25_status();
    return (status&3u)==2u; /* WEL set, BUSY clear */
}

// EDU: Identify/validate target flash before destructive operations.
static bool w25_probe(void)
{
    uint8_t tx[4]={0x9fu,0,0,0},rx[4]={0xff,0xff,0xff,0xff};
    fpga_jtag_spi_xfer(tx,rx,4u);
    /* Conservative supported target: Winbond 64 Mbit config flash.
     * Never issue an erase to an unknown device or all-FF response. */
    return rx[1]==0xefu && (rx[2]==0x40u || rx[2]==0x60u || rx[2]==0x70u) &&
           rx[3]==0x17u && w25_wait(3000u);
}

// EDU: Erase a target block using the device command protocol and bounded completion wait.
static bool w25_erase_block(uint32_t addr)
{
    if(!w25_write_enable()) return false;
    uint8_t tx[4]={0xd8u,(uint8_t)(addr>>16),(uint8_t)(addr>>8),(uint8_t)addr};
    fpga_jtag_spi_xfer(tx,NULL,4u);
    return w25_wait(5000u);
}

// EDU: Program a page-sized range, respecting flash page boundary and write-enable sequencing.
static bool w25_page(uint32_t addr,const uint8_t *p,uint32_t n)
{
    if(!n || n>FPU_PAGE || (addr&(FPU_PAGE-1u))+n>FPU_PAGE) return false;
    s_page_tx[0]=0x02u;
    s_page_tx[1]=(uint8_t)(addr>>16);
    s_page_tx[2]=(uint8_t)(addr>>8);
    s_page_tx[3]=(uint8_t)addr;
    memcpy(s_page_tx+4,p,n);
    for(unsigned retry=0;retry<2u;++retry) {
        if(!w25_write_enable()) return false;
        fpga_jtag_spi_xfer(s_page_tx,NULL,4u+n);
        if(!w25_wait(1000u)) return false;
        fpga_jtag_flash_read(addr,s_page_back,n);
        if(!memcmp(p,s_page_back,n)) return true;
    }
    return false;
}

/* Re-erase/retry a complete block if a page fails. Only publish CRC when
 * the entire block's independent flash readback matches the stage. The
 * final partial block is erased in full; the unused tail stays erased. */
// EDU: Stream staged bytes to target flash using bounded chunks and verify readback; fail on a mismatching
// EDU: word or CRC.
static bool program_block(uint32_t start,uint32_t end,uint32_t *crc)
{
    for(unsigned attempt=0;attempt<2u;++attempt) {
        if(!w25_erase_block(start)) continue;
        uint32_t next_crc=*crc;
        bool ok=true;
        for(uint32_t a=start;ok && a<end;) {
            uint32_t n=end-a;
            if(n>FPU_CHUNK) n=FPU_CHUNK;
            if(bflb_flash_read(FPU_STAGE_ADDR+a,s_buf,n)!=0) {
                ok=false; break;
            }
            for(uint32_t i=0;i<n;) {
                uint32_t k=n-i;
                if(k>FPU_PAGE) k=FPU_PAGE;
                if(!w25_page(a+i,s_buf+i,k)) { ok=false; break; }
                next_crc=crc_step(next_crc,s_page_back,k);
                i+=k;
            }
            a+=n;
        }
        if(ok) { *crc=next_crc; return true; }
    }
    return false;
}

/* Stage has already been verified once. Recheck it immediately before
 * irrevocable fabric/flash changes, while the old FPGA is still running. */
// EDU: Recheck staged data before starting destructive install.
static bool staged_image_ok(void)
{
    if(s_size<FPU_MIN_SIZE || s_size>FPU_CAPACITY) return false;
    uint32_t crc=0xffffffffu;
    for(uint32_t a=0;a<s_size;) {
        uint32_t n=s_size-a;
        if(n>FPU_CHUNK) n=FPU_CHUNK;
        if(bflb_flash_read(FPU_STAGE_ADDR+a,s_buf,n)!=0 ||
           (!a && !valid_header(s_buf,n))) return false;
        crc=crc_step(crc,s_buf,n);
        a+=n;
    }
    return ~crc==s_file_crc;
}

/* Only after reconfiguration: the FPGA reset erased all old scratch
 * registers. Publish stage last, and confirm the complete receipt. */
// EDU: Recognize a valid result receipt rather than trusting a stale scratch byte.
static bool receipt_matches_raw(uint8_t code)
{
    return fpga_spi_reg_read_raw(0x07)==code &&
           fpga_spi_reg_read_raw(0x0c)==0xa2u &&
           fpga_spi_reg_read_raw(0x0d)==0x46u &&
           fpga_spi_reg_read_raw(0x0e)==0x50u &&
           fpga_spi_reg_read_raw(0x0f)==0x47u;
}

// EDU: Record outcome in the designated scratch channel for the next running firmware.
static void publish_receipt(uint8_t code)
{
    for(unsigned attempt=0;attempt<5u;++attempt) {
        fpga_spi_reg_write_raw(0x0c,0xa2u);
        fpga_spi_reg_write_raw(0x0d,0x46u);
        fpga_spi_reg_write_raw(0x0e,0x50u);
        fpga_spi_reg_write_raw(0x0f,0x47u);
        fpga_spi_reg_write_raw(0x07,code);
        if(receipt_matches_raw(code)) return;
        bflb_mtimer_delay_ms(10);
    }
}

/* Startup consumes this before normal boot diagnostics overwrite scratch. */
// EDU: Consume the receipt after startup so the menu can display a meaningful outcome.
fpu_boot_result_t fpgaupdate_consume_boot_receipt(void)
{
    uint8_t code=fpga_spi_reg_read(0x07);
    if(code!=FPU_RECEIPT_OK && code!=FPU_RECEIPT_ABORT) return FPU_BOOT_NONE;
    if(fpga_spi_reg_read(0x0c)!=0xa2u ||
       fpga_spi_reg_read(0x0d)!=0x46u ||
       fpga_spi_reg_read(0x0e)!=0x50u ||
       fpga_spi_reg_read(0x0f)!=0x47u) return FPU_BOOT_NONE;
    fpga_spi_reg_write(0x07,0);
    return code==FPU_RECEIPT_OK?FPU_BOOT_SUCCESS:FPU_BOOT_ABORTED;
}

/* No tasks may touch the old FPGA after this point. Reload, wait for
 * A2FP identity/configuration/SDRAM, leave a receipt and jump into the
 * unchanged MCU image. Startup replays all slots, mounts and peripherals. */
// EDU: Reload new configuration, reassert MCU presence and enter the proven warm restart path.
static void reload_and_restart(uint8_t code)
{
    fpga_jtag_reload();
    if(fpga_spi_wait_ready_raw(12000u)) {
        /* Let the new core know an MCU is present before the standalone
         * fallback can boot the Apple with the default slot map. Main
         * repeats this during normal startup. */
        fpga_spi_reg_write_raw(0x30u,1u);
        publish_receipt(code);
    }
    /* A timeout must NOT claim success. Startup also waits for FPGA ready. */
    fwupdate_restart_app();
    for(;;) { }
}

// EDU: Run the critical JTAG erase/program/readback sequence from verified staging. Never continue on
// EDU: failure.
static void install(void)
{
    if(!staged_image_ok()) { fail("STAGED CRC RECHECK FAILED"); return; }
    fpga_jtag_init_pins();
    if(fpga_jtag_idcode()!=FPU_IDCODE) {
        fail("JTAG DEVICE ID MISMATCH - NO ERASE"); return;
    }
    if(!disk_prepare_fpga_update()) {
        fail("STORAGE BUSY OR SYNC FAILED - NO ERASE"); return;
    }
    osd_log("FPGA: INSTALLING FROM MCU STAGE - HDMI WILL GO DARK");
    usb_osal_msleep(500);
    fwupdate_prepare_usb_restart();
    fpga_spi_lock_for_restart();
    (void)bflb_irq_save();
    /* From here onward the scheduler cannot run. JTAG and MCU flash read
     * use polling only. No FatFS, menu, audio, USB or normal FPGA SPI calls.
     * Abort before external erase can reload the original core. */
    if(!fpga_jtag_flash_enter() || !w25_probe())
        reload_and_restart(FPU_RECEIPT_ABORT);

    uint32_t crc=0xffffffffu;
    bool ok=true;
    for(uint32_t a=0;ok && a<s_size;a+=FPU_BLOCK) {
        uint32_t end=a+FPU_BLOCK;
        if(end>s_size) end=s_size;
        ok=program_block(a,end,&crc);
    }
    if(ok && ~crc==s_file_crc)
        reload_and_restart(FPU_RECEIPT_OK);

    /* External config flash may be incomplete. Do not try to boot it,
     * and do not generate a false success receipt. PC JTAG recovery only.
     * The BL616 Stage1, application and settings sectors are untouched. */
    for(;;) { }
}

// EDU: Progress the preparation state machine and invoke install only when explicitly committed.
void fpgaupdate_poll(void)
{
    switch(s_state) {
    case FPU_CHECKING: check_file(); break;
    case FPU_STAGING: stage_chunk(); break;
    case FPU_VERIFYING: verify_chunk(); break;
    case FPU_INSTALL_REQ: install(); break;
    default: break;
    }
}
