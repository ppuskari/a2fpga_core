/* M2 MCU FAT request/reply integration (real media_mailbox.c, fake SPI7).
 * Regression gate: M1 commands remain intact, MCU path validation, per-client
 * FatFS cursor, .MOD filter, M2 reply framing, start-at-selected-file action.
 */
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <stdarg.h>
#include <stdlib.h>
#include "fpga_spi.h"
#include "disk.h"
#include "mcu_mod_audio.h"
#include "mcu_mod_now_playing.h"
#include "osd_console.h"
#include "FreeRTOS.h"
#include "task.h"

static uint8_t upload[256],response[256];
static unsigned upload_head,upload_count,response_count;
static uint8_t fake_cmd,fake_seq,fake_ack,fake_result;
static bool pending;
#ifdef A2_SMM_ENABLED
#include "sdram_manager.h"
static uint32_t fake_transfer_size;
static uint16_t fake_overflows;
static uint8_t fake_sdram[SMM_CAPACITY];
#endif
static bool fake_hw=true,fake_usb;
#ifdef A2_NTP_DIRECT
static uint8_t direct_song[70001];
static bool direct_open,direct_short,direct_bad_magic,direct_close_fail;
static unsigned direct_pos,reference_reads;
static uint8_t fake_doc_ram[65536], fake_req_mode=3, fake_active_mode=3;
static bool corrupt_doc_read;
static unsigned transient_src_reads;
static unsigned transient_doc_reads,doc_write_frames;
uint8_t fpga_spi_reg_read(uint8_t reg){
    return reg==0x6fu?(0xa0u|fake_req_mode):reg==0x6bu?(0xd0u|fake_active_mode):0;
}
#endif
static bool media_dir_open;
static unsigned stress_mode;
static unsigned fs_cursor,open_calls,close_calls,play_calls,juke_calls,stop_calls;
static char last_open[128],last_play[128],last_juke[128];
static bool now_playing_active=true, now_snapshot_valid=true;
static char now_playing_path[128]="MUSIC/CLASSICS/CHEER.MOD";
bool mod_now_playing_snapshot(mod_now_playing_t *out)
{
    if(!now_snapshot_valid)return false;
    memset(out,0,sizeof(*out));
    out->active=now_playing_active;
    if(now_playing_active)
        snprintf(out->path,sizeof out->path,"%s",now_playing_path);
    return true;
}
#define CHECK(v) do{ if(!(v)){fprintf(stderr,"FAIL M2 line %d: %s\n",__LINE__,#v);exit(1);} }while(0)
/* The M2 Apple browser MUST NOT consume dynamic heap per 506-folder
 * catalog entry. Starting the jukebox simultaneously allocates ~506 paths
 * in its own MOD task, otherwise triggering the BL616 fatal malloc hook. */
static unsigned m2_dynamic_allocations;
void *pvPortMalloc(size_t n) {m2_dynamic_allocations++;return malloc(n);}
void vPortFree(void *p) {free(p);}
void vTaskDelay(uint32_t ticks) {(void)ticks;}
void vTaskSuspendAll(void) {}
int xTaskResumeAll(void) {return 1;}
uint64_t bflb_mtimer_get_time_ms(void){static uint64_t ms;return ++ms;}
void osd_log(const char *fmt,...) {(void)fmt;}
static mod_pcm_status_t fake_mod_status=MOD_PCM_PLAYING;
mod_pcm_status_t mod_audio_status(void) {return fake_mod_status;}
static uint32_t fake_spi_hz=20000000u;
static bool fake_spi_reject;
uint32_t fpga_spi_clock_hz(void){return fake_spi_hz;}
bool fpga_spi_set_clock_hz(uint32_t hz){
    if(fake_spi_reject)return false;
    fake_spi_hz=hz;return true;
}
unsigned mod_audio_jukebox_last_track(void) {return 3u;}
unsigned mod_audio_jukebox_count(void) {return 41u;}
bool mod_audio_replay_last(void) {return true;}
void mod_audio_request_stop(void) {stop_calls++;}
void mod_audio_jukebox_from_last(bool recursive) {(void)recursive;}
bool mod_audio_next(void) {return true;}
bool mod_audio_previous(void) {return true;}
void mod_audio_set_play_once(bool once) {(void)once;}
bool mod_audio_jukebox_resume(void) {return true;}
bool mod_audio_choose(const char *path) {
    play_calls++;snprintf(last_play,sizeof last_play,"%s",path);return true;
}
bool mod_audio_jukebox_start_from_file(const char *path) {
    juke_calls++;snprintf(last_juke,sizeof last_juke,"%s",path);return true;
}
bool disk_backend_is_usb(void) {return fake_usb;}
void disk_fs_diag_poll(void) {}
int disk_fs_request(fs_req_t *r)
{
    r->out=0;
    switch(r->op) {
#ifdef A2_NTP_DIRECT
    case FSOP_NTP_OPEN:
        if(direct_open||(strcmp(r->path,"NTP/TEST.NTP") && strcmp(r->path,"NTP/TEST#D50008"))||fake_usb)return -1;
        direct_open=true;direct_pos=0;r->size=sizeof direct_song;return 0;
    case FSOP_NTP_READ:
        CHECK(direct_open && r->len<=1024u && direct_pos+r->len<=sizeof direct_song);
        r->out=r->len-(direct_short?1u:0u);
        memcpy(r->buf,direct_song+direct_pos,r->out);
        if(direct_bad_magic && !direct_pos)((uint8_t*)r->buf)[0]^=1;
        direct_pos+=r->out;return 0;
    case FSOP_NTP_DIAG_READ_AT:
        if(direct_open || fake_usb || r->size!=sizeof direct_song ||
           !r->path || (strcmp(r->path,"NTP/TEST.NTP") && strcmp(r->path,"NTP/TEST#D50008")) ||
           !r->buf || !r->len || r->len>32u || r->offset>=sizeof direct_song ||
           r->len>sizeof direct_song-r->offset)return -1;
        memcpy(r->buf,direct_song+r->offset,r->len);
        r->out=r->len;reference_reads++;return 0;
    case FSOP_NTP_CLOSE:if(direct_close_fail)return -1;direct_open=false;return 0;
#endif
    case FSOP_MEDIA_LIST_OPEN:
        open_calls++;
        snprintf(last_open,sizeof last_open,"%s",r->path);
        if(!strcmp(r->path,"BROKEN"))return 5; /* mock FatFS FR_NO_PATH */
        media_dir_open=true;fs_cursor=0;return 0;
    case FSOP_MEDIA_LIST_CLOSE:
        close_calls++;media_dir_open=false;return 0;
    case FSOP_MEDIA_LIST_NEXT:
        if(!media_dir_open)return -1;
        if(!strcmp(last_open,"READFAIL"))return 1; /* mock FR_DISK_ERR */
        r->name[0]=0;
        if(stress_mode) {
            const unsigned total=stress_mode>=2u?506u:28u;
            if(fs_cursor<total) {
                snprintf(r->name,sizeof r->name,"TRACK%03u.MOD",
                         total-1u-fs_cursor);
                if(stress_mode==3u) {
                    /* 506 valid but unusually long MOD filenames exceed
                     * the static 24KiB pool: fail gracefully, never malloc. */
                    const size_t old_len=strlen(r->name);
                    memset(r->name+old_len-4u,'X',62u-old_len);
                    memcpy(r->name+58u,".MOD",5u);
                }
                r->attr=0;
            }
            fs_cursor++;
            return 0;
        }
        switch(fs_cursor++){
        case 0:snprintf(r->name,sizeof r->name,"ALBUM");r->attr=0x10;break;
        case 1:snprintf(r->name,sizeof r->name,"ignore.mp3");r->attr=0;break;
        case 2:snprintf(r->name,sizeof r->name,"CHEER.MOD");r->attr=0;break;
        case 3:snprintf(r->name,sizeof r->name,"3edges.mod");r->attr=0;break;
        case 4:snprintf(r->name,sizeof r->name,"MOD.alpha");r->attr=0;break;
#ifdef A2_NTP_DIRECT
        case 5:snprintf(r->name,sizeof r->name,"BETA.NTP");r->attr=0;break;
        case 6:snprintf(r->name,sizeof r->name,"alpha.ntp");r->attr=0;break;
        case 7:snprintf(r->name,sizeof r->name,"RIAD");r->attr=0;break;
        case 8:snprintf(r->name,sizeof r->name,"TEST#D50008");r->attr=0;break;
#endif
        default:break;
        }
        return 0;
    default:return -1;
    }
}
/* The real broker runs FatFS only in the disk thread. Here the test
 * advances its work explicitly, proving that the mailbox ACK is immediate
 * even while a slow SD job remains incomplete. */
static fs_req_t *fake_async_job;
static bool fake_async_done;
static int fake_async_result;
bool disk_fs_try_submit(fs_req_t *r)
{
    if(fake_async_job || !r)return false;
    fake_async_job=r;
    fake_async_done=false;
    return true;
}
bool disk_fs_try_complete(fs_req_t *r,int *result)
{
    if(fake_async_job!=r || !fake_async_done)return false;
    if(result)*result=fake_async_result;
    fake_async_job=NULL;
    fake_async_done=false;
    return true;
}
static void fake_disk_tick(void)
{
    if(fake_async_job && !fake_async_done) {
        fake_async_result=disk_fs_request(fake_async_job);
        fake_async_done=true;
    }
}
void fpga_spi_xfer_read(uint8_t space,uint32_t addr,uint8_t *dst,uint16_t len)
{
#ifdef A2_SMM_ENABLED
#ifdef A2_NTP_DIRECT
    if(space==FPGA_SPACE_SDRAM && addr>=0x40000u && addr<0x50000u){
        CHECK(len<=0x50000u-addr);memcpy(dst,fake_doc_ram+addr-0x40000u,len);
        if(corrupt_doc_read || transient_doc_reads){
            dst[0]^=1;
            if(transient_doc_reads)transient_doc_reads--;
        }
        return;
    }
#endif
    if(space==FPGA_SPACE_SDRAM){CHECK(addr>=SMM_BASE && addr<=SMM_END && len<=SMM_END-addr);memcpy(dst,fake_sdram+addr-SMM_BASE,len);
#ifdef A2_NTP_DIRECT
        if(transient_src_reads){dst[0]^=1;transient_src_reads--;}
#endif
        return;}
#endif
    CHECK(space==7);
    memset(dst,0,len);
    if(addr==0x800000u) {
        CHECK(len==31);
        dst[0]='M';dst[1]='B';dst[2]=1;
        dst[3]=1u | (pending?4u:0u);
        dst[4]=fake_cmd;
        dst[6]=(uint8_t)(256-upload_count);
        dst[7]=(uint8_t)((256-upload_count)>>8);
        dst[8]=(uint8_t)upload_count;
        dst[9]=(uint8_t)(upload_count>>8);
        dst[10]=fake_seq;dst[11]=fake_ack;dst[12]=fake_result;
#ifdef A2_SMM_ENABLED
        for(unsigned j=0;j<4;j++)dst[0x16+j]=(uint8_t)(fake_transfer_size>>(8*j));
        dst[13]=(uint8_t)fake_overflows;dst[14]=(uint8_t)(fake_overflows>>8);
#endif
        dst[29]=fake_hw?'M':0;dst[30]=fake_hw?'2':0;
        return;
    }
    CHECK(addr==0u);
    CHECK(len<=upload_count);
    for(unsigned i=0;i<len;i++)
        dst[i]=upload[(upload_head+i)%256u];
    upload_head=(upload_head+len)%256u;
    upload_count-=len;
}
void fpga_spi_xfer_write(uint8_t space,uint32_t addr,const uint8_t *src,uint16_t len)
{
#ifdef A2_SMM_ENABLED
#ifdef A2_NTP_DIRECT
    if(space==FPGA_SPACE_SDRAM && addr>=0x40000u && addr<0x50000u){
        CHECK(len<=0x50000u-addr);doc_write_frames++;memcpy(fake_doc_ram+addr-0x40000u,src,len);return;
    }
#endif
    if(space==FPGA_SPACE_SDRAM){CHECK(addr>=SMM_BASE && addr<=SMM_END && len<=SMM_END-addr);memcpy(fake_sdram+addr-SMM_BASE,src,len);return;}
#endif
    CHECK(space==7 && len==1);
    const uint8_t b=src[0];
    switch(addr) {
    case 0x800010:CHECK(b==fake_seq && pending);pending=false;fake_ack=b;break;
    case 0x800011:fake_result=b;break;
    case 0x800012:break;
    case 0x800013:upload_head=0;upload_count=0;break;
    case 0x800030:CHECK(response_count<sizeof response);response[response_count++]=b;break;
    case 0x800031:CHECK(b==0xA5);response_count=0;break;
    case 0x800020:CHECK(!pending);fake_cmd=b;fake_seq++;pending=true;break;
    case 0x800021:CHECK(upload_count<256);upload[(upload_head+upload_count)%256u]=b;upload_count++;break;
    default:fprintf(stderr,"unexpected M2 SPI write $%lX\n",(unsigned long)addr);exit(1);
    }
}
/* Compile real media code with a testable libc malloc provider (distinct
 * from the fatal FreeRTOS pvPortMalloc mock). Simulate OOM without killing
 * the host process, as the BL616's malloc-failure hook would. */
static bool m2_force_low_heap;
static size_t m2_max_alloc;
static unsigned m2_chunk_allocations;
static void *m2_test_malloc(size_t n)
{
    m2_chunk_allocations++;
    return (m2_force_low_heap || (m2_max_alloc && n>m2_max_alloc))?
        NULL:malloc(n);
}
#include "heap_diag.h"
void *heap_diag_catalog_alloc(heap_diag_catalog_t which,size_t bytes){(void)which;return m2_test_malloc(bytes);}
void heap_diag_catalog_free(heap_diag_catalog_t which,void *ptr){(void)which;free(ptr);}
void heap_diag_catalog(heap_diag_catalog_t which,unsigned bytes){(void)which;(void)bytes;}
void heap_diag_snapshot(const char *where){(void)where;}
#define malloc m2_test_malloc
/* Include real source to exercise static mb_service_once(). */
#include "media_mailbox.c"
#undef malloc

static uint8_t command(uint8_t cmd)
{
    CHECK(!pending);
    fake_seq++;
    fake_cmd=cmd;
    pending=true;
    CHECK(mb_service_once());
    CHECK(!pending);
    CHECK(fake_ack==fake_seq);
    return fake_result;
}
static void send_bytes(const char *path,bool split)
{
    for(size_t i=0;i<=strlen(path);i++) {
        CHECK(upload_count<256);
        upload[(upload_head+upload_count)%256u]=(uint8_t)path[i];
        upload_count++;
        if(split)CHECK(mb_service_once());
    }
}
static void path_cmd(const char *path,uint8_t cmd,uint8_t expected)
{
    CHECK(command(MEDIA_CMD_M2_ARM)==MEDIA_RESULT_OK);
    send_bytes(path,true);
    CHECK(command(cmd)==expected);
}
/* Exercise exactly the same 4-entry-per-pass work done by the MCU task.
 * An OPEN must ACK before any scan, and NEXT must report RETRY until ready. */
static void complete_scan(void)
{
    unsigned passes=0u;
    while(s_m2_scan_active || s_m2_fs_stage!=M2_FS_NONE) {
        CHECK(++passes<2200u);
        m2_scan_step();
        fake_disk_tick();
    }
}
/* Send the same raw 16-bit absolute index as the Apple 6502 page-seek. */
#ifdef A2_NTP_DIRECT
static uint8_t copy_request(uint32_t off,uint16_t len,uint16_t dest)
{
    CHECK(command(MEDIA_CMD_M2_ARM)==MEDIA_RESULT_OK);
    uint8_t req[7]={(uint8_t)off,(uint8_t)(off>>8),(uint8_t)(off>>16),
                    (uint8_t)len,(uint8_t)(len>>8),(uint8_t)dest,(uint8_t)(dest>>8)};
    for(unsigned i=0;i<sizeof req;i++)
        upload[(upload_head+upload_count++)%256u]=req[i];
    return command(MEDIA_CMD_NTP_COPY_BEGIN);
}
static uint8_t wave_request(uint32_t off,uint32_t len,uint8_t mode)
{
    CHECK(command(MEDIA_CMD_M2_ARM)==MEDIA_RESULT_OK);
    uint8_t req[7]={(uint8_t)off,(uint8_t)(off>>8),(uint8_t)(off>>16),
                    (uint8_t)len,(uint8_t)(len>>8),(uint8_t)(len>>16),mode};
    for(unsigned i=0;i<sizeof req;i++)
        upload[(upload_head+upload_count++)%256u]=req[i];
    return command(MEDIA_CMD_NTP_WAVE_BEGIN);
}
#endif
static uint8_t seek_catalog(unsigned offset)
{
    CHECK(command(MEDIA_CMD_M2_ARM)==MEDIA_RESULT_OK);
    CHECK(upload_count+2u<=sizeof upload);
    upload[(upload_head+upload_count++)%256u]=(uint8_t)offset;
    upload[(upload_head+upload_count++)%256u]=(uint8_t)(offset>>8);
    return command(MEDIA_CMD_M2_SEEK);
}
int main(void)
{
    CHECK(command(MEDIA_CMD_PING)==MEDIA_RESULT_PONG);
#ifdef A2_SMM_ENABLED
    CHECK(command(MEDIA_CMD_SMM_CAPS)==0x53);
    fake_transfer_size=9;
    CHECK(command(MEDIA_CMD_SMM_BEGIN)==0);
    CHECK(command(MEDIA_CMD_M2_ARM)==MEDIA_RESULT_SMM_BUSY);
    CHECK(command(MEDIA_CMD_BEGIN_TEST)==MEDIA_RESULT_SMM_BUSY);
    for(unsigned i=0;i<9;i++)upload[(upload_head+upload_count++)%256u]=(uint8_t)('1'+i);
    CHECK(mb_service_once());
    CHECK(smm_ntp_info().received==0 && s_smm_pending_len==9);
    fake_transfer_size=9;
    CHECK(command(MEDIA_CMD_SMM_CHECK)==0 && smm_ntp_info().received==9 && s_smm_pending_len==0);
    fake_transfer_size=0xcbf43926u;
    CHECK(command(MEDIA_CMD_SMM_COMMIT)==0);
    CHECK(command(MEDIA_CMD_SMM_QUERY)==0);
    CHECK(response_count==18 && response[0]==17 && response[1]==SMM_STAGE_READY);
    CHECK(!memcmp(fake_sdram,"123456789",9));
    fake_transfer_size=0;
    CHECK(command(MEDIA_CMD_SMM_READ)==0);
    CHECK(response_count==10&&response[0]==9&&!memcmp(response+1,"123456789",9));
    fake_transfer_size=8;
    CHECK(command(MEDIA_CMD_SMM_READ)==0&&response_count==2&&response[1]=='9');
    fake_transfer_size=9;
    CHECK(command(MEDIA_CMD_SMM_READ)==MEDIA_RESULT_LENGTH&&response_count==0);
    smm_region_t lease;
    CHECK(smm_ntp_acquire(&lease));
    CHECK(command(MEDIA_CMD_SMM_ABORT)==MEDIA_RESULT_SMM_BUSY);
    CHECK(smm_ntp_release(lease.handle));
    CHECK(command(MEDIA_CMD_SMM_ABORT)==0);
    fake_transfer_size=9;
    CHECK(command(MEDIA_CMD_SMM_BEGIN)==0);
    for(unsigned i=0;i<9;i++)upload[(upload_head+upload_count++)%256u]=(uint8_t)('1'+i);
    fake_overflows++;
    fake_transfer_size=0xcbf43926u;
    CHECK(command(MEDIA_CMD_SMM_COMMIT)==MEDIA_RESULT_SMM_VERIFY);
    CHECK(command(MEDIA_CMD_SMM_ABORT)==0);
    /* Fragmented host arrivals coalesce across service passes; abort and
     * EOF/checkpoint boundaries must never lose or reuse buffered bytes. */
    fake_transfer_size=257;CHECK(command(MEDIA_CMD_SMM_BEGIN)==0);
    for(unsigned i=0;i<257;i++){
        upload[(upload_head+upload_count++)%256u]=(uint8_t)i;
        CHECK(mb_service_once());
    }
    CHECK(smm_ntp_info().received==256&&s_smm_pending_len==1);
    fake_transfer_size=0x1b27ca87u;CHECK(command(MEDIA_CMD_SMM_COMMIT)==0);
    for(unsigned i=0;i<257;i++)CHECK(fake_sdram[i]==(uint8_t)i);
    CHECK(command(MEDIA_CMD_SMM_SCAN)==MEDIA_RESULT_SMM_DONE);
    CHECK(command(MEDIA_CMD_SMM_ABORT)==0);
    fake_transfer_size=9;CHECK(command(MEDIA_CMD_SMM_BEGIN)==0);
    upload[(upload_head+upload_count++)%256u]=0xA5;CHECK(mb_service_once());
    CHECK(s_smm_pending_len==1);CHECK(command(MEDIA_CMD_SMM_ABORT)==0&&s_smm_pending_len==0);
    smm_stats_t st;smm_snapshot(&st,NULL);CHECK(st.count==0);
    puts("PASS real MCU mailbox SMM commands, verified CRC, overflow rejection, legacy isolation, release");
#endif
    CHECK(command(MEDIA_CMD_M2_CAPS)==2u);
    fake_hw=false;
    CHECK(command(MEDIA_CMD_M2_CAPS)==MEDIA_RESULT_M2_OLD_FPGA);
    fake_hw=true;
    CHECK(command(MEDIA_CMD_M2_SOURCE)==0);
    CHECK(command(MEDIA_CMD_M2_NOWPLAY)==0);
    CHECK(response_count==11 && response[0]==10 && response[1]==1 &&
          !memcmp(response+2,"CHEER.MOD",9));
    now_playing_active=false;
    CHECK(command(MEDIA_CMD_M2_NOWPLAY)==0);
    CHECK(response_count==2 && response[0]==1 && response[1]==0);
    now_playing_active=true;
    now_snapshot_valid=false;
    CHECK(command(MEDIA_CMD_M2_NOWPLAY)==MEDIA_RESULT_M2_RETRY);
    now_snapshot_valid=true;
    CHECK(response_count==2 && response[0]==1 && response[1]==0);
    CHECK(command(MEDIA_CMD_M2_STATUS)==0);
    CHECK(response_count==6 && response[0]==5 && response[1]==MOD_PCM_PLAYING &&
          response[2]==3 && response[4]==41);
    path_cmd("MODS",MEDIA_CMD_M2_OPEN,MEDIA_RESULT_OK);
    CHECK(!media_dir_open && s_m2_scan_active && !s_m2_scan_opened &&
          close_calls==0 && open_calls==0);
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_M2_RETRY);
    CHECK(response_count==0); /* ARM cleared FIFO; RETRY sends no frame */
    CHECK(open_calls==0); /* all ACKs independent of SD task progress */
    for(unsigned i=0;i<8u;i++)
        CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_M2_RETRY);
    CHECK(open_calls==0);
    complete_scan();
    CHECK(s_m2_directory_open && !s_m2_scan_failed &&
          !media_dir_open && close_calls==1);
    CHECK(command(MEDIA_CMD_M2_NEXT)==0);
    CHECK(response_count==7 && response[0]==6 && response[1]==1 &&
          !memcmp(response+2,"ALBUM",5));
    CHECK(command(MEDIA_CMD_M2_NEXT)==0);
    CHECK(response_count==12 && response[0]==11 && response[1]==0 &&
          !memcmp(response+2,"3edges.mod",10));
    CHECK(command(MEDIA_CMD_M2_NEXT)==0);
    CHECK(response_count==11 && response[0]==10 && response[1]==0 &&
          !memcmp(response+2,"CHEER.MOD",9));
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_OK);
    CHECK(response_count==11 && response[0]==10 && response[1]==0 &&
          !memcmp(response+2,"MOD.alpha",9));
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_M2_EOF);
    CHECK(command(MEDIA_CMD_M2_CLOSE)==MEDIA_RESULT_OK);
    CHECK(!media_dir_open && close_calls==1);
    /* Deliberately reverse FAT order across 3 pages. The player and
     * Apple browser must both present TRACK000..TRACK027 alphabetically,
     * regardless of the page size (12), without rescanning between pages. */
    stress_mode=true;
    path_cmd("MODS",MEDIA_CMD_M2_OPEN,MEDIA_RESULT_OK);
    CHECK(open_calls==1 && close_calls==1 && s_m2_scan_active &&
          !media_dir_open && !s_m2_scan_opened);
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_M2_RETRY);
    complete_scan();
    CHECK(close_calls==2 && !media_dir_open);
    for(unsigned i=0;i<28u;i++) {
        char expected[32];
        snprintf(expected,sizeof expected,"TRACK%03u.MOD",i);
        CHECK(command(MEDIA_CMD_M2_NEXT)==0);
        CHECK(response_count==14 && response[0]==13 && response[1]==0 &&
              !memcmp(response+2,expected,12));
    }
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_M2_EOF);
    CHECK(command(MEDIA_CMD_M2_CLOSE)==MEDIA_RESULT_OK);
    CHECK(close_calls==2);
    /* 506 files are the user's real-world folder size: OPEN must ACK
     * immediately, and 127 bounded steps must build one globally sorted
     * catalog without needing a long 6502 command timeout. */
    const unsigned chunks_before_large_scan=m2_chunk_allocations;
    stress_mode=2;
    path_cmd("PROTRACKER/1",MEDIA_CMD_M2_OPEN,MEDIA_RESULT_OK);
    CHECK(open_calls==2 && close_calls==2 && s_m2_scan_active &&
          !media_dir_open && !s_m2_scan_opened);
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_M2_RETRY);
    complete_scan();
    CHECK(s_m2_catalog_count==506 && !s_m2_scan_active &&
          s_m2_directory_open && close_calls==3);
    CHECK(s_m2_chunk_count>0 && s_m2_chunk_count<20);
    CHECK(s_m2_alloc_bytes>=s_m2_name_bytes);
    CHECK(s_m2_chunk_fallbacks==0);
    CHECK(s_m2_alloc_bytes<=8u*1024u);
    CHECK(m2_chunk_allocations-chunks_before_large_scan==
          s_m2_chunk_count);
    CHECK(m2_dynamic_allocations==0); /* no fatal pvPortMalloc per file */
    /* J from Apple must be accepted with the 506-entry browser still
     * resident. It must not modify/reclaim the browser catalog. */
    path_cmd("PROTRACKER/1/TRACK250.MOD",
             MEDIA_CMD_M2_START,MEDIA_RESULT_OK);
    CHECK(juke_calls==1 &&
          !strcmp(last_juke,"PROTRACKER/1/TRACK250.MOD"));
    CHECK(s_m2_catalog_count==506 && m2_dynamic_allocations==0);
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_OK);
    CHECK(response_count==14 && response[0]==13 && response[1]==0 &&
          !memcmp(response+2,"TRACK000.MOD",12));
    for(unsigned i=1;i<506u;i++) {
        CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_OK);
        if(i==505u) {
            CHECK(response_count==14 && response[0]==13 &&
                  !memcmp(response+2,"TRACK505.MOD",12));
        }
    }
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_M2_EOF);
    /* Jump backward 41 pages in O(1), without opening or scanning FAT. */
    CHECK(seek_catalog(492u)==MEDIA_RESULT_OK);
    CHECK(open_calls==3 && close_calls==3);
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_OK);
    CHECK(response_count==14 && response[0]==13 &&
          !memcmp(response+2,"TRACK492.MOD",12));
    CHECK(seek_catalog(505u)==MEDIA_RESULT_OK);
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_OK);
    CHECK(!memcmp(response+2,"TRACK505.MOD",12));
    CHECK(seek_catalog(507u)==MEDIA_RESULT_M2_BAD_PATH);
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_M2_EOF);
    CHECK(command(MEDIA_CMD_M2_CLOSE)==MEDIA_RESULT_OK);
    CHECK(close_calls==3);
    stress_mode=0;
    path_cmd("MODS/CHEER.MOD",MEDIA_CMD_M2_PLAY,MEDIA_RESULT_OK);
    CHECK(play_calls==1 && !strcmp(last_play,"MODS/CHEER.MOD"));
    path_cmd("MODS/3edges.mod",MEDIA_CMD_M2_START,MEDIA_RESULT_OK);
    CHECK(juke_calls==2 && !strcmp(last_juke,"MODS/3edges.mod"));
    CHECK(command(MEDIA_CMD_M2_RESUME)==MEDIA_RESULT_OK);
    path_cmd("../danger",MEDIA_CMD_M2_OPEN,MEDIA_RESULT_M2_BAD_PATH);
    CHECK(open_calls==3); /* no disk requests for traversal */
    path_cmd("BROKEN",MEDIA_CMD_M2_OPEN,MEDIA_RESULT_OK);
    CHECK(open_calls==3 && s_m2_scan_active && !media_dir_open);
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_M2_RETRY);
    complete_scan();
    CHECK(open_calls==4 && s_m2_scan_failed && !media_dir_open);
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_M2_FS);
    path_cmd("READFAIL",MEDIA_CMD_M2_OPEN,MEDIA_RESULT_OK);
    CHECK(open_calls==4 && close_calls==3 && s_m2_scan_active &&
          !media_dir_open);
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_M2_RETRY);
    complete_scan();
    CHECK(open_calls==5 && close_calls==4 && !media_dir_open &&
          s_m2_scan_failed);
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_M2_FS);
    CHECK(command(MEDIA_CMD_M2_CLOSE)==MEDIA_RESULT_OK);
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_M2_NOT_OPEN);
    /* Cancel a still-scanning directory, then reopen without stale entries. */
    path_cmd("MODS",MEDIA_CMD_M2_OPEN,MEDIA_RESULT_OK);
    CHECK(s_m2_scan_active && !media_dir_open && !s_m2_scan_opened);
    /* Work has not even started; cancel must NOT close someone else's DIR. */
    CHECK(command(MEDIA_CMD_M2_CLOSE)==MEDIA_RESULT_OK);
    complete_scan();
    CHECK(!s_m2_scan_active && !media_dir_open && close_calls==4);
    path_cmd("MODS",MEDIA_CMD_M2_OPEN,MEDIA_RESULT_OK);
    m2_scan_step(); /* Queue OPEN, don't run FatFS in mailbox thread. */
    CHECK(!media_dir_open && s_m2_fs_stage==M2_FS_OPEN);
    fake_disk_tick(); /* SD thread opens its dedicated handle. */
    m2_scan_step(); /* Receive OPEN and queue NEXT. */
    CHECK(s_m2_scan_active && media_dir_open && s_m2_scan_opened);
    CHECK(command(MEDIA_CMD_M2_CLOSE)==MEDIA_RESULT_OK);
    complete_scan(); /* Drain pending NEXT, then close without blocking. */
    CHECK(!s_m2_scan_active && !media_dir_open &&
          command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_M2_NOT_OPEN);
    CHECK(close_calls==5);
    /* A new folder selection while the SD worker still owns an OPEN request
     * must never overwrite that pending request/path buffer. Drain old OPEN,
     * close its directory and begin new catalog without delaying the ACK. */
    const unsigned opens_before=open_calls,closes_before=close_calls;
    path_cmd("PROTRACKER/1",MEDIA_CMD_M2_OPEN,MEDIA_RESULT_OK);
    m2_scan_step(); /* submit open; disk thread has not serviced it */
    CHECK(open_calls==opens_before && s_m2_fs_stage==M2_FS_OPEN);
    path_cmd("MODS",MEDIA_CMD_M2_OPEN,MEDIA_RESULT_OK);
    CHECK(s_m2_abort_requested && s_m2_restart_requested);
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_M2_RETRY);
    complete_scan();
    CHECK(open_calls==opens_before+2 && close_calls==closes_before+2);
    CHECK(!strcmp(last_open,"MODS") && s_m2_directory_open &&
          s_m2_catalog_count==4);
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_OK);
    CHECK(response[1]==1 && !memcmp(response+2,"ALBUM",5));
    CHECK(command(MEDIA_CMD_M2_CLOSE)==MEDIA_RESULT_OK);
    /* 506 very long (62-character) names still work through bounded,
     * compact allocation and no per-entry FreeRTOS malloc calls. */
    stress_mode=3u;
    path_cmd("PROTRACKER/LONG-NAMES",
             MEDIA_CMD_M2_OPEN,MEDIA_RESULT_OK);
    complete_scan();
    CHECK(!s_m2_scan_failed && s_m2_directory_open &&
          s_m2_catalog_count==506 && s_m2_chunk_count<=M2_CHUNK_LIMIT);
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_OK);
    CHECK(command(MEDIA_CMD_M2_CLOSE)==MEDIA_RESULT_OK);
    /* Worst-case browser: 506 legal 62-byte filenames, 256-byte
     * allocator ceiling, while the host jukebox can independently keep
     * its own compressed filename catalog. No lossy page-local sort. */
    m2_max_alloc=256u;
    path_cmd("PROTRACKER/LONG-NAMES",
             MEDIA_CMD_M2_OPEN,MEDIA_RESULT_OK);
    complete_scan();
    CHECK(!s_m2_scan_failed && s_m2_directory_open &&
          s_m2_catalog_count==506);
    CHECK(s_m2_chunk_fallbacks>0 &&
          s_m2_chunk_count<=M2_CHUNK_LIMIT);
    CHECK(s_m2_alloc_bytes>=s_m2_name_bytes);
    CHECK(s_m2_chunk_capacity==256u);
    CHECK(seek_catalog(493u)==MEDIA_RESULT_OK);
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_OK);
    CHECK(response_count==64u && response[0]==63u);
    CHECK(command(MEDIA_CMD_M2_CLOSE)==MEDIA_RESULT_OK);
    m2_max_alloc=0u;
    /* When the underlying libc heap really IS exhausted, the Apple
     * catalog fails cleanly as a filesystem result and never calls the
     * BL616 fatal pvPortMalloc hook (USB keyboard must remain alive). */
    m2_force_low_heap=true;
    path_cmd("PROTRACKER/NO-HEAP",
             MEDIA_CMD_M2_OPEN,MEDIA_RESULT_OK);
    complete_scan();
    CHECK(s_m2_scan_failed && !s_m2_directory_open &&
          s_m2_catalog_count==0 && m2_dynamic_allocations==0);
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_M2_FS);
    CHECK(command(MEDIA_CMD_M2_CLOSE)==MEDIA_RESULT_OK);
    m2_force_low_heap=false;
    CHECK(command(MEDIA_CMD_STOP)==MEDIA_RESULT_OK && stop_calls==1);
    CHECK(command(MEDIA_CMD_PING)==MEDIA_RESULT_PONG);
    CHECK(m2_dynamic_allocations==0);
#ifdef A2_NTP_DIRECT
    for(unsigned i=0;i<sizeof direct_song;i++)direct_song[i]=(uint8_t)(i^(i>>8));
    memcpy(direct_song,"nfc!\\2\\4",6);
    direct_song[4]=2;direct_song[5]=4;
    CHECK(command(MEDIA_CMD_NTP_DIRECT_CAPS)==0x56);
    fake_transfer_size=1;
    path_cmd("NTP/TEST.NTP",MEDIA_CMD_NTP_DIRECT_START,MEDIA_RESULT_OK);
    CHECK(command(MEDIA_CMD_SMM_BEGIN)==MEDIA_RESULT_SMM_BUSY);
    CHECK(command(MEDIA_CMD_NTP_DIRECT_READ)==MEDIA_RESULT_SMM_BUSY);
    unsigned steps=0;
    uint8_t rc;
    do{rc=command(MEDIA_CMD_NTP_DIRECT_STEP);CHECK(++steps<100);}while(rc==MEDIA_RESULT_OK);
    CHECK(rc==MEDIA_RESULT_SMM_DONE && !direct_open && !ntp_direct_active());
    smm_stage_info_t info=smm_ntp_info();
    CHECK(info.received==sizeof direct_song && info.scan_verified);
    CHECK(!memcmp(fake_sdram+info.region.base-SMM_BASE,direct_song,sizeof direct_song));
    CHECK(command(MEDIA_CMD_NTP_WAVE_CAPS)==0x58u);
    CHECK(wave_request(0,0,1)==MEDIA_RESULT_LENGTH);
    CHECK(wave_request(sizeof direct_song-7,8,0)==MEDIA_RESULT_LENGTH);
    CHECK(wave_request(20,7,0)==MEDIA_RESULT_LENGTH);
    CHECK(wave_request(0,9,2)==MEDIA_RESULT_M2_BAD_PATH);
    CHECK(wave_request(0,9,1)==MEDIA_RESULT_OK);
    CHECK(command(MEDIA_CMD_NTP_WAVE_STEP)==MEDIA_RESULT_SMM_DONE);
    /* Known bytes from source; deliberately use the same snapshot and
     * re-check after changing only the fixture bytes to inject a failure. */
    uint8_t *snap=fake_sdram+info.region.base-SMM_BASE;
    CHECK(wave_request(0,9,0)==MEDIA_RESULT_OK);
    CHECK(command(MEDIA_CMD_NTP_WAVE_STEP)==MEDIA_RESULT_SMM_VERIFY);
    /* Model a zero-free span crossing 64KiB and two bounded work slices. */
    memset(snap+62000,0x7f,8001);
    CHECK(wave_request(62000,8001,1)==MEDIA_RESULT_OK);
    CHECK(command(MEDIA_CMD_M2_ARM)==MEDIA_RESULT_SMM_BUSY);
    CHECK(command(MEDIA_CMD_NTP_WAVE_STEP)==MEDIA_RESULT_OK);
    CHECK(command(MEDIA_CMD_NTP_WAVE_STEP)==MEDIA_RESULT_SMM_DONE);
    snap[66000]=0;
    CHECK(wave_request(62000,8001,1)==MEDIA_RESULT_OK);
    CHECK(command(MEDIA_CMD_NTP_WAVE_STEP)==MEDIA_RESULT_SMM_VERIFY);
    memset(snap+69993,0,8);
    const uint32_t before_wave=s_wave_bytes;
    CHECK(wave_request(1000,69001,0)==MEDIA_RESULT_OK);
    CHECK(command(MEDIA_CMD_NTP_WAVE_STEP)==MEDIA_RESULT_SMM_DONE);
    CHECK(s_wave_bytes-before_wave==8);
    snap[70000]=1;
    CHECK(wave_request(1000,69001,0)==MEDIA_RESULT_OK);
    CHECK(command(MEDIA_CMD_NTP_WAVE_STEP)==MEDIA_RESULT_SMM_VERIFY);
    memcpy(snap,direct_song,sizeof direct_song);
    fake_transfer_size=1;
    CHECK(command(MEDIA_CMD_NTP_PHASE)==MEDIA_RESULT_OK);
    puts("PASS A3 waveform predicates: bounded 24-bit ranges, zero-free, tail8, corrupt byte rejection");
    CHECK(command(MEDIA_CMD_NTP_COPY_CAPS)==0x59);
    fake_mod_status=MOD_PCM_IDLE;
    media_mailbox_request_spi_mhz(10);mb_spi_request(true);
    CHECK(fpga_spi_clock_hz()==20000000u); /* staged snapshot: deny */
    fake_mod_status=MOD_PCM_PLAYING;
    CHECK(command(MEDIA_CMD_NTP_DIAG_CAPS)==0x5a);
    CHECK(copy_request(0,32,0)==0);
    transient_src_reads=1;
    const unsigned no_write=doc_write_frames,refs_before=reference_reads;
    CHECK(command(MEDIA_CMD_NTP_COPY_STEP)==MEDIA_RESULT_SMM_VERIFY);
    CHECK(doc_write_frames==no_write && reference_reads==refs_before+2);
    CHECK(!memcmp(snap,direct_song,sizeof direct_song));
    CHECK(!direct_open);
    uint8_t reference_byte=0;
    CHECK(ntp_direct_reference(0,&reference_byte,1) && reference_byte==direct_song[0]);
    CHECK(!ntp_direct_reference(sizeof direct_song,&reference_byte,1));
    puts("PASS R5 forensic reread of original source, no DOC write or staged mutation");
    CHECK(command(MEDIA_CMD_NTP_DIAG_HOST)==0);
    CHECK(copy_request(0,0,0)==MEDIA_RESULT_LENGTH);
    CHECK(copy_request(70000,2,0)==MEDIA_RESULT_LENGTH);
    CHECK(copy_request(0,257,0xff00)==MEDIA_RESULT_LENGTH);
    CHECK(copy_request(0,1,1)==MEDIA_RESULT_LENGTH);
    fake_active_mode=0;
    CHECK(copy_request(62000,3000,0x1000)==MEDIA_RESULT_SMM_BUSY);
    fake_active_mode=3;
    CHECK(copy_request(62000,3000,0x1000)==0);
    CHECK(command(MEDIA_CMD_NTP_COPY_STEP)==0);
    CHECK(command(MEDIA_CMD_M2_ARM)==MEDIA_RESULT_SMM_BUSY);
    CHECK(command(MEDIA_CMD_NTP_COPY_STEP)==0);
    CHECK(command(MEDIA_CMD_NTP_COPY_STEP)==MEDIA_RESULT_SMM_DONE);
    CHECK(!memcmp(fake_doc_ram+0x1000,direct_song+62000,3000));
    CHECK(fake_doc_ram[0xfff]==0 && fake_doc_ram[0x1000+3000]==0);
    CHECK(copy_request(0,256,0xff00)==0);
    CHECK(command(MEDIA_CMD_NTP_COPY_STEP)==MEDIA_RESULT_SMM_DONE);
    CHECK(!memcmp(fake_doc_ram+0xff00,direct_song,256));
    CHECK(copy_request(0,1024,0)==0);
    fake_req_mode=0;
    CHECK(command(MEDIA_CMD_NTP_COPY_STEP)==MEDIA_RESULT_SMM_VERIFY);
    CHECK(fake_doc_ram[0]==0);
    fake_req_mode=3;
    CHECK(copy_request(0,1024,0)==0);
    corrupt_doc_read=true;
    const unsigned writes_before=doc_write_frames;
    CHECK(command(MEDIA_CMD_NTP_COPY_STEP)==MEDIA_RESULT_SMM_VERIFY);
    CHECK(doc_write_frames==writes_before+1);
    corrupt_doc_read=false;
    CHECK(copy_request(0,32,0)==0);
    transient_doc_reads=1;
    const unsigned retry_writes=doc_write_frames;
    const uint32_t retries_before=s_copy_retries;
    CHECK(command(MEDIA_CMD_NTP_COPY_STEP)==MEDIA_RESULT_SMM_DONE);
    CHECK(doc_write_frames==retry_writes+1);
    CHECK(s_copy_retries==retries_before+1);
    CHECK(!memcmp(fake_doc_ram,direct_song,32));
    CHECK(copy_request(32,32,0x100)==0);
    transient_doc_reads=2;
    CHECK(command(MEDIA_CMD_NTP_COPY_STEP)==MEDIA_RESULT_SMM_DONE);
    CHECK(s_copy_retries==retries_before+3);
    CHECK(!memcmp(fake_doc_ram+0x100,direct_song+32,32));
    CHECK(copy_request(0,1024,0)==0);
    CHECK(command(MEDIA_CMD_NTP_COPY_STEP)==MEDIA_RESULT_SMM_DONE);
    CHECK(!memcmp(fake_doc_ram,direct_song,1024));
    puts("PASS A4 bounded resident copy: cross-64K source, bank0 bounds, native mode guard, corrupt readback rejection");
    fake_transfer_size=65531;
    CHECK(command(MEDIA_CMD_NTP_DIRECT_READ)==MEDIA_RESULT_OK);
    CHECK(response_count==129 && response[0]==128 && !memcmp(response+1,direct_song+65531,128));
    fake_transfer_size=sizeof direct_song-7;
    CHECK(command(MEDIA_CMD_NTP_DIRECT_READ)==MEDIA_RESULT_OK);
    CHECK(response_count==8 && response[0]==7 && !memcmp(response+1,direct_song+sizeof direct_song-7,7));
    CHECK(wave_request(0,9,1)==MEDIA_RESULT_OK);
    CHECK(command(MEDIA_CMD_SMM_ABORT)==MEDIA_RESULT_OK);
    CHECK(!s_wave_active && command(MEDIA_CMD_NTP_WAVE_STEP)==MEDIA_RESULT_NO_BEGIN);
    fake_transfer_size=1;path_cmd("NTP/TEST.NTP",MEDIA_CMD_NTP_DIRECT_START,MEDIA_RESULT_OK);
    CHECK(command(MEDIA_CMD_NTP_DIRECT_STEP)==MEDIA_RESULT_OK);
    CHECK(command(MEDIA_CMD_SMM_ABORT)==MEDIA_RESULT_OK && !direct_open);
    fake_transfer_size=1;path_cmd("NTP/TEST.NTP",MEDIA_CMD_NTP_DIRECT_START,MEDIA_RESULT_OK);
    direct_short=true;
    CHECK(command(MEDIA_CMD_NTP_DIRECT_STEP)==MEDIA_RESULT_SMM_VERIFY && !direct_open);
    direct_short=false;
    fake_transfer_size=1;path_cmd("NTP/TEST.NTP",MEDIA_CMD_NTP_DIRECT_START,MEDIA_RESULT_OK);
    direct_bad_magic=true;
    CHECK(command(MEDIA_CMD_NTP_DIRECT_STEP)==MEDIA_RESULT_SMM_VERIFY && !direct_open);
    direct_bad_magic=false;
    fake_transfer_size=3;
    path_cmd("NTP/TEST.NTP",MEDIA_CMD_NTP_DIRECT_START,MEDIA_RESULT_M2_FS);
    CHECK(!direct_open && smm_ntp_info().state==SMM_STAGE_IDLE);
    stress_mode=0;
    CHECK(command(MEDIA_CMD_NTP_DIR_CAPS)==0x57);
    path_cmd("MODS",MEDIA_CMD_NTP_DIR_OPEN,MEDIA_RESULT_OK);
    complete_scan();
    CHECK(s_m2_directory_open && s_m2_catalog_count==9);
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_OK && response[1]==1);
    CHECK(seek_catalog(7)==MEDIA_RESULT_OK);
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_OK && !memcmp(response+2,"RIAD",4));
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_OK && !memcmp(response+2,"TEST#D50008",11));
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_M2_EOF);
    CHECK(seek_catalog(2)==MEDIA_RESULT_OK);
    CHECK(command(MEDIA_CMD_M2_NEXT)==MEDIA_RESULT_OK && !memcmp(response+2,"alpha.ntp",9));
    path_cmd("MODS",MEDIA_CMD_M2_OPEN,MEDIA_RESULT_OK);
    complete_scan();
    CHECK(s_m2_directory_open && s_m2_catalog_count==4);
    CHECK(command(MEDIA_CMD_M2_CLOSE)==MEDIA_RESULT_OK);
    puts("PASS R2 NTP catalog: all extensions, extensionless names, directory-first sort and seek, MOD filter restored");
    fake_transfer_size=1;
    path_cmd("NTP/TEST#D50008",MEDIA_CMD_NTP_DIRECT_START,MEDIA_RESULT_OK);
    steps=0;
    do{rc=command(MEDIA_CMD_NTP_DIRECT_STEP);CHECK(++steps<100);}while(rc==MEDIA_RESULT_OK);
    CHECK(rc==MEDIA_RESULT_SMM_DONE && smm_ntp_info().scan_verified);
    CHECK(command(MEDIA_CMD_SMM_ABORT)==MEDIA_RESULT_OK);
    puts("PASS R2 CiderPress suffix direct loading, source mismatch prevents writes");
    /* Normal mode allows the original concurrency. Isolation uses one
     * atomic admission state so neither side can win a check/start race. */
    CHECK(media_mailbox_ftp_enter());
    CHECK(r4_ntp_enter());
    CHECK(media_mailbox_toggle_ftp_guard()==-1);
    r4_ntp_leave();media_mailbox_ftp_leave();
    CHECK(media_mailbox_toggle_ftp_guard()==1);
    CHECK(media_mailbox_ftp_enter());
    fake_transfer_size=1;
    path_cmd("NTP/TEST#D50008",MEDIA_CMD_NTP_DIRECT_START,MEDIA_RESULT_SMM_BUSY);
    CHECK((s_r4_admission&R6_PENDING)!=0u);
    media_mailbox_ftp_leave();
    CHECK(!media_mailbox_ftp_enter());
    CHECK(!media_mailbox_ftp_enter_readonly());
    path_cmd("NTP/TEST#D50008",MEDIA_CMD_NTP_DIRECT_START,MEDIA_RESULT_OK);
    CHECK(!(s_r4_admission&R6_PENDING));
    CHECK(!media_mailbox_ftp_enter());
    steps=0;
    do{rc=command(MEDIA_CMD_NTP_DIRECT_STEP);CHECK(++steps<100);}while(rc==MEDIA_RESULT_OK);
    CHECK(rc==MEDIA_RESULT_SMM_DONE);
    CHECK(!media_mailbox_ftp_enter());
    fake_transfer_size=3;
    CHECK(command(MEDIA_CMD_NTP_PHASE)==MEDIA_RESULT_OK);
    CHECK(media_mailbox_ftp_enter());media_mailbox_ftp_leave();
    CHECK(command(MEDIA_CMD_SMM_ABORT)==MEDIA_RESULT_OK);
    fake_transfer_size=1;
    path_cmd("NTP/TEST#D50008",MEDIA_CMD_NTP_DIRECT_START,MEDIA_RESULT_OK);
    CHECK(!media_mailbox_ftp_enter());
    direct_close_fail=true;
    CHECK(command(MEDIA_CMD_SMM_ABORT)==MEDIA_RESULT_SMM_BUSY);
    CHECK(s_r6_cancel_pending && direct_open && ntp_direct_active());
    CHECK(!media_mailbox_ftp_enter());
    direct_close_fail=false;
    s_r6_cancel_ms=smm_now_ms()-100u;
    r6_cancel_poll(true);
    CHECK(!s_r6_cancel_pending && !direct_open && !ntp_direct_active());
    CHECK(smm_ntp_info().state==SMM_STAGE_IDLE);
    CHECK(media_mailbox_ftp_enter());media_mailbox_ftp_leave();
    CHECK(media_mailbox_ftp_enter_readonly());
    CHECK((s_r4_admission&R6_FTP_READ)!=0u);
    CHECK(!r4_ntp_enter()); /* fake scheduler deliberately does not release */
    CHECK((s_r4_admission&R6_PENDING)!=0u);
    media_mailbox_ftp_leave();
    CHECK(!(s_r4_admission&R6_FTP_READ));
    CHECK(!media_mailbox_ftp_enter_readonly());
    s_r6_pending_ms=smm_now_ms()-R6_HANDOFF_MS;
    r6_expire_pending(true);
    CHECK(media_mailbox_ftp_enter_readonly());
    media_mailbox_ftp_leave();
    CHECK(media_mailbox_toggle_ftp_guard()==0);
    puts("PASS R6 handoff blocks FTP reacquisition, expires safely, phase-3 release and abort");
    puts("PASS M6D direct source: real mailbox/provider/stager, full readback, 128-byte reads, abort, short read, bad signature, unavailable provider");
#endif
    fake_mod_status=MOD_PCM_IDLE;
    s_m2_armed=false;
    CHECK(mb_service_once());
    media_mailbox_request_spi_mhz(10);mb_spi_request(false);
    CHECK(fpga_spi_clock_hz()==20000000u);
    media_mailbox_request_spi_mhz(10);mb_spi_request(true);
    CHECK(fpga_spi_clock_hz()==10000000u);
    fake_mod_status=MOD_PCM_LOADING;
    media_mailbox_request_spi_mhz(20);mb_spi_request(true);
    CHECK(fpga_spi_clock_hz()==10000000u);
    fake_mod_status=MOD_PCM_IDLE;fake_spi_reject=true;
    media_mailbox_request_spi_mhz(20);mb_spi_request(true);
    CHECK(fpga_spi_clock_hz()==10000000u);
    fake_spi_reject=false;
    media_mailbox_request_spi_mhz(20);mb_spi_request(true);
    CHECK(fpga_spi_clock_hz()==20000000u);
    media_mailbox_request_spi_mhz(40);mb_spi_request(true);
    CHECK(fpga_spi_clock_hz()==20000000u);
    puts("PASS R3 idle-only SPI rate request, offline/busy rejection and failed switch");
    printf("PASS M2 MCU mailbox: 506-file sorted catalog with 1KiB and 256B blocks, J startup, cancellation\n");
    printf("PASS M2 protocol: M1 compatibility, live now-playing frame, source/status, path validation\n");
    return 0;
}
