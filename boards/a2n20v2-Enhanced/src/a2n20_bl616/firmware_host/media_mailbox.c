/*
 * M1 BL616 ROMless Apple IIe/IIgs media mailbox service.
 * Device I/O: physical slot 3, $C0B0-$C0BF. No peripheral ROM/IRQ.
 *
 * This phase provides actual Apple->MCU FIFO transfer, complete commands,
 * status/stop/replay control, on-console diagnostics and MCU-only loopback.
 * Apple bytes are CHECKSUMMED but NOT passed to HxCMOD yet. That will be
 * M2, after the slot-3 bus decode is proved on both machines.
 */
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>

#include "FreeRTOS.h"
#include "catalog_heap_probe.h"
#include "catalog_shared.h"
#include "task.h"
#include "bflb_mtimer.h"
#include "fpga_spi.h"
#include "osd_console.h"
#include "heap_diag.h"
#include "mcu_mod_audio.h"
#include "mcu_mod_now_playing.h"
#include "disk.h"
#include <ctype.h>
#include "media_mailbox.h"
#include "a2xbus_control.h"
#include "a2xbus_radio.h"
#include "mod_filename.h"
#ifdef A2_SMM_ENABLED
#include "smm_ntp_stage.h"
#ifdef A2_NTP_DIRECT
#include "ntp_direct.h"
#include "ntp_source.h"
static bool s_direct_bad,s_r6_cancel_pending;
static uint32_t s_direct_last_ms,s_direct_start_ms,s_r6_cancel_ms;
static uint32_t s_wave_pos,s_wave_end,s_wave_handle,s_wave_crc,s_phase_ms;
static uint32_t s_wave_bytes,s_wave_ranges;
static bool s_wave_active,s_wave_nonzero;
static uint32_t s_copy_pos,s_copy_end,s_copy_handle,s_copy_crc;
static uint32_t s_copy_bytes,s_copy_ranges,s_copy_ms,s_copy_retries;
static uint16_t s_copy_dest;
static bool s_copy_active;
static uint32_t s_read_bytes,s_read_ms;
static uint32_t s_diag_commands,s_diag_errors,s_diag_overflows,s_diag_copy_steps;
static uint8_t s_diag_phase,s_diag_last_cmd,s_diag_last_seq,s_diag_last_rc;
#endif
#include "bflb_mtimer.h"
static uint16_t s_ntp_overflow_start;
static uint32_t s_smm_begin_ms,s_smm_commit_ms,s_smm_scan_ms;
static bool s_smm_scan_started;
/* Merge short Apple FIFO arrivals; no heap, no changes to slot protocol. */
static uint8_t s_smm_pending[256];
static uint16_t s_smm_pending_len;
static uint32_t smm_now_ms(void){return (uint32_t)bflb_mtimer_get_time_ms();}
#endif

#define MB_STATUS_ADDR         0x800000u
#define MB_ACK_ADDR            0x800010u
#define MB_RESULT_ADDR         0x800011u
#define MB_MCU_STATUS_ADDR     0x800012u
#define MB_RESET_ADDR          0x800013u
#define MB_INJECT_CMD_ADDR     0x800020u
#define MB_INJECT_BYTE_ADDR    0x800021u

#define MB_STATUS_LEN          31u
#define MB_REPLY_PUSH_ADDR      0x800030u
#define MB_REPLY_RESET_ADDR     0x800031u
#define M2_PATH_MAX             128u
#define M2_ENTRY_MAX             63u
#define M2_NOWPLAY_MAX           63u
/* Match the existing jukebox's 512-track ceiling; directories use slots too. */
#define M2_SORT_MAX             512u
#define AM_DIR_BIT              0x10u
#define MB_RX_CHUNK            64u
#define MB_F_READY             (1u<<0)
#define MB_F_CMD_PENDING       (1u<<2)

static media_mailbox_info_t s_info;
static volatile uint32_t s_probe_requested;
static volatile uint32_t s_selftest_requested;
static volatile uint32_t s_spi_requested;
#if defined(A2_SMM_ENABLED) && defined(A2_NTP_DIRECT)
static volatile uint32_t s_sdram_diag_requested;
#endif
/* R6: short read-only FTP claims and a leased NTP reservation.
 * Mutation transactions retain their original exclusive lifetime. */
#include "media_load_guard.h"
#define R6_HANDOFF_MS 5000u
static uint32_t s_r4_admission;
#ifdef A2_NTP_DIRECT
static uint32_t s_r6_pending_ms; /* media task owns timestamp */
#endif
static bool r6_ftp_enter(bool readonly)
{
    uint32_t old=__atomic_load_n(&s_r4_admission,__ATOMIC_ACQUIRE);
    do {
        if(r7_ftp_blocked(old))
            return false;
    } while(!__atomic_compare_exchange_n(&s_r4_admission,&old,
                    old|R4_FTP|(readonly?R6_FTP_READ:0u),
                    false,__ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE));
    return true;
}
bool media_mailbox_ftp_enter(void){return r6_ftp_enter(false);}
bool media_mailbox_ftp_enter_readonly(void){return r6_ftp_enter(true);}
void media_mailbox_ftp_leave(void)
{
    __atomic_fetch_and(&s_r4_admission,~(R4_FTP|R6_FTP_READ),__ATOMIC_ACQ_REL);
}
int media_mailbox_toggle_ftp_guard(void)
{
    uint32_t old=__atomic_load_n(&s_r4_admission,__ATOMIC_ACQUIRE);
    do {
        if(old&(R4_NTP|R7_MOD))return -1;
    } while(!__atomic_compare_exchange_n(&s_r4_admission,&old,
                old^R4_ISOLATE,false,__ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE));
    return (old&R4_ISOLATE)?0:1;
}
/* MOD task owns its pending reservation; cancel it on timeout or stop.
 * NTP has priority over a waiting MOD when both request the next FTP gap.
 * Never evict an already admitted FTP writer or another media loader. */
bool media_mailbox_mod_try_enter(void)
{
    uint32_t old=__atomic_load_n(&s_r4_admission,__ATOMIC_ACQUIRE);
    for(;;){
        if(old&R7_MOD)return false;
        const bool busy=r7_mod_blocked(old);
        const uint32_t next=busy?(old|R7_MOD_PENDING):
                                  ((old&~R7_MOD_PENDING)|R7_MOD);
        if(__atomic_compare_exchange_n(&s_r4_admission,&old,next,
                false,__ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE))
            return !busy;
    }
}
void media_mailbox_mod_leave(void)
{
    __atomic_fetch_and(&s_r4_admission,~(R7_MOD|R7_MOD_PENDING),__ATOMIC_ACQ_REL);
}
#ifdef A2_NTP_DIRECT
static void r6_expire_pending(bool online)
{
    uint32_t old=__atomic_load_n(&s_r4_admission,__ATOMIC_ACQUIRE);
    if((old&R6_PENDING) && (!online ||
       (uint32_t)(smm_now_ms()-s_r6_pending_ms)>=R6_HANDOFF_MS)){
        __atomic_fetch_and(&s_r4_admission,~R6_PENDING,__ATOMIC_ACQ_REL);
        osd_log("NTP R6 HANDOFF EXPIRED");
    }
}
static bool r4_ntp_enter(void)
{
    /* Automatic guard: stop new FTP claims before waiting for the current read
     * unit. Never wait on a write transaction or network socket. A busy
     * response reserves the next opportunity for a retry, not a file. */
    unsigned waits=0;
    for(;;){
        uint32_t old=__atomic_load_n(&s_r4_admission,__ATOMIC_ACQUIRE);
        if(r7_ntp_blocked(old))return false;
        if(old&R4_FTP){
            if(!(old&R6_PENDING)){
                s_r6_pending_ms=smm_now_ms();
                if(!__atomic_compare_exchange_n(&s_r4_admission,&old,old|R6_PENDING,
                       false,__ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE))continue;
                osd_log("NTP R6 HANDOFF PENDING");
            }
            if(!(old&R6_FTP_READ) || waits++>=15u)return false;
            vTaskDelay(pdMS_TO_TICKS(10));
            continue;
        }
        if(__atomic_compare_exchange_n(&s_r4_admission,&old,
                 (old&~R6_PENDING)|R4_NTP,false,__ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE)){
            osd_log("NTP R7 AUTO GUARD ACTIVE");
            if(old&R6_PENDING)osd_log("NTP R6 HANDOFF GRANTED WAIT=%u",waits);
            return true;
        }
    }
}
static void r4_ntp_leave(void)
{
    uint32_t old=__atomic_fetch_and(&s_r4_admission,~R4_NTP,__ATOMIC_ACQ_REL);
    if(old&R4_NTP)
        osd_log("NTP R7 AUTO GUARD RELEASED");
}
#endif
static uint8_t s_rx[MB_RX_CHUNK];
static uint32_t s_received;
static uint32_t s_expected;
static uint8_t s_xor;
static bool s_test_active;
static uint8_t s_mcu_status_sent=0xFFu;
static bool s_prev_online;

void media_mailbox_get_info(media_mailbox_info_t *dst)
{
    if(dst)memcpy(dst,&s_info,sizeof(*dst));
}
void media_mailbox_request_probe(void)
{
    __atomic_store_n(&s_probe_requested,1u,__ATOMIC_RELEASE);
}
void media_mailbox_request_selftest(void)
{
    __atomic_store_n(&s_selftest_requested,1u,__ATOMIC_RELEASE);
}

void media_mailbox_request_spi_mhz(unsigned mhz)
{
    if(mhz==10u || mhz==20u)
        __atomic_store_n(&s_spi_requested,mhz,__ATOMIC_RELEASE);
}

void media_mailbox_request_sdram_diag(bool start){
#if defined(A2_SMM_ENABLED) && defined(A2_NTP_DIRECT)
    __atomic_store_n(&s_sdram_diag_requested,start?1u:2u,__ATOMIC_RELEASE);
#else
    (void)start;
#endif
}

static void mb_write(uint32_t addr,uint8_t v)
{
    fpga_spi_xfer_write(MEDIA_SPACE,addr,&v,1u);
}
static uint16_t mb_u16(const uint8_t *p)
{
    return (uint16_t)((uint16_t)p[0] | ((uint16_t)p[1]<<8));
}
static uint32_t mb_u32(const uint8_t *p)
{
    return (uint32_t)p[0] | ((uint32_t)p[1]<<8) |
           ((uint32_t)p[2]<<16) | ((uint32_t)p[3]<<24);
}

/* M2 request accumulator: active only after ARM ACK; disk task owns FatFS. */
static bool s_m2_hw, s_m2_armed, s_m2_req_overflow, s_m2_directory_open;
static uint8_t s_m2_req[M2_PATH_MAX];
static unsigned s_m2_req_len;
static void m2_reply_reset(void) { mb_write(MB_REPLY_RESET_ADDR,0xA5u); }
static void m2_reply_byte(uint8_t b) { mb_write(MB_REPLY_PUSH_ADDR,b); }
/* Relative paths only, including "" for FAT volume root. */
static const char *m2_path(void)
{
    if(!s_m2_armed || s_m2_req_overflow || !s_m2_req_len ||
       s_m2_req_len>=M2_PATH_MAX ||
       s_m2_req[s_m2_req_len-1]!=0) return NULL;
    for(unsigned i=0;i+1<s_m2_req_len;i++)
        if(s_m2_req[i]<32u || s_m2_req[i]>126u)
            return NULL;  /* embedded NUL/control chars */
    const char *p=(const char *)s_m2_req;
    if(p[0]=='/' || strstr(p,"..") || strchr(p,':') ||
       strchr(p,'\\')) return NULL;
    return p;
}
/* Keep the Apple browser's order identical to J2R11 jukebox ordering:
 * case-insensitive filenames over the ENTIRE directory, never page-local.
 * Store a separate catalog, not the MOD thread's playlist, so jukebox
 * playback, FTP and Apple browsing cannot invalidate one another.
 * Each filename is allocated only once; at most 512 visible entries.
 * A larger folder fails OPEN instead of silently showing a partial list.
 */
/* The M2 Apple directory remains resident when J starts the jukebox,
 * whose MOD thread allocates another ~506 full-path strings. Previously M2
 * allocated 506 separate browser strings with pvPortMalloc(). If the
 * combined heap is exhausted, FreeRTOS' malloc hook disables interrupts
 * permanently, freezing USB HID too.
 *
 * Keep names packed into 1-KiB chunks, saving slack space compared to the
 * previous 2-KiB allocator. When heap fragmentation prevents a 1-KiB
 * allocation, retry 512 and 256 bytes (every legal name fits).
 * Use libc malloc/free behind FreeRTOS heap_3 with identical scheduler
 * serialization, but NEVER invoke the fatal pvPortMalloc failure hook.
 * Browser and jukebox retain separate ownership, so the Apple can browse
 * while the MOD thread plays. 136 slots also cover 512 x 64-byte names
 * under the minimum 256-byte fallback (four names per chunk).
 * Ordinary 506-name scans use ~7 chunks, not 136. */
#define M2_CHUNK_BYTES 1024u
#define M2_CHUNK_MIN_BYTES 256u
#define M2_CHUNK_LIMIT 136u
/* RV32: pointer + bool was padded to 8 bytes. Four-byte references retain
 * the complete 512-entry catalog, sort in RAM, and save 2048 B of BSS.
 * Chunks are immutable after publish and lifetime is shared with MOD. */
typedef catalog_browser_ref_t m2_browser_entry_t;
_Static_assert(sizeof(m2_browser_entry_t)==4u, "M2 compact catalog index");
_Static_assert(M2_CHUNK_LIMIT<=256u && M2_CHUNK_BYTES<=65536u,
               "M2 chunk reference capacity");
static m2_browser_entry_t s_m2_catalog[M2_SORT_MAX];
static char *s_m2_chunks[M2_CHUNK_LIMIT];
static unsigned s_m2_chunk_count,s_m2_chunk_used,s_m2_chunk_capacity;
static unsigned s_m2_name_bytes,s_m2_alloc_bytes,s_m2_chunk_fallbacks;
static unsigned s_m2_catalog_count,s_m2_catalog_next;

/* A2R5: CPU-only browser names prefer WRAM, with recoverable fallback. */
static void *m2_try_alloc(size_t n)
{
    return catalog_chunk_init(heap_diag_catalog_alloc(HEAP_DIAG_M2,n+sizeof(catalog_chunk_t)));
}
static void m2_try_free(void *ptr)
{
    heap_diag_catalog_free(HEAP_DIAG_M2,catalog_chunk_release(ptr));
}
static void m2_catalog_clear(void)
{
    /* Invalidate under the same scheduler exclusion as the borrower. */
    vTaskSuspendAll();
    s_m2_directory_open=false;
    (void)xTaskResumeAll();
    const bool had_catalog=s_m2_chunk_count!=0u;
    for(unsigned i=0;i<s_m2_chunk_count;i++) {
        m2_try_free(s_m2_chunks[i]);
        s_m2_chunks[i]=NULL;
    }
    s_m2_chunk_count=0u;
    s_m2_chunk_used=0u;
    s_m2_chunk_capacity=0u;
    s_m2_name_bytes=s_m2_alloc_bytes=s_m2_chunk_fallbacks=0u;
    s_m2_catalog_count=0u;
    s_m2_catalog_next=0u;
    heap_diag_catalog(HEAP_DIAG_M2,0u);
    if(had_catalog)heap_diag_snapshot("M2 CLEAR");
}
static int m2_name_icmp(const char *a,const char *b)
{
    while(*a && *b) {
        const int x=tolower((unsigned char)*a++);
        const int y=tolower((unsigned char)*b++);
        if(x!=y)return x-y;
    }
    return (unsigned char)*a-(unsigned char)*b;
}
static const char *m2_entry_name(const m2_browser_entry_t *entry)
{
    return s_m2_chunks[entry->chunk_id]+entry->offset;
}
static int m2_catalog_cmp(const void *a,const void *b)
{
    const m2_browser_entry_t *x=(const m2_browser_entry_t *)a;
    const m2_browser_entry_t *y=(const m2_browser_entry_t *)b;
    if(x->is_dir!=y->is_dir)return x->is_dir ? -1:1;
    return m2_name_icmp(m2_entry_name(x),m2_entry_name(y));
}
static bool s_m2_ntp_catalog, s_m2_ntp_restart;
static bool m2_visible(const char *name,uint8_t attr)
{
    const size_t n=strlen(name);
    if(n==0u || n>M2_ENTRY_MAX || name[0]=='.' ||
       strchr(name,'/') || strchr(name,'\\'))return false;
    if(attr&AM_DIR_BIT)return true;
    if(s_m2_ntp_catalog)
        return !(attr&0x08u); /* regular files, irrespective of suffix; no volume labels */
    return mod_filename_matches(name);
}
/* The BL616->FPGA SD tunnel currently needs ~9s just to enumerate 39
 * folders. disk_fs_request() is SYNCHRONOUS and can hold this very mailbox
 * task for hundreds of milliseconds on a single FatFS readdir operation.
 * That starves M2 $23 command ACKs, producing $E1 on the Apple II.
 *
 * Use the disk thread's nonblocking FS broker: one persistent request
 * buffer, one pending OPEN/NEXT/CLOSE at a time, no blocking waits or sleeps
 * in the slot-3 service task. CANCEL and re-OPEN also ACK immediately, but
 * drain/close any outstanding broker request before reusing its buffer.
 * The FatFS DIR handle remains private to M2 and is never used by FTP/MOD.
 */
typedef enum {
    M2_FS_NONE=0, M2_FS_OPEN, M2_FS_NEXT, M2_FS_CLOSE
} m2_fs_stage_t;
static m2_fs_stage_t s_m2_fs_stage;
static fs_req_t s_m2_fs_job;  /* MUST stay alive until try_complete() */
static bool s_m2_scan_active, s_m2_scan_opened, s_m2_scan_failed;
static bool s_m2_scan_finishing, s_m2_abort_requested;
static bool s_m2_restart_requested;
static char s_m2_scan_path[M2_PATH_MAX], s_m2_restart_path[M2_PATH_MAX];
static unsigned s_m2_scan_raw, s_m2_scan_filtered, s_m2_scan_long;

/* Only borrow a completed MOD folder. The names are immutable until both
 * owners release; browser paging and later directory changes remain independent. */
bool media_mailbox_mod_catalog_borrow(const char *root,catalog_track_ref_t *tracks,
    unsigned track_cap,char **chunks,unsigned chunk_cap,
    unsigned *out_tracks,unsigned *out_chunks)
{
    bool ok=false;
    vTaskSuspendAll();
    if(s_m2_directory_open && !s_m2_ntp_catalog &&
       !s_m2_scan_active && !s_m2_abort_requested &&
       m2_name_icmp(root,s_m2_scan_path)==0) {
        ok=catalog_share_mod(s_m2_catalog,s_m2_catalog_count,
            s_m2_chunks,s_m2_chunk_count,tracks,track_cap,
            chunks,chunk_cap,out_tracks);
        if(ok)*out_chunks=s_m2_chunk_count;
    }
    (void)xTaskResumeAll();
    return ok;
}
void media_mailbox_mod_catalog_release(char *chunk)
{
    m2_try_free(chunk);
}

static void m2_scan_start(const char *path)
{
    m2_catalog_clear();
    s_m2_ntp_catalog=s_m2_ntp_restart;
    if(s_m2_ntp_catalog)mod_audio_request_idle_catalog_release();
    snprintf(s_m2_scan_path,sizeof(s_m2_scan_path),"%s",path);
    s_m2_scan_raw=s_m2_scan_filtered=s_m2_scan_long=0u;
    s_m2_scan_failed=false;
    s_m2_scan_finishing=false;
    s_m2_scan_opened=false;
    s_m2_scan_active=true;
}

/* An in-flight broker job references s_m2_fs_job and may reference
 * s_m2_scan_path. Never overwrite either until try_complete() succeeds. */
static void m2_scan_abort(bool reopen,const char *path)
{
    if(reopen)
        snprintf(s_m2_restart_path,sizeof(s_m2_restart_path),"%s",path);
    s_m2_restart_requested=reopen;
    if(s_m2_scan_active || s_m2_fs_stage!=M2_FS_NONE) {
        s_m2_abort_requested=true;
        return;
    }
    m2_catalog_clear();
    s_m2_scan_opened=false;
    s_m2_scan_failed=false;
    s_m2_scan_finishing=false;
    s_m2_abort_requested=false;
    if(reopen)m2_scan_start(s_m2_restart_path);
}

static uint8_t m2_dir_open(bool ntp)
{
    const char *path=m2_path();
    s_m2_armed=false;
    if(!path) {
        osd_log("M2 FAT DIR: invalid Apple path");
        return MEDIA_RESULT_M2_BAD_PATH;
    }
    if(ntp && disk_backend_is_usb())return MEDIA_RESULT_M2_FS;
    s_m2_ntp_restart=ntp;
    m2_scan_abort(true,path);
    return MEDIA_RESULT_OK;
}

static void m2_scan_finalize(void)
{
    s_m2_scan_active=false;
    s_m2_scan_finishing=false;
    s_m2_scan_opened=false;
    if(s_m2_scan_failed) {
        m2_catalog_clear();
        osd_log("M2 FAT DIR FAILED: /%s raw=%u",s_m2_scan_path,
                s_m2_scan_raw);
        return;
    }
    if(s_m2_catalog_count>1u)
        qsort(s_m2_catalog,s_m2_catalog_count,
              sizeof(s_m2_catalog[0]),m2_catalog_cmp);
    vTaskSuspendAll();
    s_m2_directory_open=true;
    (void)xTaskResumeAll();
    heap_diag_snapshot("M2 READY");
    osd_log("M2 FAT DIR: /%s visible=%u raw=%u skip=%u long=%u",
            s_m2_scan_path,s_m2_catalog_count,s_m2_scan_raw,
            s_m2_scan_filtered,s_m2_scan_long);
    osd_log("M2 CAT: CHUNKS=%u ALLOC=%uB NAMES=%uB FALLBACK=%u",
            s_m2_chunk_count,s_m2_alloc_bytes,
            s_m2_name_bytes,s_m2_chunk_fallbacks);
}

static void m2_scan_consume_entry(void)
{
    if(!s_m2_fs_job.name[0]) {
        s_m2_scan_finishing=true;
        return;
    }
    s_m2_scan_raw++;
    if(!m2_visible(s_m2_fs_job.name,s_m2_fs_job.attr)) {
        s_m2_scan_filtered++;
        return;
    }
    const size_t len=strlen(s_m2_fs_job.name);
    if(strlen(s_m2_scan_path)+len+
       (s_m2_scan_path[0]?2u:1u)>(s_m2_ntp_catalog?65u:127u)) {
        s_m2_scan_long++;
        return;
    }
    if(s_m2_catalog_count>=M2_SORT_MAX) {
        osd_log("M2 FAT DIR LIMIT: /%s max %u",
                s_m2_scan_path,M2_SORT_MAX);
        s_m2_scan_failed=true;
        s_m2_scan_finishing=true;
        return;
    }
    const unsigned needed=(unsigned)len+1u;
    if(s_m2_chunk_count==0u ||
       s_m2_chunk_used+needed>s_m2_chunk_capacity) {
        if(s_m2_chunk_count>=M2_CHUNK_LIMIT) {
            osd_log("M2 CAT CHUNK LIMIT: entries=%u chunks=%u bytes=%u",
                    s_m2_catalog_count,s_m2_chunk_count,s_m2_alloc_bytes);
            s_m2_scan_failed=true;
            s_m2_scan_finishing=true;
            return;
        }
        unsigned cap=M2_CHUNK_BYTES;
        char *chunk=NULL;
        while(cap>=M2_CHUNK_MIN_BYTES && cap>=needed) {
            chunk=(char *)m2_try_alloc(cap);
            if(chunk)break;
            cap>>=1;
        }
        if(!chunk) {
            osd_log("M2 CAT LOW HEAP: entries=%u chunks=%u need=%u alloc=%uB",
                    s_m2_catalog_count,s_m2_chunk_count,
                    needed,s_m2_alloc_bytes);
            heap_diag_snapshot("M2 OOM");
            catalog_heap_probe_log("M2 OOM");
            s_m2_scan_failed=true;
            s_m2_scan_finishing=true;
            return;
        }
        if(cap!=M2_CHUNK_BYTES)s_m2_chunk_fallbacks++;
        s_m2_chunks[s_m2_chunk_count++]=chunk;
        s_m2_chunk_used=0u;
        s_m2_chunk_capacity=cap;
        s_m2_alloc_bytes+=cap;
        heap_diag_catalog(HEAP_DIAG_M2,s_m2_alloc_bytes);
    }
    m2_browser_entry_t *entry=&s_m2_catalog[s_m2_catalog_count++];
    entry->chunk_id=(uint8_t)(s_m2_chunk_count-1u);
    entry->offset=(uint16_t)s_m2_chunk_used;
    memcpy(s_m2_chunks[entry->chunk_id]+entry->offset,s_m2_fs_job.name,needed);
    s_m2_chunk_used+=needed;
    s_m2_name_bytes+=needed;
    entry->is_dir=(s_m2_fs_job.attr&AM_DIR_BIT)!=0u;
}

/* One nonblocking mailbox iteration. Submit an FS job, return immediately;
 * on later iterations consume its result. A 300ms SD sector read can
 * therefore proceed in the disk task while SPI7 CMD/ACK stays responsive. */
static void m2_scan_step(void)
{
    if(s_m2_fs_stage!=M2_FS_NONE) {
        int fr;
        if(!disk_fs_try_complete(&s_m2_fs_job,&fr))
            return;
        const m2_fs_stage_t completed=s_m2_fs_stage;
        s_m2_fs_stage=M2_FS_NONE;
        if(completed==M2_FS_OPEN) {
            s_m2_scan_opened=(fr==0);
            if(fr!=0 && !s_m2_abort_requested) {
                osd_log("M2 FAT DIR OPEN FAIL: /%s FR=%d",
                        s_m2_scan_path,fr);
                s_m2_scan_failed=true;
                s_m2_scan_finishing=true;
            }
        } else if(completed==M2_FS_NEXT) {
            if(!s_m2_abort_requested) {
                if(fr!=0) {
                    osd_log("M2 FAT DIR READ FAIL: /%s FR=%d",
                            s_m2_scan_path,fr);
                    s_m2_scan_failed=true;
                    s_m2_scan_finishing=true;
                } else {
                    m2_scan_consume_entry();
                }
            }
        } else if(completed==M2_FS_CLOSE) {
            s_m2_scan_opened=false;
            if(fr!=0 && !s_m2_abort_requested) {
                osd_log("M2 FAT DIR CLOSE FAIL: /%s FR=%d",
                        s_m2_scan_path,fr);
                s_m2_scan_failed=true;
            }
            if(!s_m2_abort_requested) {
                m2_scan_finalize();
                return;
            }
        }
    }

    /* CLOSE or a fresh OPEN can arrive while an SD transaction is pending.
     * First drain it, then close its directory handle without blocking. */
    if(s_m2_abort_requested) {
        if(s_m2_scan_opened) {
            memset(&s_m2_fs_job,0,sizeof(s_m2_fs_job));
            s_m2_fs_job.op=FSOP_MEDIA_LIST_CLOSE;
            if(disk_fs_try_submit(&s_m2_fs_job))
                s_m2_fs_stage=M2_FS_CLOSE;
            return;
        }
        s_m2_abort_requested=false;
        s_m2_scan_active=false;
        m2_catalog_clear();
        s_m2_scan_failed=false;
        s_m2_scan_finishing=false;
        if(s_m2_restart_requested) {
            s_m2_restart_requested=false;
            m2_scan_start(s_m2_restart_path);
        }
        return;
    }

    if(!s_m2_scan_active)return;
    /* Reclaim a stopped MOD playlist before allocating an NTP browser. */
    if(s_m2_ntp_catalog && mod_audio_idle_catalog_release_pending())return;
    if(s_m2_scan_finishing) {
        if(!s_m2_scan_opened) {
            m2_scan_finalize();
            return;
        }
        memset(&s_m2_fs_job,0,sizeof(s_m2_fs_job));
        s_m2_fs_job.op=FSOP_MEDIA_LIST_CLOSE;
        if(disk_fs_try_submit(&s_m2_fs_job))
            s_m2_fs_stage=M2_FS_CLOSE;
        return;
    }

    memset(&s_m2_fs_job,0,sizeof(s_m2_fs_job));
    if(!s_m2_scan_opened) {
        s_m2_fs_job.op=FSOP_MEDIA_LIST_OPEN;
        s_m2_fs_job.path=s_m2_scan_path;
        if(disk_fs_try_submit(&s_m2_fs_job))
            s_m2_fs_stage=M2_FS_OPEN;
    } else {
        s_m2_fs_job.op=FSOP_MEDIA_LIST_NEXT;
        if(disk_fs_try_submit(&s_m2_fs_job))
            s_m2_fs_stage=M2_FS_NEXT;
    }
}

static uint8_t m2_dir_next(void)
{
    if(s_m2_scan_active || s_m2_fs_stage!=M2_FS_NONE ||
       s_m2_abort_requested)return MEDIA_RESULT_M2_RETRY;
    if(s_m2_scan_failed)return MEDIA_RESULT_M2_FS;
    if(!s_m2_directory_open)return MEDIA_RESULT_M2_NOT_OPEN;
    if(s_m2_catalog_next>=s_m2_catalog_count)
        return MEDIA_RESULT_M2_EOF;
    const m2_browser_entry_t *entry=&s_m2_catalog[s_m2_catalog_next++];
    const char *name=m2_entry_name(entry);
    const size_t n=strlen(name);
    m2_reply_reset();
    m2_reply_byte((uint8_t)(n+1u));
    m2_reply_byte(entry->is_dir?1u:0u);
    for(size_t i=0;i<n;i++)m2_reply_byte((uint8_t)name[i]);
    return MEDIA_RESULT_OK;
}

static uint8_t m2_dir_close(void)
{
    m2_scan_abort(false,NULL);
    return MEDIA_RESULT_OK;
}

/* Apple 80-column picker can navigate backward via the sorted RAM catalog
 * without reopening or rescanning a directory. Offset is little endian. */
static uint8_t m2_dir_seek(void)
{
    const bool valid=s_m2_armed && !s_m2_req_overflow && s_m2_req_len==2u;
    s_m2_armed=false;
    if(!valid)return MEDIA_RESULT_M2_BAD_PATH;
    if(s_m2_scan_active || s_m2_fs_stage!=M2_FS_NONE ||
       s_m2_abort_requested)return MEDIA_RESULT_M2_RETRY;
    if(s_m2_scan_failed)return MEDIA_RESULT_M2_FS;
    if(!s_m2_directory_open)return MEDIA_RESULT_M2_NOT_OPEN;
    const unsigned offset=(unsigned)s_m2_req[0] |
                          ((unsigned)s_m2_req[1]<<8);
    if(offset>s_m2_catalog_count)return MEDIA_RESULT_M2_BAD_PATH;
    s_m2_catalog_next=offset;
    return MEDIA_RESULT_OK;
}
static uint8_t m2_play_or_start(bool jukebox)
{
    const char *path=m2_path();
    s_m2_armed=false;
    if(!path)return MEDIA_RESULT_M2_BAD_PATH;
    const bool accepted=jukebox ?
          mod_audio_jukebox_start_from_file(path):mod_audio_choose(path);
    return accepted ? MEDIA_RESULT_OK:MEDIA_RESULT_M2_BAD_PATH;
}

/* Read exactly the same generation-stable identity already published for
 * the MCU MOD console. No FatFS calls, extra HxCMOD work or SPI6 audio
 * interference. The response is a bounded M2 FIFO frame, never a guess
 * from the currently selected Apple-side directory entry. */
static uint8_t m2_now_playing(void)
{
    mod_now_playing_t now;
    if(!mod_now_playing_snapshot(&now))
        return MEDIA_RESULT_M2_RETRY;
    const char *basename=now.path;
    if(now.active) {
        const char *slash=strrchr(now.path,'/');
        if(slash)basename=slash+1;
    }
    char prefix[12];
    unsigned prefix_len=0u;
    if(now.active && now.channels>0u && now.channels<=99u) {
        const int len=snprintf(prefix,sizeof(prefix),"[%uCH] ",now.channels);
        if(len>0 && (unsigned)len<sizeof(prefix))prefix_len=(unsigned)len;
    }
    size_t n=0u;
    if(now.active)
        while(n+prefix_len<M2_NOWPLAY_MAX && basename[n])++n;
    m2_reply_reset();
    m2_reply_byte((uint8_t)(n+prefix_len+1u)); /* unchanged frame ABI */
    m2_reply_byte(now.active?1u:0u);
    for(unsigned i=0;i<prefix_len;i++)m2_reply_byte((uint8_t)prefix[i]);
    for(size_t i=0;i<n;i++) {
        const unsigned char c=(unsigned char)basename[i];
        m2_reply_byte(c>=32u && c<=126u ? c:(uint8_t)'?');
    }
    return MEDIA_RESULT_OK;
}

static void mb_log_status(void)
{
    if(!s_info.online){
        osd_log("M1 SLOT3 $C0B0-BF: FPGA NOT FOUND");
        return;
    }
    osd_log("M1 ROMLESS SLOT3: PROTO1 READY=%u",
            (unsigned)(s_info.flags & MB_F_READY));
    osd_log("M1 A2 RD=%u WR=%u RX=%u FREE=%u",
            (unsigned)s_info.apple_reads,
            (unsigned)s_info.apple_writes,
            (unsigned)s_info.queued,(unsigned)s_info.free_bytes);
    osd_log("M1 CMD=%02X SEQ=%02X ACK=%02X RC=%02X",
            (unsigned)s_info.command,(unsigned)s_info.sequence,
            (unsigned)s_info.acknowledged,(unsigned)s_info.result);
    osd_log("M1 BYTES=%lu XOR=%02X OVF=%u",
            (unsigned long)s_received,(unsigned)s_xor,
            (unsigned)s_info.overflows);
}

#ifdef A2_SMM_ENABLED
static void smm_log_r1(const smm_stage_info_t *st){
    osd_log("SMM R1 BIT5HI=%lu LO=%lu OTHER=%lu",(unsigned long)st->bit5_high,(unsigned long)st->bit5_low,(unsigned long)st->other_bits);
    if(st->first_bad_addr)
        osd_log("SMM R1 FIRST=%06lX EXP=%02X GOT=%02X XOR=%02X",(unsigned long)st->first_bad_addr,(unsigned)st->first_bad_expected,(unsigned)st->first_bad_actual,(unsigned)(st->first_bad_expected^st->first_bad_actual));
    if(st->scan_bad_end)
        osd_log("SMM R1 SCAN PREFIX=%lu EXP=%08lX GOT=%08lX",(unsigned long)st->scan_bad_end,(unsigned long)st->scan_bad_expected,(unsigned long)st->scan_bad_actual);
    if(st->scan_full_bad_end)
        osd_log("SMM R1 FULL PREFIX=%lu EXP=%08lX GOT=%08lX",(unsigned long)st->scan_full_bad_end,(unsigned long)st->scan_full_bad_expected,(unsigned long)st->scan_full_bad_actual);
}
static void smm_log_fault_info(const smm_stage_info_t *p){
    const smm_stage_info_t st=*p;
    osd_log("SMM FAULT=%u RX=%lu",(unsigned)st.fault_reason,(unsigned long)st.received);
    osd_log("SMM ADDR=%06lX EXP=%02X GOT=%02X",(unsigned long)st.fault_addr,(unsigned)st.fault_expected,(unsigned)st.fault_actual);
    osd_log("SMM BURST W=%lu R=%lu",(unsigned long)st.burst_write_bytes,(unsigned long)st.burst_read_bytes);
    osd_log("SMM FALLBACK W=%lu R=%lu",(unsigned long)st.burst_write_fallbacks,(unsigned long)st.burst_read_fallbacks);
    osd_log("SMM RETRIES=%lu OVF=%u/%u",(unsigned long)st.read_retries,(unsigned)s_info.overflows,(unsigned)s_ntp_overflow_start);
    smm_log_r1(p);
}
static void smm_log_fault(void){const smm_stage_info_t st=smm_ntp_info();smm_log_fault_info(&st);}
/* Flush only data owned by this receiving allocation. A fault discards
 * pending bytes; abort/new begin clear the accumulator. */
static bool smm_flush_pending(void){
    uint16_t n=s_smm_pending_len;
    s_smm_pending_len=0;
    if(!n)return true;
    if(!smm_ntp_push(s_smm_pending,n)){smm_log_fault();return false;}
    return true;
}
static void smm_append(const uint8_t *src,uint16_t n){
    const smm_stage_info_t st=smm_ntp_info();
    if(st.state!=SMM_STAGE_RECEIVING)return;
    if(st.received>st.region.size || s_smm_pending_len>st.region.size-st.received ||
       n>st.region.size-st.received-s_smm_pending_len){
        s_smm_pending_len=0;smm_ntp_fault();smm_log_fault();return;
    }
    while(n){
        uint16_t k=(uint16_t)(sizeof s_smm_pending-s_smm_pending_len);
        if(k>n)k=n;
        memcpy(s_smm_pending+s_smm_pending_len,src,k);
        s_smm_pending_len+=k;src+=k;n-=k;
        if(s_smm_pending_len==sizeof s_smm_pending && !smm_flush_pending())return;
    }
}
#endif
static void mb_drain(uint16_t remaining)
{
    while(remaining){
        const uint16_t n=(remaining>MB_RX_CHUNK)?MB_RX_CHUNK:remaining;
        // XFER7 stream read pops n Apple bytes, one per read strobe.
        fpga_spi_xfer_read(MEDIA_SPACE,0,s_rx,n);
#ifdef A2_SMM_ENABLED
#ifdef A2_NTP_DIRECT
        if(ntp_direct_active())s_direct_bad=true;
        else
#endif
        if(smm_ntp_info().state==SMM_STAGE_RECEIVING || smm_ntp_info().state==SMM_STAGE_FAULT){
            if(smm_ntp_info().state==SMM_STAGE_RECEIVING)smm_append(s_rx,n);
        } else
#endif
        if(s_test_active){
            for(uint16_t j=0;j<n;j++)s_xor^=s_rx[j];
            s_received+=(uint32_t)n;
        } else if(s_m2_armed) {
            for(uint16_t j=0;j<n;j++) {
                if(s_m2_req_len<sizeof(s_m2_req))
                    s_m2_req[s_m2_req_len++]=s_rx[j];
                else
                    s_m2_req_overflow=true;
            }
        }
        remaining-=n;
    }
}

#ifdef A2_NTP_DIRECT
/* These predicates exactly mirror the original 6502 sample validator:
 * nonideal resident samples need eight trailing zero stop bytes;
 * ideal resident samples and type9 prefixes through loop end must be
 * zero-free. Type8 requires no content predicate. Header/extent checks
 * remain with the native player. Do not mutate or pin the staged region. */
static uint32_t wave_u24(const uint8_t *p){
    return (uint32_t)p[0]|((uint32_t)p[1]<<8)|((uint32_t)p[2]<<16);
}
static uint8_t wave_begin(void){
    bool armed=s_m2_armed && !s_m2_req_overflow && s_m2_req_len==7u;
    s_m2_armed=false;
    const smm_stage_info_t st=smm_ntp_info();
    if(!s_m2_hw || st.state!=SMM_STAGE_READY || !st.scan_verified)
        return MEDIA_RESULT_SMM_BUSY;
#ifdef A2_SMM_STREAM
    if(smm_stream_bound())return MEDIA_RESULT_SMM_BUSY;
#endif
    if(!armed || s_m2_req[6]>1u)return MEDIA_RESULT_M2_BAD_PATH;
    uint32_t pos=wave_u24(s_m2_req),len=wave_u24(s_m2_req+3);
    if(!len || pos>=st.region.size || len>st.region.size-pos ||
       (!s_m2_req[6] && len<8u))return MEDIA_RESULT_LENGTH;
    s_wave_nonzero=s_m2_req[6]!=0u;
    s_wave_pos=s_wave_nonzero?pos:pos+len-8u;
    s_wave_end=pos+len;s_wave_handle=st.region.handle;s_wave_crc=st.crc;
    s_wave_active=true;s_wave_ranges++;
    return MEDIA_RESULT_OK;
}
static uint8_t wave_step(void){
    const smm_stage_info_t st=smm_ntp_info();
    if(!s_wave_active)return MEDIA_RESULT_NO_BEGIN;
    if(st.state!=SMM_STAGE_READY || !st.scan_verified ||
       st.region.handle!=s_wave_handle || st.crc!=s_wave_crc){
        s_wave_active=false;return MEDIA_RESULT_SMM_VERIFY;
    }
    uint8_t b[SMM_NTP_READ_MAX];
    /* 4KiB maximum per command. Use the established bytewise read path,
     * not an unverified fast burst mode. Each read yields the SPI mutex. */
    for(unsigned budget=4096u;budget && s_wave_pos<s_wave_end;){
        uint32_t left=s_wave_end-s_wave_pos;
        uint16_t n=left<sizeof b?(uint16_t)left:(uint16_t)sizeof b;
        if(n>budget)n=(uint16_t)budget;
        if(smm_ntp_read(s_wave_pos,b,n)!=n){
            s_wave_active=false;return MEDIA_RESULT_SMM_VERIFY;
        }
        for(unsigned i=0;i<n;i++)if((b[i]!=0u)!=s_wave_nonzero){
            osd_log("NTP WAVE FAIL OFF=%06lX MODE=%u",
                    (unsigned long)(s_wave_pos+i),(unsigned)s_wave_nonzero);
            s_wave_active=false;return MEDIA_RESULT_SMM_VERIFY;
        }
        s_wave_pos+=n;s_wave_bytes+=n;budget-=n;
    }
    if(s_wave_pos<s_wave_end)return MEDIA_RESULT_OK;
    s_wave_active=false;return MEDIA_RESULT_SMM_DONE;
}
#endif
#ifdef A2_NTP_DIRECT
/* Host must own DOC, halt ALL oscillators, leave the stream gate off,
 * and stop any competing native writers before requesting this operation.
 * Both requested and actual audio mode are checked at every slice.
 * This is a cooperative diagnostic, not a hardware-enforced DOC lock.
 * Fixed bank0 aperture; never accept physical destination addresses. */
static bool copy_native_mode(void){
    const uint8_t req=fpga_spi_reg_read(0x6fu),active=fpga_spi_reg_read(0x6bu);
    const bool ok=(req&0xfcu)==0xa0u && (active&0xfcu)==0xd0u &&
           (req&2u) && (req&3u)==(active&3u);
    if(!ok)osd_log("NTP R2 MODE REQ=%02X ACTIVE=%02X",(unsigned)req,(unsigned)active);
    return ok;
}
static uint8_t copy_begin(void){
    const bool armed=s_m2_armed && !s_m2_req_overflow && s_m2_req_len==7u;
    s_m2_armed=false;
    const smm_stage_info_t st=smm_ntp_info();
    if(!s_m2_hw || st.state!=SMM_STAGE_READY || !st.scan_verified ||
       !copy_native_mode()){
        osd_log("NTP R2 COPY BEGIN STATE=%u SCAN=%u HW=%u",st.state,st.scan_verified,(unsigned)s_m2_hw);
        return MEDIA_RESULT_SMM_BUSY;
    }
    if(!armed){
        osd_log("NTP R2 COPY ARM LEN=%u OVF=%u",s_m2_req_len,(unsigned)s_m2_req_overflow);
        return MEDIA_RESULT_M2_BAD_PATH;
    }
    const uint32_t src=wave_u24(s_m2_req);
    const uint32_t len=mb_u16(s_m2_req+3),dst=mb_u16(s_m2_req+5);
    /* NTP resident instruments are <=32768 bytes, start on 256B page.
     * Their exact window/overlap checks were performed by the host. */
    if(!len || len>32768u || src>=st.region.size || len>st.region.size-src ||
       (dst&255u) || len>65536u-dst){
        osd_log("NTP R2 COPY BOUNDS SRC=%06lX LEN=%lu DST=%04lX",
                (unsigned long)src,(unsigned long)len,(unsigned long)dst);
        return MEDIA_RESULT_LENGTH;
    }
    s_copy_pos=src;s_copy_end=src+len;s_copy_dest=(uint16_t)dst;
    s_copy_handle=st.region.handle;s_copy_crc=st.crc;
    s_copy_active=true;s_copy_ranges++;
    osd_log("NTP R2 COPY START N=%lu SRC=%06lX LEN=%lu DST=%04lX",
            (unsigned long)s_copy_ranges,(unsigned long)src,(unsigned long)len,(unsigned long)dst);
    return MEDIA_RESULT_OK;
}
/* A4R5: forensic reads only. Reuse the two copy buffers; no allocation
 * or recovery write. IDX is relative to the original <=32-byte frame.
 * Probe the suspect byte before SD traffic can change the timing state. */
static void r5_source_probe(uint32_t off,uint16_t n,unsigned idx,
                            uint8_t *a,uint8_t *b,uint32_t base)
{
    const uint8_t va=a[idx],vb=b[idx];
    unsigned ca=0,cb=0,other=0,shorts=0,mask=0;
    uint8_t v=0;
    for(unsigned j=0;j<32u;j++){
        if(smm_ntp_read(off+idx,&v,1u)!=1u){shorts++;continue;}
        mask|=(unsigned)(v^va);
        if(v==va)ca++;else if(v==vb)cb++;else other++;
    }
    osd_log("NTP R5 SINGLE A=%u B=%u OTHER=%u SHORT=%u",ca,cb,other,shorts);
    osd_log("NTP R5 SINGLE XOR_A=%02X PHYS=%06lX",mask,(unsigned long)(base+off+idx));
    /* Reopen and read the full original frame twice. File size and region
     * handle must still match; identical size is not proof of identity. */
    if(!ntp_direct_reference(off,a,n) || !ntp_direct_reference(off,b,n)){
        osd_log("NTP R5 SD UNAVAILABLE");return;
    }
    if(memcmp(a,b,n)){
        osd_log("NTP R5 SD UNSTABLE A=%02X B=%02X",(unsigned)a[idx],(unsigned)b[idx]);return;
    }
    osd_log("NTP R5 SD OFF=%06lX BYTE=%02X MATCH=%c",
            (unsigned long)(off+idx),(unsigned)a[idx],
            a[idx]==va?'A':a[idx]==vb?'B':'?');
    unsigned bad=0,xorbits=0;
    if(smm_ntp_read(off,b,n)==n){
        for(unsigned j=0;j<n;j++)if(a[j]!=b[j]){bad++;xorbits|=a[j]^b[j];}
        osd_log("NTP R5 BYTEWISE BAD=%u XOR=%02X VAL=%02X",bad,xorbits,(unsigned)b[idx]);
    }else osd_log("NTP R5 BYTEWISE SHORT");
#ifdef A2_SMM_BURST
    bad=xorbits=0;
    fpga_spi_smm_burst_read(base+off,b,n);
    for(unsigned j=0;j<n;j++)if(a[j]!=b[j]){bad++;xorbits|=a[j]^b[j];}
    osd_log("NTP R5 BURST BAD=%u XOR=%02X VAL=%02X",bad,xorbits,(unsigned)b[idx]);
#else
    osd_log("NTP R5 BURST DISABLED");
#endif
}
static uint8_t copy_step(void){
    const smm_stage_info_t st=smm_ntp_info();
    if(!s_copy_active){osd_log("NTP R2 COPY STEP INACTIVE");return MEDIA_RESULT_NO_BEGIN;}
    s_diag_copy_steps++;
    if(st.state!=SMM_STAGE_READY || !st.scan_verified ||
       st.region.handle!=s_copy_handle || st.crc!=s_copy_crc || !copy_native_mode()){
        osd_log("NTP R2 COPY GUARD STATE=%u SCAN=%u HANDLE=%u CRC=%08lX",
                st.state,st.scan_verified,(unsigned)(st.region.handle==s_copy_handle),(unsigned long)st.crc);
        s_copy_active=false;return MEDIA_RESULT_SMM_VERIFY;
    }
    const uint32_t start=smm_now_ms();
    uint8_t b[SMM_NTP_READ_MAX],got[SMM_NTP_READ_MAX];
    /* Existing conservative bytewise SPACE1 path, not experimental
     * 512-byte fast SPI. Bound each call to 1024 bytes; verify every
     * write against two source reads before publishing completion. */
    for(unsigned budget=1024u;budget && s_copy_pos<s_copy_end;){
        uint32_t left=s_copy_end-s_copy_pos;
        uint16_t n=left<sizeof b?(uint16_t)left:sizeof b;
        if(n>budget)n=(uint16_t)budget;
        const uint16_t nr1=smm_ntp_read(s_copy_pos,b,n);
        const uint16_t nr2=nr1==n?smm_ntp_read(s_copy_pos,got,n):0;
        if(nr1!=n || nr2!=n){
            osd_log("NTP R2 SRC SHORT OFF=%06lX WANT=%u R1=%u R2=%u",
                    (unsigned long)s_copy_pos,(unsigned)n,(unsigned)nr1,(unsigned)nr2);
            s_copy_active=false;return MEDIA_RESULT_SMM_VERIFY;
        }
        if(memcmp(b,got,n)){
            unsigned i=0;while(i<n && b[i]==got[i])i++;
            osd_log("NTP R2 SRC MISMATCH OFF=%06lX A=%02X B=%02X",
                    (unsigned long)(s_copy_pos+i),(unsigned)b[i],(unsigned)got[i]);
            uint8_t fresh=0;
            uint16_t nr=smm_ntp_read(s_copy_pos+i,&fresh,1u);
            osd_log("NTP R3 SRC HZ=%lu IDX=%u XOR=%02X FRESH=%02X N=%u",
                    (unsigned long)fpga_spi_clock_hz(),i,(unsigned)(b[i]^got[i]),
                    (unsigned)fresh,(unsigned)nr);
            osd_log("NTP R4 ADMISSION=%02X",(unsigned)__atomic_load_n(&s_r4_admission,__ATOMIC_ACQUIRE));
            r5_source_probe(s_copy_pos,n,i,b,got,st.region.base);
            /* Diagnostic only: neither repeated reads nor majority vote
             * establish the true value. Continue to abort before write. */
            s_copy_active=false;return MEDIA_RESULT_SMM_VERIFY;
        }
        if(!copy_native_mode()){
            osd_log("NTP R2 COPY BEFORE WRITE OFF=%06lX",(unsigned long)s_copy_pos);
            s_copy_active=false;return MEDIA_RESULT_SMM_VERIFY;
        }
        const uint32_t dst=0x040000u+s_copy_dest;
        fpga_spi_xfer_write(FPGA_SPACE_SDRAM,dst,b,n);
        fpga_spi_xfer_read(FPGA_SPACE_SDRAM,dst,got,n);
        /* Same bounded read-only recovery as smm_ntp_push. Never rewrite
         * a suspect destination; distinguish transient readback from a
         * persistent mismatch. Mode guards remain fail-closed. */
        if(!copy_native_mode()){
            osd_log("NTP COPY MODE LOST DST=%06lX",(unsigned long)dst);
            s_copy_active=false;return MEDIA_RESULT_SMM_VERIFY;
        }
        if(memcmp(b,got,n)){
            unsigned i=0;while(i<n && b[i]==got[i])i++;
            osd_log("NTP COPY RETRY SRC=%06lX DST=%06lX EXP=%02X GOT=%02X",
                    (unsigned long)(s_copy_pos+i),(unsigned long)(dst+i),
                    (unsigned)b[i],(unsigned)got[i]);
            for(unsigned attempt=0;attempt<2 && memcmp(b,got,n);attempt++){
                if(!copy_native_mode()){
                    s_copy_active=false;return MEDIA_RESULT_SMM_VERIFY;
                }
                s_copy_retries++;
                fpga_spi_xfer_read(FPGA_SPACE_SDRAM,dst,got,n);
            }
            if(memcmp(b,got,n)){
                i=0;while(i<n && b[i]==got[i])i++;
                osd_log("NTP COPY FAIL SRC=%06lX DST=%06lX EXP=%02X GOT=%02X",
                        (unsigned long)(s_copy_pos+i),(unsigned long)(dst+i),
                        (unsigned)b[i],(unsigned)got[i]);
                s_copy_active=false;return MEDIA_RESULT_SMM_VERIFY;
            }
            /* Confirm recovered bytes with another independent frame. */
            fpga_spi_xfer_read(FPGA_SPACE_SDRAM,dst,got,n);
            if(memcmp(b,got,n) || !copy_native_mode()){
                osd_log("NTP COPY UNSTABLE DST=%06lX",(unsigned long)dst);
                s_copy_active=false;return MEDIA_RESULT_SMM_VERIFY;
            }
        }
        s_copy_pos+=n;s_copy_dest=(uint16_t)(s_copy_dest+n);
        s_copy_bytes+=n;budget-=n;
    }
    s_copy_ms+=smm_now_ms()-start;
    if(s_copy_pos<s_copy_end)return MEDIA_RESULT_OK;
    s_copy_active=false;
    osd_log("NTP R2 COPY DONE N=%lu B=%lu STEPS=%lu RETRY=%lu",
            (unsigned long)s_copy_ranges,(unsigned long)s_copy_bytes,
            (unsigned long)s_diag_copy_steps,(unsigned long)s_copy_retries);
    return MEDIA_RESULT_SMM_DONE;
}
#endif
static uint8_t mb_handle_cmd(uint8_t cmd)
{
#if defined(A2_SMM_ENABLED) && defined(A2_NTP_DIRECT)
    if(smm_diag_active())return MEDIA_RESULT_SMM_BUSY;
#endif
#ifdef A2_NTP_DIRECT
    if(cmd==MEDIA_CMD_NTP_DIAG_CAPS)return s_m2_hw?0x5au:MEDIA_RESULT_M2_OLD_FPGA;
    if(cmd==MEDIA_CMD_NTP_DIAG_HW){
        const uint32_t a=s_info.expected_len;
        osd_log("NTP R2 HOST HW FLAGS=%02X WANTSEQ=%02X ACK=%02X GLU=%02X",
                (unsigned)(a&255u),(unsigned)((a>>8)&255u),
                (unsigned)((a>>16)&255u),(unsigned)(a>>24));
        return MEDIA_RESULT_OK;
    }
    if(cmd==MEDIA_CMD_NTP_DIAG_HOST){
        uint32_t a=s_info.expected_len;
        osd_log("NTP R2 HOST STAGE=%02X INST=%02X CMD=%02X RC=%02X",
                (unsigned)(a&255u),(unsigned)((a>>8)&255u),
                (unsigned)((a>>16)&255u),(unsigned)(a>>24));
        osd_log("NTP R2 MB SEQ=%02X ACK=%02X FLAGS=%02X LAST=%02X/%02X/%02X",
                (unsigned)s_info.sequence,(unsigned)s_info.acknowledged,(unsigned)s_info.flags,
                (unsigned)s_diag_last_cmd,(unsigned)s_diag_last_seq,(unsigned)s_diag_last_rc);
        return MEDIA_RESULT_OK;
    }
    if(cmd==MEDIA_CMD_NTP_COPY_CAPS)return s_m2_hw?0x59u:MEDIA_RESULT_M2_OLD_FPGA;
    if(s_copy_active){
        if(cmd==MEDIA_CMD_NTP_COPY_STEP)return copy_step();
        if(cmd==MEDIA_CMD_SMM_ABORT || cmd==MEDIA_CMD_SMM_UNBIND)s_copy_active=false;
        else return MEDIA_RESULT_SMM_BUSY;
    }
    if(cmd==MEDIA_CMD_NTP_WAVE_CAPS)return s_m2_hw?0x58u:MEDIA_RESULT_M2_OLD_FPGA;
    if(s_wave_active){
        if(cmd==MEDIA_CMD_NTP_WAVE_STEP)return wave_step();
        if(cmd==MEDIA_CMD_SMM_ABORT)s_wave_active=false;
        else return MEDIA_RESULT_SMM_BUSY;
    }
    if(cmd==MEDIA_CMD_NTP_DIRECT_CAPS)return s_m2_hw?0x56u:MEDIA_RESULT_M2_OLD_FPGA;
    if(cmd==MEDIA_CMD_NTP_DIRECT_START){
        if(!s_m2_hw || s_test_active || s_m2_scan_active ||
           s_m2_fs_stage!=M2_FS_NONE || ntp_direct_active() || s_r6_cancel_pending ||
           smm_ntp_info().state!=SMM_STAGE_IDLE)return MEDIA_RESULT_SMM_BUSY;
        const char *p=m2_path();
        s_m2_armed=false;
        if(!p || !p[0])return MEDIA_RESULT_M2_BAD_PATH;
        if(!r4_ntp_enter()){
            osd_log("NTP R7 MEDIA BUSY: RETRY SAME SONG");
            return MEDIA_RESULT_SMM_BUSY;
        }
        if(!ntp_direct_begin(s_info.expected_len,p)){
            if(!ntp_direct_active())r4_ntp_leave();
            else{s_r6_cancel_pending=true;s_r6_cancel_ms=smm_now_ms();}
            osd_log("NTP DIRECT OPEN E=%u",(unsigned)ntp_direct_error());
            return MEDIA_RESULT_M2_FS;
        }
        s_ntp_overflow_start=s_info.overflows;s_smm_pending_len=0;
        s_direct_bad=s_r6_cancel_pending=false;
        s_direct_last_ms=s_direct_start_ms=smm_now_ms();
        s_diag_commands=s_diag_errors=s_diag_copy_steps=0;
        s_diag_overflows=s_info.overflows;s_diag_phase=0;
        s_diag_last_cmd=s_diag_last_seq=s_diag_last_rc=0;
        osd_log("NTP R2 BEGIN OVF=%u",(unsigned)s_info.overflows);
        osd_log("NTP R3 SPI HZ=%lu",(unsigned long)fpga_spi_clock_hz());
        osd_log("NTP DIRECT BEGIN %lu SRC=%lu",(unsigned long)smm_ntp_info().region.size,(unsigned long)s_info.expected_len);
        return MEDIA_RESULT_OK;
    }
    if(cmd==MEDIA_CMD_NTP_DIRECT_STEP){
        if(!ntp_direct_active())return MEDIA_RESULT_NO_BEGIN;
        s_direct_last_ms=smm_now_ms();
        if(s_direct_bad || s_r6_cancel_pending){
            if(ntp_direct_cancel()){s_r6_cancel_pending=false;r4_ntp_leave();}
            else{s_r6_cancel_pending=true;s_r6_cancel_ms=smm_now_ms();}
            return MEDIA_RESULT_SMM_VERIFY;
        }
        int rc=ntp_direct_step();
        if(rc<0){
            if(!ntp_direct_active())r4_ntp_leave();
            else{s_r6_cancel_pending=true;s_r6_cancel_ms=smm_now_ms();}
            osd_log("NTP DIRECT E=%u",(unsigned)ntp_direct_error());
            smm_log_fault_info(ntp_direct_fault_info());
            return MEDIA_RESULT_SMM_VERIFY;
        }
        if(rc){
            s_phase_ms=smm_now_ms();s_wave_bytes=s_wave_ranges=0;
            s_read_bytes=s_read_ms=s_copy_bytes=s_copy_ranges=s_copy_ms=s_copy_retries=0;
            const smm_stage_info_t done=smm_ntp_info();
            osd_log("NTP DIRECT PASS %lu CRC=%08lX MS=%lu",(unsigned long)done.received,(unsigned long)done.crc,(unsigned long)(smm_now_ms()-s_direct_start_ms));
            osd_log("NTP R2 STAGE RETRY=%lu WFALL=%lu RFALL=%lu",
                    (unsigned long)done.read_retries,(unsigned long)done.burst_write_fallbacks,
                    (unsigned long)done.burst_read_fallbacks);
            osd_log("NTP R2 SCAN SEG=%lu FULL=%lu BURST=%lu BYTE=%lu",
                    (unsigned long)done.scan_segment_retries,(unsigned long)done.scan_full_retries,
                    (unsigned long)done.scan_burst_bytes,(unsigned long)done.scan_bytewise_bytes);
            smm_log_r1(&done);
        }
        return rc?MEDIA_RESULT_SMM_DONE:MEDIA_RESULT_OK;
    }
    if(ntp_direct_active()){
        if(cmd==MEDIA_CMD_SMM_ABORT){
            if(!ntp_direct_cancel()){
                s_r6_cancel_pending=true;s_r6_cancel_ms=smm_now_ms();
                osd_log("NTP R6 CANCEL QUEUED");
                return MEDIA_RESULT_SMM_BUSY;
            }
            s_r6_cancel_pending=false;
            r4_ntp_leave();return MEDIA_RESULT_OK;
        }
#ifdef A2_SMM_STREAM
        /* Host release often starts with UNBIND even when staging failed
         * before a lease existed. Idempotent, never free a live region. */
        if(cmd==MEDIA_CMD_SMM_UNBIND && !smm_stream_bound())
            return MEDIA_RESULT_OK;
#endif
        if(cmd!=MEDIA_CMD_SMM_QUERY)return MEDIA_RESULT_SMM_BUSY;
    }
#endif
#ifdef A2_SMM_ENABLED
    /* ACKs for checkpoint/query/commit describe physically verified data,
     * never bytes still waiting in the input buffer. */
    if((cmd==MEDIA_CMD_SMM_CHECK || cmd==MEDIA_CMD_SMM_COMMIT || cmd==MEDIA_CMD_SMM_QUERY || cmd==MEDIA_CMD_SMM_GENERATE) &&
       smm_ntp_info().state==SMM_STAGE_RECEIVING && !smm_flush_pending())
        return MEDIA_RESULT_SMM_VERIFY;
    const smm_stage_info_t st=smm_ntp_info();
    /* Staging owns the inbound FIFO until commit/abort. Do not allow
     * legacy commands to reinterpret or clear a partial upload. */
    if((st.state==SMM_STAGE_RECEIVING||st.state==SMM_STAGE_FAULT) &&
       cmd!=MEDIA_CMD_SMM_COMMIT && cmd!=MEDIA_CMD_SMM_ABORT &&
       cmd!=MEDIA_CMD_SMM_QUERY && cmd!=MEDIA_CMD_SMM_CAPS &&
       cmd!=MEDIA_CMD_SMM_CHECK && cmd!=MEDIA_CMD_SMM_GENERATE && cmd!=MEDIA_CMD_SMM_UNBIND)return MEDIA_RESULT_SMM_BUSY;
#endif
    switch(cmd){
#ifdef A2_SMM_ENABLED
#ifdef A2_SMM_STREAM
    case MEDIA_CMD_SMM_STREAM_CAPS:return s_m2_hw?0x55u:MEDIA_RESULT_M2_OLD_FPGA;
    case MEDIA_CMD_SMM_BIND:
        if(!smm_stream_bind(s_info.expected_len)){
            osd_log("SMM BIND E=%02X HW=%02X",(unsigned)smm_stream_bind_error(),(unsigned)smm_stream_bind_status());
            osd_log("SMM CRC %08lX EXP %08lX",(unsigned long)st.crc,(unsigned long)s_info.expected_len);
            return MEDIA_RESULT_SMM_VERIFY;
        }
        osd_log("SMM DOC LEASE BASE=%06lX SIZE=%lu",(unsigned long)st.region.base,(unsigned long)st.region.size);
        return MEDIA_RESULT_OK;
    case MEDIA_CMD_SMM_UNBIND:
        if(!smm_stream_unbind())return MEDIA_RESULT_SMM_BUSY;
        osd_log("SMM DOC LEASE RELEASED");return MEDIA_RESULT_OK;
#endif
    case MEDIA_CMD_SMM_CAPS:return s_m2_hw?0x53u:MEDIA_RESULT_M2_OLD_FPGA;
    case MEDIA_CMD_SMM_BEGIN:
        if(!s_m2_hw||s_test_active||s_m2_armed||s_info.queued||
           s_info.overflows==UINT16_MAX||st.state!=SMM_STAGE_IDLE)return MEDIA_RESULT_SMM_BUSY;
        if(!smm_ntp_begin(s_info.expected_len)){
            smm_stats_t m;smm_snapshot(&m,NULL);
            osd_log("SMM NOMEM REQ=%lu FREE=%lu MAX=%lu",(unsigned long)s_info.expected_len,(unsigned long)m.free_bytes,(unsigned long)m.largest);
            return MEDIA_RESULT_SMM_NOMEM;
        }
        s_ntp_overflow_start=s_info.overflows;
        s_smm_pending_len=0;
        s_smm_begin_ms=smm_now_ms();s_smm_scan_started=false;
        osd_log("SMM NTP BEGIN %lu",(unsigned long)s_info.expected_len);
        return MEDIA_RESULT_OK;
    case MEDIA_CMD_SMM_CHECK:
        if(s_info.overflows!=s_ntp_overflow_start)smm_ntp_fault();
        if(smm_ntp_info().state!=SMM_STAGE_RECEIVING || st.received!=s_info.expected_len){smm_ntp_fault();smm_log_fault();return MEDIA_RESULT_SMM_VERIFY;}
        return MEDIA_RESULT_OK;
    case MEDIA_CMD_SMM_GENERATE: {
        if(s_info.overflows!=s_ntp_overflow_start)smm_ntp_fault();
        int rc=smm_ntp_generate_step();
        if(rc<0){smm_log_fault();return MEDIA_RESULT_SMM_VERIFY;}
        return rc?MEDIA_RESULT_SMM_DONE:MEDIA_RESULT_OK;
    }
    case MEDIA_CMD_SMM_SCAN: {
#ifdef A2_SMM_STREAM
        if(smm_stream_bound())return MEDIA_RESULT_SMM_BUSY;
#endif
        if(!s_smm_scan_started){s_smm_scan_ms=smm_now_ms();s_smm_scan_started=true;}
        int rc=smm_ntp_scan_step();
        if(rc<0){smm_log_fault();return MEDIA_RESULT_SMM_VERIFY;}
        if(rc){
            const smm_stage_info_t done=smm_ntp_info();
            uint32_t now=smm_now_ms();
            osd_log("SMM SCAN BURST=%lu BYTE=%lu",(unsigned long)done.scan_burst_bytes,(unsigned long)done.scan_bytewise_bytes);
            osd_log("SMM SCAN RETRY SEG=%lu FULL=%lu",(unsigned long)done.scan_segment_retries,(unsigned long)done.scan_full_retries);
            osd_log("SMM SCAN FRAMES B=%lu 8=%lu 16=%lu 32=%lu",(unsigned long)done.scan_frames[0],(unsigned long)done.scan_frames[1],(unsigned long)done.scan_frames[2],(unsigned long)done.scan_frames[3]);
            osd_log("SMM FULL READBACK PASS CRC=%08lX",(unsigned long)st.crc);
            osd_log("SMM MS STAGE=%lu SCAN=%lu TOTAL=%lu",(unsigned long)(s_smm_commit_ms-s_smm_begin_ms),(unsigned long)(now-s_smm_scan_ms),(unsigned long)(now-s_smm_begin_ms));
        }
        return rc?MEDIA_RESULT_SMM_DONE:MEDIA_RESULT_OK;
    }
    case MEDIA_CMD_SMM_COMMIT:
        if(s_info.overflows!=s_ntp_overflow_start)smm_ntp_fault();
        if(!smm_ntp_commit(s_info.expected_len)){
            smm_log_fault();
            osd_log("SMM VERIFY RX=%lu SIZE=%lu",(unsigned long)st.received,(unsigned long)st.region.size);
            osd_log("SMM CRC %08lX EXP %08lX",(unsigned long)st.crc,(unsigned long)s_info.expected_len);
            return MEDIA_RESULT_SMM_VERIFY;
        }
        osd_log("SMM BURST W=%lu R=%lu",(unsigned long)st.burst_write_bytes,(unsigned long)st.burst_read_bytes);
        osd_log("SMM FALLBACK W=%lu R=%lu",(unsigned long)st.burst_write_fallbacks,(unsigned long)st.burst_read_fallbacks);
        s_smm_commit_ms=smm_now_ms();
        osd_log("SMM READ RETRIES=%lu",(unsigned long)st.read_retries);
        osd_log("SMM RD FRAMES BYTE=%lu 8=%lu 16=%lu 32=%lu",(unsigned long)st.read_frames[0],(unsigned long)st.read_frames[1],(unsigned long)st.read_frames[2],(unsigned long)st.read_frames[3]);
        osd_log("SMM RD MISS 8=%lu 16=%lu 32=%lu UP=%lu",(unsigned long)st.read_misses[0],(unsigned long)st.read_misses[1],(unsigned long)st.read_misses[2],(unsigned long)st.read_promotions);
        osd_log("SMM NTP VERIFIED %lu CRC=%08lX",(unsigned long)st.received,(unsigned long)st.crc);
        return MEDIA_RESULT_OK;
    case MEDIA_CMD_SMM_ABORT:
#ifdef A2_NTP_DIRECT
        osd_log("NTP R2 END PHASE=%u COPY=%lu/%lu STEPS=%lu CMD=%lu ERR=%lu OVF=%u->%u",
                (unsigned)s_diag_phase,(unsigned long)s_copy_bytes,(unsigned long)s_copy_ranges,
                (unsigned long)s_diag_copy_steps,(unsigned long)s_diag_commands,(unsigned long)s_diag_errors,
                (unsigned)s_diag_overflows,(unsigned)s_info.overflows);
#endif
#ifdef A2_SMM_STREAM
        /* ABORT is explicit host cancellation. Drain/unpin before freeing. */
        if(smm_stream_bound() && !smm_stream_unbind())return MEDIA_RESULT_SMM_BUSY;
#endif
        if(!smm_ntp_abort())return MEDIA_RESULT_SMM_BUSY;
#ifdef A2_NTP_DIRECT
        s_r6_cancel_pending=false;
        r4_ntp_leave();
#endif
        s_smm_pending_len=0;return MEDIA_RESULT_OK;
#ifdef A2_NTP_DIRECT
    case MEDIA_CMD_NTP_COPY_BEGIN:return copy_begin();
    case MEDIA_CMD_NTP_COPY_STEP:return MEDIA_RESULT_NO_BEGIN;
    case MEDIA_CMD_NTP_WAVE_BEGIN:return wave_begin();
    case MEDIA_CMD_NTP_WAVE_STEP:return MEDIA_RESULT_NO_BEGIN;
    case MEDIA_CMD_NTP_PHASE: {
        if(st.state!=SMM_STAGE_READY || !st.scan_verified)return MEDIA_RESULT_SMM_BUSY;
        const uint32_t now=smm_now_ms();
        s_diag_phase=(uint8_t)s_info.expected_len;
        osd_log("NTP PHASE %lu MS=%lu WAVE BYTES=%lu RANGES=%lu",
                (unsigned long)s_info.expected_len,(unsigned long)(now-s_phase_ms),
                (unsigned long)s_wave_bytes,(unsigned long)s_wave_ranges);
        osd_log("NTP PHASE IO READ B=%lu MS=%lu COPY B=%lu MS=%lu RANGES=%lu",
                (unsigned long)s_read_bytes,(unsigned long)s_read_ms,
                (unsigned long)s_copy_bytes,(unsigned long)s_copy_ms,
                (unsigned long)s_copy_ranges);
        if(s_copy_ranges)osd_log("NTP COPY RETRIES=%lu",(unsigned long)s_copy_retries);
        s_read_bytes=s_read_ms=0;
        if(s_diag_phase==3u)r4_ntp_leave();
        s_phase_ms=now;return MEDIA_RESULT_OK;
    }
    case MEDIA_CMD_NTP_DIRECT_READ: {
        if(!s_m2_hw || st.state!=SMM_STAGE_READY || !st.scan_verified)
            return MEDIA_RESULT_SMM_BUSY;
        uint32_t pos=s_info.expected_len;
        if(pos>=st.region.size)return MEDIA_RESULT_LENGTH;
        uint32_t left=st.region.size-pos;
        uint8_t total=(uint8_t)(left>128u?128u:left);
        uint32_t read_start=smm_now_ms();
        uint8_t data[SMM_NTP_READ_MAX];
        m2_reply_reset();m2_reply_byte(total);
        for(unsigned sent=0;sent<total;){
            uint16_t want=(uint16_t)(total-sent);
            if(want>sizeof data)want=sizeof data;
            uint16_t n=smm_ntp_read(pos+sent,data,want);
            if(n!=want){m2_reply_reset();return MEDIA_RESULT_SMM_VERIFY;}
            for(unsigned j=0;j<n;j++)m2_reply_byte(data[j]);
            sent+=n;
        }
        s_read_bytes+=total;s_read_ms+=smm_now_ms()-read_start;
        return MEDIA_RESULT_OK;
    }
#endif
    case MEDIA_CMD_SMM_READ: {
        if(!s_m2_hw)return MEDIA_RESULT_M2_OLD_FPGA;
        m2_reply_reset();
        uint8_t data[SMM_NTP_READ_MAX];
        uint16_t n=smm_ntp_read(s_info.expected_len,data,sizeof data);
        if(!n)return MEDIA_RESULT_LENGTH;
        m2_reply_byte((uint8_t)n);
        for(uint16_t i=0;i<n;i++)m2_reply_byte(data[i]);
        return MEDIA_RESULT_OK;
    }
    case MEDIA_CMD_SMM_QUERY: {
        if(!s_m2_hw)return MEDIA_RESULT_M2_OLD_FPGA;
        m2_reply_reset();m2_reply_byte(17u);m2_reply_byte(st.state);
        uint32_t fields[4]={st.region.base,st.region.size,st.received,st.crc};
        for(unsigned i=0;i<4;i++)for(unsigned j=0;j<4;j++)m2_reply_byte((uint8_t)(fields[i]>>(8*j)));
        return MEDIA_RESULT_OK;
    }
#endif
    case MEDIA_CMD_AX_CAPS:return s_m2_hw?0x5bu:MEDIA_RESULT_M2_OLD_FPGA;
    case MEDIA_CMD_AX_SUBMIT:{
        bool ok=s_m2_armed && !s_m2_req_overflow && s_m2_req_len>0u;
        s_m2_armed=false;
        if(!s_m2_hw || !ok)return MEDIA_RESULT_LENGTH;
        return axctl_submit(s_m2_req[0],s_m2_req+1,s_m2_req_len-1)?MEDIA_RESULT_OK:MEDIA_RESULT_SMM_BUSY;
    }
    case MEDIA_CMD_AX_POLL:{
        const uint8_t *p=NULL;unsigned n=0;
        unsigned rc=axctl_result(&p,&n);
        if(rc==1)return MEDIA_RESULT_SMM_BUSY;
        m2_reply_reset();
        if(rc!=2){axctl_cancel();return MEDIA_RESULT_M2_FS;}
        m2_reply_byte((uint8_t)n);
        for(unsigned i=0;i<n;i++)m2_reply_byte(p[i]);
        axctl_cancel();return MEDIA_RESULT_OK;
    }
    case MEDIA_CMD_AX_PLAY:
        axradio_request_restart();return MEDIA_RESULT_OK;
    case MEDIA_CMD_AX_STOP:
        axradio_request(false);return MEDIA_RESULT_OK;
    case MEDIA_CMD_AX_LOCAL:
        m2_reply_reset();m2_reply_byte(1);m2_reply_byte(axradio_active()?1u:0u);return MEDIA_RESULT_OK;
    case MEDIA_CMD_PING:
        return MEDIA_RESULT_PONG;
    case MEDIA_CMD_M2_CAPS:
        return s_m2_hw ? 2u:MEDIA_RESULT_M2_OLD_FPGA;
    case MEDIA_CMD_M2_ARM:
        if(!s_m2_hw)return MEDIA_RESULT_M2_OLD_FPGA;
        m2_reply_reset();
        s_m2_req_len=0u;
        s_m2_req_overflow=false;
        s_m2_armed=true;
        return MEDIA_RESULT_OK;
    case MEDIA_CMD_M2_OPEN:
        return s_m2_hw ? m2_dir_open(false):MEDIA_RESULT_M2_OLD_FPGA;
#ifdef A2_NTP_DIRECT
    case MEDIA_CMD_NTP_DIR_CAPS:
        return s_m2_hw ? 0x57u:MEDIA_RESULT_M2_OLD_FPGA;
    case MEDIA_CMD_NTP_DIR_OPEN:
        return s_m2_hw ? m2_dir_open(true):MEDIA_RESULT_M2_OLD_FPGA;
#endif
    case MEDIA_CMD_M2_NEXT:
        return s_m2_hw ? m2_dir_next():MEDIA_RESULT_M2_OLD_FPGA;
    case MEDIA_CMD_M2_CLOSE:
        return s_m2_hw ? m2_dir_close():MEDIA_RESULT_M2_OLD_FPGA;
    case MEDIA_CMD_M2_PLAY:
        return s_m2_hw ? m2_play_or_start(false):MEDIA_RESULT_M2_OLD_FPGA;
    case MEDIA_CMD_M2_START:
        return s_m2_hw ? m2_play_or_start(true):MEDIA_RESULT_M2_OLD_FPGA;
    case MEDIA_CMD_M2_RESUME:
        return s_m2_hw && mod_audio_jukebox_resume() ?
               MEDIA_RESULT_OK:MEDIA_RESULT_NO_SONG;
    case MEDIA_CMD_M2_SOURCE:
        if(!s_m2_hw)return MEDIA_RESULT_M2_OLD_FPGA;
        m2_reply_reset();
        m2_reply_byte(1u);
        m2_reply_byte(disk_backend_is_usb()?1u:0u);
        return MEDIA_RESULT_OK;
    case MEDIA_CMD_M2_STATUS: {
        if(!s_m2_hw)return MEDIA_RESULT_M2_OLD_FPGA;
        const unsigned last=mod_audio_jukebox_last_track();
        const unsigned total=mod_audio_jukebox_count();
        m2_reply_reset();
        m2_reply_byte(5u);
        m2_reply_byte((uint8_t)mod_audio_status());
        m2_reply_byte((uint8_t)last);
        m2_reply_byte((uint8_t)(last>>8));
        m2_reply_byte((uint8_t)total);
        m2_reply_byte((uint8_t)(total>>8));
        return MEDIA_RESULT_OK;
    }
    case MEDIA_CMD_M2_NOWPLAY:
        return s_m2_hw ? m2_now_playing():MEDIA_RESULT_M2_OLD_FPGA;
    case MEDIA_CMD_M2_SEEK:
        return s_m2_hw ? m2_dir_seek():MEDIA_RESULT_M2_OLD_FPGA;
    case MEDIA_CMD_REPLAY_LAST:
        return mod_audio_replay_last()?MEDIA_RESULT_OK:
               MEDIA_RESULT_NO_SONG;
    case MEDIA_CMD_STOP:
        mod_audio_request_stop();
        return MEDIA_RESULT_OK;
    case MEDIA_CMD_JUKE_FOLDER:
        mod_audio_jukebox_from_last(false);
        return MEDIA_RESULT_OK;
    case MEDIA_CMD_JUKE_TREE:
        mod_audio_jukebox_from_last(true);
        return MEDIA_RESULT_OK;
    case MEDIA_CMD_NEXT:
        return mod_audio_next()?MEDIA_RESULT_OK:MEDIA_RESULT_NO_SONG;
    case MEDIA_CMD_PREVIOUS:
        return mod_audio_previous()?MEDIA_RESULT_OK:MEDIA_RESULT_NO_SONG;
    case MEDIA_CMD_PLAY_ONCE:
        mod_audio_set_play_once(true);
        return MEDIA_RESULT_OK;
    case MEDIA_CMD_REPEAT_ONE:
        mod_audio_set_play_once(false);
        return MEDIA_RESULT_OK;
    case MEDIA_CMD_BEGIN_TEST:
        s_received=0u;s_xor=0u;
        s_test_active=true;
        return MEDIA_RESULT_OK;
    case MEDIA_CMD_END_TEST:
        if(!s_test_active)return MEDIA_RESULT_NO_BEGIN;
        s_test_active=false;
        if(s_expected!=0u && s_received!=s_expected)
            return MEDIA_RESULT_LENGTH;
        return MEDIA_RESULT_OK;
    case MEDIA_CMD_ABORT_TEST:
        s_test_active=false;
        s_received=0u;s_xor=0u;
        return MEDIA_RESULT_OK;
    default:
        return MEDIA_RESULT_UNKNOWN;
    }
}

/* Perform exactly one bounded SPI polling service pass.
 * cmd BEGIN must execute BEFORE draining, cmd END AFTER draining. */
static bool mb_service_once(void)
{
    uint8_t s[MB_STATUS_LEN];
    fpga_spi_xfer_read(MEDIA_SPACE,MB_STATUS_ADDR,s,sizeof(s));
    if(s[0]!=0x4Du || s[1]!=0x42u || s[2]!=0x01u){
        s_info.online=false;
        return false;
    }
    s_info.online=true;
    s_m2_hw=(s[0x1d]==0x4du && s[0x1e]==0x32u);
    s_info.flags=s[3];
    s_info.command=s[4];
    s_info.free_bytes=mb_u16(s+6);
    s_info.queued=mb_u16(s+8);
    s_info.sequence=s[10];
    s_info.acknowledged=s[11];
    s_info.result=s[12];
    s_info.overflows=mb_u16(s+13);
    s_info.apple_reads=mb_u16(s+0x12);
    s_info.apple_writes=mb_u16(s+0x14);
    s_info.expected_len=mb_u32(s+0x16);

#ifdef A2_SMM_ENABLED
    if(smm_ntp_info().state==SMM_STAGE_RECEIVING && s_info.overflows!=s_ntp_overflow_start){
#ifdef A2_NTP_DIRECT
        if(ntp_direct_active())s_direct_bad=true;
        else
#endif
        {s_smm_pending_len=0;smm_ntp_fault();smm_log_fault();}
    }
#endif
    const bool cmd_pending=(s[3] & MB_F_CMD_PENDING)!=0u;
    const uint8_t cmd=s[4],seq=s[10];
    if(cmd_pending && cmd==MEDIA_CMD_BEGIN_TEST)
        s_expected=s_info.expected_len;
    if(cmd_pending && cmd==MEDIA_CMD_BEGIN_TEST){
#ifdef A2_SMM_ENABLED
        if(
#ifdef A2_NTP_DIRECT
           ntp_direct_active() ||
#endif
           smm_ntp_info().state==SMM_STAGE_RECEIVING || smm_ntp_info().state==SMM_STAGE_FAULT){
            mb_drain(s_info.queued);
            mb_write(MB_RESULT_ADDR,MEDIA_RESULT_SMM_BUSY);
            mb_write(MB_ACK_ADDR,seq);
            return true;
        }
#endif
        (void)mb_handle_cmd(cmd);
    }

    // Always empty the FIFO: a stale/aborted Apple transfer cannot block
    // another new transfer. Store only the diagnostic count and XOR in M1.
    mb_drain(s_info.queued);

    if(cmd_pending){
        const uint8_t result=(cmd==MEDIA_CMD_BEGIN_TEST)?
                              MEDIA_RESULT_OK:mb_handle_cmd(cmd);
#ifdef A2_NTP_DIRECT
        if(cmd>=MEDIA_CMD_SMM_CAPS && cmd<=MEDIA_CMD_NTP_DIAG_HW){
            s_diag_commands++;
            if(result>=0xe0u){
                s_diag_errors++;
                osd_log("NTP R2 CMD FAIL C=%02X SEQ=%02X RC=%02X ARG=%08lX Q=%u OVF=%u",
                        (unsigned)cmd,(unsigned)seq,(unsigned)result,(unsigned long)s_info.expected_len,
                        (unsigned)s_info.queued,(unsigned)s_info.overflows);
            }
            s_diag_last_cmd=cmd;s_diag_last_seq=seq;s_diag_last_rc=result;
        }
#endif
        mb_write(MB_RESULT_ADDR,result);
        mb_write(MB_ACK_ADDR,seq);  // only matching sequence clears pending
        s_info.result=result;
        s_info.acknowledged=seq;
        s_info.flags&=(uint8_t)~MB_F_CMD_PENDING;
        if(cmd==MEDIA_CMD_BEGIN_TEST || cmd==MEDIA_CMD_END_TEST ||
           cmd==MEDIA_CMD_ABORT_TEST)
            osd_log("M1 CMD %02X: RC %02X BYTES %lu",
                    (unsigned)cmd,(unsigned)result,
                    (unsigned long)s_received);
    }

    const uint8_t mcu_flags=(uint8_t)(0x01u |
        ((mod_audio_status()==MOD_PCM_PLAYING)?0x02u:0u) |
        (s_test_active?0x04u:0u));
    if(s_mcu_status_sent!=mcu_flags){
        mb_write(MB_MCU_STATUS_ADDR,mcu_flags);
        s_mcu_status_sent=mcu_flags;
    }
    s_info.received=s_received;
    s_info.xor8=s_xor;
    s_info.test_active=s_test_active;
    return true;
}

static void mb_selftest(void)
{
#ifdef A2_SMM_ENABLED
    if(smm_ntp_info().state!=SMM_STAGE_IDLE){osd_log("M1 SELFTEST: SMM BUSY");return;}
#endif
    if(!s_info.online || s_info.queued ||
       (s_info.flags & MB_F_CMD_PENDING) || s_test_active){
        osd_log("M1 SELFTEST: BUSY/OFFLINE");
        return;
    }
    mb_write(MB_RESET_ADDR,0xA5u);
    // The exact same FPGA command latch and byte FIFO used by POKE.
    mb_write(MB_INJECT_CMD_ADDR,MEDIA_CMD_BEGIN_TEST);
    if(!mb_service_once()){osd_log("M1 SELFTEST: BEGIN FAIL");return;}
    static const uint8_t pattern[8]=
        {0x00u,0x01u,0x23u,0x45u,0x67u,0x89u,0xABu,0xCDu};
    uint8_t expected_xor=0;
    for(unsigned i=0;i<sizeof pattern;i++){
        mb_write(MB_INJECT_BYTE_ADDR,pattern[i]);
        expected_xor^=pattern[i];
    }
    if(!mb_service_once()){osd_log("M1 SELFTEST: FIFO FAIL");return;}
    mb_write(MB_INJECT_CMD_ADDR,MEDIA_CMD_END_TEST);
    if(!mb_service_once()){osd_log("M1 SELFTEST: END FAIL");return;}
    if(!mb_service_once()){osd_log("M1 SELFTEST: READBACK FAIL");return;}
    if(s_info.result==MEDIA_RESULT_OK && s_received==sizeof pattern &&
       s_xor==expected_xor && !s_test_active && !s_info.queued)
        osd_log("M1 SELFTEST PASS 8B XOR=%02X",
                (unsigned)expected_xor);
    else
        osd_log("M1 SELFTEST FAIL N=%lu XOR=%02X R=%02X",
                (unsigned long)s_received,(unsigned)s_xor,
                (unsigned)s_info.result);
}

static void mb_spi_request(bool online)
{
    const unsigned mhz=__atomic_exchange_n(&s_spi_requested,0u,__ATOMIC_ACQ_REL);
    if(!mhz)return;
    const mod_pcm_status_t mod=mod_audio_status();
    if(!online || s_test_active || s_m2_armed || s_m2_scan_active ||
       s_m2_fs_stage!=M2_FS_NONE || axradio_active() || s_info.queued ||
       (s_info.flags&MB_F_CMD_PENDING) || mod==MOD_PCM_PLAYING ||
       mod==MOD_PCM_LOADING || mod==MOD_PCM_SELECTED
#ifdef A2_SMM_ENABLED
       || smm_ntp_info().state!=SMM_STAGE_IDLE
#ifdef A2_NTP_DIRECT
       || ntp_direct_active() || s_copy_active || s_wave_active || smm_diag_active()
#endif
#endif
    ){
        osd_log("SPI R3 BUSY: STOP SONG/WAIT FOR IDLE, RETRY");
        return;
    }
    if(fpga_spi_set_clock_hz(mhz*1000000u))
        osd_log("SPI R3 SELECTED HZ=%lu",(unsigned long)fpga_spi_clock_hz());
    else
        osd_log("SPI R3 ID CHECK FAILED; HZ=%lu",(unsigned long)fpga_spi_clock_hz());
}

#ifdef A2_NTP_DIRECT
static void r6_cancel_poll(bool online)
{
    uint32_t now=smm_now_ms();
    if(ntp_direct_active() && (!online || (uint32_t)(now-s_direct_last_ms)>30000u))
        s_r6_cancel_pending=true;
    if(s_r6_cancel_pending && (uint32_t)(now-s_r6_cancel_ms)>=100u){
        s_r6_cancel_ms=now;
        if(ntp_direct_cancel()){
            s_r6_cancel_pending=false;r4_ntp_leave();
            osd_log("NTP R6 CANCEL COMPLETE");
        }
    }
}
#endif

#if defined(A2_SMM_ENABLED) && defined(A2_NTP_DIRECT)
static void mb_sdram_diag(bool online){
    unsigned req=__atomic_exchange_n(&s_sdram_diag_requested,0u,__ATOMIC_ACQ_REL);
    if(req==2 || (!online && smm_diag_active())){
        if(smm_diag_active() && smm_diag_abort()){r4_ntp_leave();osd_log("SMM R1 LAB STOP");}
        return;
    }
    if(req==1 && !smm_diag_active()){
        const mod_pcm_status_t mod=mod_audio_status();
        const uint32_t adm=__atomic_load_n(&s_r4_admission,__ATOMIC_ACQUIRE);
        if(!online || !s_m2_hw || s_test_active || s_m2_armed || s_m2_scan_active ||
           s_m2_fs_stage!=M2_FS_NONE || axradio_active() || s_info.queued ||
           (s_info.flags&MB_F_CMD_PENDING) || mod==MOD_PCM_PLAYING ||
           mod==MOD_PCM_LOADING || mod==MOD_PCM_SELECTED || ntp_direct_active() ||
           s_copy_active || s_wave_active || s_r6_cancel_pending ||
           smm_ntp_info().state!=SMM_STAGE_IDLE || !(adm&R4_ISOLATE) || (adm&R4_FTP)){
            osd_log("SMM R1 LAB BUSY: STOP PLAYER/FTP; FTP GUARD ON");return;
        }
        if(!r4_ntp_enter()){osd_log("SMM R1 LAB FTP BUSY");return;}
        if(!smm_diag_begin()){r4_ntp_leave();osd_log("SMM R1 LAB ALLOC FAILED");return;}
        osd_log("SMM R1 LAB START BASE=%06lX N=%lu HZ=%lu",
            (unsigned long)smm_diag_info()->base,(unsigned long)SMM_DIAG_BYTES,
            (unsigned long)fpga_spi_clock_hz());
    }
    if(!smm_diag_active())return;
    int rc=smm_diag_step();
    if(!rc)return;
    if(rc<0){osd_log("SMM R1 LAB CLEANUP FAILED: REBOOT BEFORE TEST");return;}
    const smm_diag_info_t *r=smm_diag_info();
    static const char *wname[]={"BYTE","BURST"};
    static const char *rname[]={"SINGLE","BYTE","BURST"};
    uint32_t errors=0;
    for(unsigned w=0;w<r->write_modes;w++)for(unsigned m=0;m<r->read_modes;m++){
        const smm_diag_count_t *c=&r->counts[w][m];errors+=c->errors;
        osd_log("SMM R1 LAB W=%s R=%s N=%lu ERR=%lu",wname[w],rname[m],(unsigned long)c->tested,(unsigned long)c->errors);
        osd_log("SMM R1 LAB HI=%lu LO=%lu OTHER=%lu",(unsigned long)c->bit5_high,(unsigned long)c->bit5_low,(unsigned long)c->other_bits);
        if(c->errors)osd_log("SMM R1 LAB FIRST=%06lX EXP=%02X GOT=%02X",(unsigned long)c->first_addr,(unsigned)c->first_expected,(unsigned)c->first_actual);
    }
    r4_ntp_leave();
    osd_log("SMM R1 LAB %s ERR=%lu",errors?"FAIL":"PASS",(unsigned long)errors);
}
#endif

void media_mailbox_task(void *arg)
{
    (void)arg;
    for(;;){
#ifdef A2_R6A_STACK_DIAG
        /* High-water scan only once per second, at shallow stack depth.
         * Report only a new low band or the initial sample. */
        static uint32_t last_sample,low_band=UINT32_MAX;
        uint32_t now_ms=(uint32_t)bflb_mtimer_get_time_ms();
        if(!last_sample || (uint32_t)(now_ms-last_sample)>=1000u){
            last_sample=now_ms;
            unsigned free_bytes=(unsigned)uxTaskGetStackHighWaterMark(NULL)*sizeof(StackType_t);
            unsigned band=free_bytes/256u;
            if(band<low_band){
                low_band=band;
                osd_log("R6A MEDIA STACKLOW=%uB%s",free_bytes,
                        free_bytes<512u?" CRITICAL":free_bytes<1024u?" WARNING":"");
            }
        }
#endif
        disk_fs_diag_poll();
        const bool online=mb_service_once();
#ifdef A2_NTP_DIRECT
        if(!online){
            if(s_wave_active || s_copy_active)
                osd_log("NTP R2 OFFLINE WAVE=%u COPY=%u",(unsigned)s_wave_active,(unsigned)s_copy_active);
            s_wave_active=false;s_copy_active=false;
        }
        r6_cancel_poll(online);
        ntp_source_diag_poll();
#endif
#ifdef A2_NTP_DIRECT
        /* Never release the load reservation while provider cancellation
         * is still outstanding. A pending admission is separately leased. */
        if(!ntp_direct_active() && !smm_diag_active() && (!online || smm_ntp_info().state==SMM_STAGE_IDLE))
            r4_ntp_leave();
        r6_expire_pending(online);
#endif
        /* Acknowledge new Apple commands promptly; perform only a bounded
         * amount of SD directory work between SPI7 service passes. */
        if(online)axctl_poll();else axctl_cancel();
        m2_scan_step();
        mb_spi_request(online);
#if defined(A2_SMM_ENABLED) && defined(A2_NTP_DIRECT)
        mb_sdram_diag(online);
#endif
        if(online && !s_prev_online) {
            osd_log("M1 ROMLESS MEDIA: SLOT3 SPI7 READY");
            if(s_m2_hw)
                osd_log("M2 FAT REPLY=YES");
        }
        if(!online && s_prev_online)
            osd_log("M1 MEDIA: FPGA MAILBOX LOST");
        s_prev_online=online;

        if(__atomic_exchange_n(&s_probe_requested,0u,__ATOMIC_ACQ_REL))
            mb_log_status();
        if(__atomic_exchange_n(&s_selftest_requested,0u,__ATOMIC_ACQ_REL))
            mb_selftest();

        vTaskDelay(pdMS_TO_TICKS(10));
    }
}
