/*
 * disk.c — Apple II Disk II image serving (track-on-demand) for the host build.
 *
 * See disk.h for the architecture. Mirrors the NanoApple2 floppy_track model:
 * the FPGA requests one track at a time (lba = track*13, 13 * 512 = 0x1A00
 * bytes), we read it from the .nib file on the SD card and stream it into the
 * FPGA SDRAM track window, then pulse ack.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "ff.h"
#include "fpga_spi.h"
#include "fpga_sd.h"
#include "fpga_screen.h"
#include "disk.h"
#include "picker_catalog.h"
#include "mod_filename.h"
#include "diskio_host.h"   /* SD/USB backend selection */
#include "usb_osal.h"      /* usb_osal_msleep */
#include "osd_console.h"   /* shared boot/status console */
#include "heap_diag.h"
#include "storage_qos.h"
#include "bflb_mtimer.h"   /* bflb_mtimer_get_time_us — load-latency timing */
#include "gcr_dsk.h"       /* on-the-fly .dsk/.do <-> 6-and-2 GCR nibble codec */
#include "settings.h"      /* persisted image overrides + boot preference */
#include "menu.h"          /* reapply saved AUDIOCFG before Apple /RES release */
#include "fwupdate.h"
#include "fpgaupdate.h"      /* firmware self-update (staged from this thread) */
#include "usbh_core.h"     /* USB supervisor: tree walk + stack recycle */
#include "usbh_hub.h"      /* port power-cycle kick for stalled hubs */
#include "bl616_glb.h"
#include "bl616_pds.h"
#include "boot_timeline.h" /* boot-milestone timeline (mount / reset-release) */

extern bool g_slots_applied_early;  /* main.c: early slot map confirmed+strobed */

/* ---- Volume register map (must match bl616_spi_connector.sv 0x40-0x5F) ---- */
#define VOL_BASE(v)       (0x40u + (v) * 0x10u)
#define VOL_READY(v)      (VOL_BASE(v) + 0x0u)   /* W: volume ready */
#define VOL_MOUNTED(v)    (VOL_BASE(v) + 0x2u)   /* W: disk present */
#define VOL_READONLY(v)   (VOL_BASE(v) + 0x3u)   /* W: write-protected */
#define VOL_SIZE(v)       (VOL_BASE(v) + 0x4u)   /* W: 4 bytes LE, size in blocks */
#define VOL_LBA(v)        (VOL_BASE(v) + 0x8u)   /* R: 4 bytes LE, requested LBA */
#define VOL_BLKCNT(v)     (VOL_BASE(v) + 0xCu)   /* R: block count - 1 */
#define VOL_RD(v)         (VOL_BASE(v) + 0xDu)   /* R: read request pending */
#define VOL_WR(v)         (VOL_BASE(v) + 0xEu)   /* R: write request pending */
#define VOL_ACK(v)        (VOL_BASE(v) + 0xFu)   /* W: acknowledge (strobe) */

/* ---- ProDOS HDD volume registers (compact bank, bl616_spi_connector) ------
 * 7-bit reg space is full, so read/write meanings overlap per address:
 *   base+0  R: {wr, rd} request pending    W: CTL {readonly, mounted, ready}
 *   base+1  R: LBA low  (ProDOS block #)   W: SIZE low  (blocks)
 *   base+2  R: LBA high                    W: SIZE high
 *   base+3  R: -                           W: ACK (strobe)
 * Unit 0 at 0x26, unit 1 at 0x2A. */
#define HDD_BASE(u)       (0x26u + (u) * 4u)
#define HDD_REQ(u)        (HDD_BASE(u) + 0u)   /* R */
#define HDD_LBA_L(u)      (HDD_BASE(u) + 1u)   /* R */
#define HDD_LBA_H(u)      (HDD_BASE(u) + 2u)   /* R */
#define HDD_CTL(u)        (HDD_BASE(u) + 0u)   /* W */
#define HDD_SIZE_L(u)     (HDD_BASE(u) + 1u)   /* W */
#define HDD_SIZE_H(u)     (HDD_BASE(u) + 2u)   /* W */
#define HDD_ACK(u)        (HDD_BASE(u) + 3u)   /* W */
#define HDD_CTL_READY     0x01u
#define HDD_CTL_MOUNTED   0x02u
#define HDD_CTL_READONLY  0x04u

#define REG_CARDROM_REL   0x31u   /* W: release the CardROM INH overlay */

/* ---- SDRAM track windows (must match top.sv DISK_WORD_BASE + d*0x2000) ----
 * DISK_WORD_BASE = word 0x080000 = byte 0x200000; per-drive stride = 8KB.
 * HDD block windows follow at byte 0x204000, 512 bytes per unit. */
#define DISK_WINDOW_BASE    0x200000u
#define DISK_WINDOW_STRIDE  0x2000u
#define HDD_WINDOW_BASE     0x204000u
#define HDD_WINDOW_STRIDE   0x200u
#define SECTOR_BYTES        512u
#define MAX_TRACK_BYTES     0x1A00u   /* 6656 = 13 sectors */

#define NDRV 2   /* Disk II floppy drives */
#define NHDD 2   /* ProDOS HDD units      */

/* Per-drive image format:
 *   FMT_NIB — raw nibble track, streamed as-is
 *   FMT_DSK — sector image (16*256 B/track) that gcr_dsk nibblizes on load /
 *             de-nibblizes on flush; g_order[] gives the file's sector order
 *             (.dsk/.do = DOS 3.3, .po = ProDOS)
 * A .2mg is a 64-byte header wrapping one of the above; g_base[] carries the
 * payload's byte offset within the file (0 for bare images). */
typedef enum { FMT_NONE = 0, FMT_NIB, FMT_DSK } disk_fmt_t;

/* Candidate images per drive, tried in order (first that opens wins).
 * Sector formats take priority over .nib. OSD/config selection later. */
#define NCAND 5
static const char *const g_candidates[NDRV][NCAND] = {
    { "0:/disk1.dsk", "0:/disk1.do", "0:/disk1.po", "0:/disk1.2mg", "0:/disk1.nib" },
    { "0:/disk2.dsk", "0:/disk2.do", "0:/disk2.po", "0:/disk2.2mg", "0:/disk2.nib" },
};

static FATFS       g_fs;
static FIL         g_img[NDRV];

#ifdef A2XBUS_BOOT_GATEWAY
#include "gs_gateway.h"
static char gateway_ip[16];
static unsigned gateway_ready;

const char *gs_gateway(void)
{
    return __atomic_load_n(&gateway_ready,__ATOMIC_ACQUIRE) ? gateway_ip : "0.0.0.0";
}

/* Disk task only. Before any drives open, reuse the inactive first handle.
 * Never repoint an active network session on a USB/SD remount. */
static void gs_read_gateway(void)
{
    static bool attempted;
    if (attempted) return;
    attempted=true;
    char line[18];
    UINT n=0;
    if (f_open(&g_img[0],"0:/A2XBUS.TXT",FA_READ)==FR_OK) {
        FRESULT fr=f_read(&g_img[0],line,sizeof line,&n);
        bool complete=(fr==FR_OK && n==f_size(&g_img[0]));
        f_close(&g_img[0]);
        if (complete && gs_parse_gateway(line,n,gateway_ip)) {
            __atomic_store_n(&gateway_ready,1u,__ATOMIC_RELEASE);
            osd_log("GS1 A2XBUS %s",gateway_ip);
            return;
        }
    }
    osd_log("GS1 CHECK A2XBUS.TXT - NO ROUTE/PUBLISH");
}
#endif
static bool        g_mounted[NDRV];
static bool        g_writable[NDRV];
static disk_fmt_t  g_fmt[NDRV];
static gcr_order_t g_order[NDRV];                /* sector order for FMT_DSK    */
static uint32_t    g_base[NDRV];                 /* payload offset (.2mg header)*/
static char        g_imgname[NDRV][SETTINGS_NAME_LEN + 4]; /* resolved image path */
static uint8_t     g_trackbuf[MAX_TRACK_BYTES];  /* nibble track (SDRAM window) */
static uint8_t     g_secbuf[DSK_TRACK_BYTES];    /* one sector track (16*256)   */

/* ProDOS HDD units: raw 512-byte block volumes (.hdv/.po/.2mg), served one
 * block at a time, LBA 1:1 into the image payload. */
static const char *const g_hdd_candidates[NHDD][3] = {
    { "0:/hdd1.hdv", "0:/hdd1.po", "0:/hdd1.2mg" },
    { "0:/hdd2.hdv", "0:/hdd2.po", "0:/hdd2.2mg" },
};
static FIL      g_hdd_img[NHDD];
static bool     g_hdd_mounted[NHDD];
static bool     g_hdd_writable[NHDD];
static uint32_t g_hdd_base[NHDD];       /* payload offset (.2mg header)  */
static uint32_t g_hdd_blocks[NHDD];     /* size in 512-byte blocks       */
static char     g_hdd_name[NHDD][SETTINGS_NAME_LEN + 4];
static uint8_t  g_blockbuf[SECTOR_BYTES];

#ifdef A2_NTP_DIRECT
static FIL g_ntp_fil;
static bool g_ntp_fil_open;
static bool g_ftp_write_open;
#endif
static void fs_service(void);   /* async FS proxy step (defined below) */

/* Menu directory-listing request (see disk_list_begin/poll in disk.h). */
static volatile bool          g_list_req;
static volatile bool          g_list_done;
static const char *const     *g_list_exts;
static char                   g_list_path[SETTINGS_NAME_LEN + 4];
static volatile int           g_list_fr;  /* FR_OK, FatFS error or 100=limit */

/* Case-insensitive extension test ("dsk", "do", ...). */
static bool has_ext(const char *name, const char *ext)
{
    size_t n = strlen(name), x = strlen(ext);
    if (n < x + 1 || name[n - x - 1] != '.')
        return false;
    for (size_t i = 0; i < x; i++)
        if ((name[n - x + i] | 0x20) != (ext[i] | 0x20))
            return false;
    return true;
}

/* Format + sector order from the filename extension. .2mg is resolved from its
 * header at mount time (see mount_drive). */
static disk_fmt_t detect_format(const char *name, gcr_order_t *order)
{
    *order = GCR_ORDER_DOS;
    if (has_ext(name, "nib"))
        return FMT_NIB;
    if (has_ext(name, "dsk") || has_ext(name, "do"))
        return FMT_DSK;
    if (has_ext(name, "po")) {
        *order = GCR_ORDER_PRODOS;
        return FMT_DSK;
    }
    return FMT_NONE;
}

/* Sniff the sector order of a bare .dsk (the extension nominally means DOS
 * 3.3 order, but many ProDOS disks circulate as ProDOS-order images named
 * .dsk). Detection per the classic CiderPress/AppleWin heuristics:
 *   - a DOS 3.3 VTOC at track 17 sector 0 (DOS-order file offset 0x11000):
 *     35 tracks, 16 sectors, 256 bytes/sector markers
 *   - else a ProDOS volume directory at block 2 (ProDOS-order file offset
 *     0x400): storage type $F header, entry_length $27, entries/block $0D
 * A DOS-order image of a ProDOS *filesystem* still sniffs as DOS order
 * (ProDOS blocks are not contiguous in a DOS-order file), which is correct —
 * the order describes the file layout, not the filesystem. Defaults to DOS
 * order when neither signature is found. */
static gcr_order_t sniff_dsk_order(FIL *f)
{
    uint8_t buf[256];
    UINT br = 0;

    if (f_lseek(f, 0x11000) == FR_OK &&
        f_read(f, buf, sizeof(buf), &br) == FR_OK && br == sizeof(buf)) {
        if (buf[0x34] == 35 && buf[0x35] == 16 &&
            buf[0x36] == 0x00 && buf[0x37] == 0x01)
            return GCR_ORDER_DOS;        /* DOS 3.3 VTOC found */
    }

    br = 0;
    if (f_lseek(f, 0x400) == FR_OK &&
        f_read(f, buf, sizeof(buf), &br) == FR_OK && br == sizeof(buf)) {
        if ((buf[0x04] >> 4) == 0xF && (buf[0x04] & 0x0F) >= 1 &&
            buf[0x23] == 0x27 && buf[0x24] == 0x0D)
            return GCR_ORDER_PRODOS;     /* ProDOS volume directory found */
    }

    return GCR_ORDER_DOS;
}

/* Parse a 2IMG (.2mg) header: 64-byte header, format word at 0x0C (0 = DOS
 * order, 1 = ProDOS order, 2 = NIB), payload offset at 0x18, length at 0x1C.
 * Only floppy-size payloads serve as Disk II volumes; block-device payloads
 * belong to the (future) hard-disk path. Returns the format or FMT_NONE. */
static disk_fmt_t parse_2mg(FIL *f, gcr_order_t *order, uint32_t *base,
                            uint32_t *paylen)
{
    uint8_t h[64];
    UINT br = 0;
    if (f_lseek(f, 0) != FR_OK || f_read(f, h, sizeof h, &br) != FR_OK ||
        br != sizeof h)
        return FMT_NONE;
    if (memcmp(h, "2IMG", 4) != 0)
        return FMT_NONE;

    uint32_t fmt = (uint32_t)h[0x0C] | ((uint32_t)h[0x0D] << 8) |
                   ((uint32_t)h[0x0E] << 16) | ((uint32_t)h[0x0F] << 24);
    uint32_t off = (uint32_t)h[0x18] | ((uint32_t)h[0x19] << 8) |
                   ((uint32_t)h[0x1A] << 16) | ((uint32_t)h[0x1B] << 24);
    uint32_t len = (uint32_t)h[0x1C] | ((uint32_t)h[0x1D] << 8) |
                   ((uint32_t)h[0x1E] << 16) | ((uint32_t)h[0x1F] << 24);
    if (off == 0)
        off = 64;   /* some creators leave the offset field 0 */

    *base   = off;
    *paylen = len;
    *order  = (fmt == 1) ? GCR_ORDER_PRODOS : GCR_ORDER_DOS;
    if (fmt == 2)
        return FMT_NIB;
    if (fmt <= 1)
        return FMT_DSK;
    return FMT_NONE;
}

static uint32_t reg_read32(uint8_t reg)
{
    return ((uint32_t)fpga_spi_reg_read(reg)) |
           ((uint32_t)fpga_spi_reg_read(reg + 1) << 8) |
           ((uint32_t)fpga_spi_reg_read(reg + 2) << 16) |
           ((uint32_t)fpga_spi_reg_read(reg + 3) << 24);
}

static void reg_write32(uint8_t reg, uint32_t val)
{
    fpga_spi_reg_write(reg + 0, (uint8_t)(val));
    fpga_spi_reg_write(reg + 1, (uint8_t)(val >> 8));
    fpga_spi_reg_write(reg + 2, (uint8_t)(val >> 16));
    fpga_spi_reg_write(reg + 3, (uint8_t)(val >> 24));
}

static void mount_drive(int v)
{
    g_mounted[v]  = false;
    g_writable[v] = false;
    g_fmt[v]      = FMT_NONE;
    g_order[v]    = GCR_ORDER_DOS;
    g_base[v]     = 0;
    fpga_spi_reg_write(VOL_READY(v), 0);
    fpga_spi_reg_write(VOL_MOUNTED(v), 0);

    /* Default display name (primary candidate) for the not-found log. */
    strncpy(g_imgname[v], g_candidates[v][0], sizeof(g_imgname[v]) - 1);
    g_imgname[v][sizeof(g_imgname[v]) - 1] = '\0';

    if (settings()->eject_mask & (1u << v))
        return;   /* ejected from the menu: leave unmounted */

    /* Candidate list: a persisted per-drive override (menu file picker) is
     * tried first, then the built-in names. First that opens AND resolves to
     * a servable format wins. Prefer read-write; fall back to read-only. */
    char ovr[SETTINGS_NAME_LEN + 4];
    const char *cands[NCAND + 1];
    int ncand = 0;
    if (settings()->disk_img[v][0]) {
        snprintf(ovr, sizeof(ovr), "0:/%s", settings()->disk_img[v]);
        cands[ncand++] = ovr;
    }
    for (int c = 0; c < NCAND; c++)
        cands[ncand++] = g_candidates[v][c];

    int opened = 0;
    for (int c = 0; c < ncand && !opened; c++) {
        const char *name = cands[c];
        bool rw;
        if (f_open(&g_img[v], name, FA_READ | FA_WRITE) == FR_OK)
            rw = true;
        else if (f_open(&g_img[v], name, FA_READ) == FR_OK)
            rw = false;
        else
            continue;

        disk_fmt_t  fmt;
        gcr_order_t order = GCR_ORDER_DOS;
        uint32_t    base  = 0;
        uint32_t    bytes = (uint32_t)f_size(&g_img[v]);

        if (has_ext(name, "2mg")) {
            uint32_t paylen = 0;
            fmt = parse_2mg(&g_img[v], &order, &base, &paylen);
            if (paylen)
                bytes = paylen;
            else if (bytes > base)
                bytes -= base;
        } else {
            fmt = detect_format(name, &order);
            /* Bare .dsk is ambiguous: sniff the actual sector order (.do and
             * .po stay explicit). */
            if (fmt == FMT_DSK && has_ext(name, "dsk"))
                order = sniff_dsk_order(&g_img[v]);
        }

        /* Only floppy-size payloads are Disk II volumes. Anything larger
         * (e.g. an 800K ProDOS .po) is a block device and belongs to the
         * hard-disk path — serving it here would nibblize garbage geometry
         * and hang the Apple's boot. */
        if ((fmt == FMT_DSK && bytes != DSK_TRACK_BYTES * 35u) ||
            (fmt == FMT_NIB && bytes != MAX_TRACK_BYTES * 35u)) {
            osd_log("DISK II: D%d %s not a 5.25 floppy (%lu B) - use HDD slot",
                    v + 1, name + 3, (unsigned long)bytes);
            fmt = FMT_NONE;
        }

        if (fmt == FMT_NONE) {
            f_close(&g_img[v]);
            continue;
        }

        g_writable[v] = rw;
        g_fmt[v]      = fmt;
        g_order[v]    = order;
        g_base[v]     = base;
        strncpy(g_imgname[v], name, sizeof(g_imgname[v]) - 1);
        g_imgname[v][sizeof(g_imgname[v]) - 1] = '\0';
        opened = 1;

        uint32_t blocks = bytes / SECTOR_BYTES;
        /* .dsk/.do/.po: 35 trk * 16 * 256 = 143360 B; .nib: 35 * 6656 =
         * 232960 B. VOL_SIZE is informational for a floppy. */
        osd_log("DISK II: D%d %s = %lu B (%s%s)", v + 1, g_imgname[v] + 3,
                (unsigned long)bytes,
                fmt == FMT_NIB ? "nib" :
                (order == GCR_ORDER_PRODOS ? "po" : "dsk"),
                base ? " 2mg" : "");
        reg_write32(VOL_SIZE(v), blocks);
        fpga_spi_reg_write(VOL_READONLY(v), g_writable[v] ? 0 : 1);
        fpga_spi_reg_write(VOL_MOUNTED(v), 1);
        fpga_spi_reg_write(VOL_READY(v), 1);
        g_mounted[v] = true;
    }
}

/* ---- ProDOS HDD unit mount: raw 512-byte blocks, LBA 1:1 ----------------- */
static void mount_hdd(int u)
{
    g_hdd_mounted[u]  = false;
    g_hdd_writable[u] = false;
    g_hdd_base[u]     = 0;
    g_hdd_blocks[u]   = 0;
    fpga_spi_reg_write(HDD_CTL(u), 0);

    strncpy(g_hdd_name[u], g_hdd_candidates[u][0], sizeof(g_hdd_name[u]) - 1);
    g_hdd_name[u][sizeof(g_hdd_name[u]) - 1] = '\0';

    if (settings()->eject_mask & (1u << (4 + u)))
        return;   /* ejected from the menu: leave unmounted */

    char ovr[SETTINGS_NAME_LEN + 4];
    const char *cands[4];
    int ncand = 0;
    if (settings()->hdd_img[u][0]) {
        snprintf(ovr, sizeof(ovr), "0:/%s", settings()->hdd_img[u]);
        cands[ncand++] = ovr;
    }
    for (int c = 0; c < 3; c++)
        cands[ncand++] = g_hdd_candidates[u][c];

    for (int c = 0; c < ncand; c++) {
        const char *name = cands[c];
        bool rw;
        if (f_open(&g_hdd_img[u], name, FA_READ | FA_WRITE) == FR_OK)
            rw = true;
        else if (f_open(&g_hdd_img[u], name, FA_READ) == FR_OK)
            rw = false;
        else
            continue;

        /* CONTAINMENT: serve HDD volumes read-only for now. The Apple ->
         * SDRAM window -> SPI XFER -> file write-back chain corrupts data
         * at 32-bit-word granularity (observed on hardware: a game's
         * high-score save destroyed the volume directory blocks with
         * shifted/interleaved words). Until that path is fixed and
         * verified, protect the images: reads are proven byte-faithful,
         * writes are not. GS/OS boots and games run fine read-only; saves
         * are rejected by the card's write-protect status. */
        rw = false;

        uint32_t base  = 0;
        uint32_t bytes = (uint32_t)f_size(&g_hdd_img[u]);

        if (has_ext(name, "2mg")) {
            /* Any ProDOS-order 2mg payload serves as a block device. */
            gcr_order_t order;
            uint32_t    paylen = 0;
            disk_fmt_t  fmt = parse_2mg(&g_hdd_img[u], &order, &base, &paylen);
            if (fmt != FMT_DSK || order != GCR_ORDER_PRODOS) {
                /* DOS-order / NIB payloads are floppies, not block devices */
                if (fmt == FMT_NONE || bytes < base) {
                    f_close(&g_hdd_img[u]);
                    continue;
                }
            }
            if (paylen)
                bytes = paylen;
            else
                bytes -= base;
        }
        /* .hdv / .po: raw ProDOS blocks from byte 0 */

        uint32_t blocks = bytes / SECTOR_BYTES;
        if (blocks == 0) {
            f_close(&g_hdd_img[u]);
            continue;
        }
        if (blocks > 0xFFFFu)
            blocks = 0xFFFFu;   /* ProDOS volumes cap at 65535 blocks (32 MB) */

        g_hdd_writable[u] = rw;
        g_hdd_base[u]     = base;
        g_hdd_blocks[u]   = blocks;
        strncpy(g_hdd_name[u], name, sizeof(g_hdd_name[u]) - 1);
        g_hdd_name[u][sizeof(g_hdd_name[u]) - 1] = '\0';

        fpga_spi_reg_write(HDD_SIZE_L(u), (uint8_t)blocks);
        fpga_spi_reg_write(HDD_SIZE_H(u), (uint8_t)(blocks >> 8));
        fpga_spi_reg_write(HDD_CTL(u), HDD_CTL_READY | HDD_CTL_MOUNTED |
                                       (rw ? 0 : HDD_CTL_READONLY));
        g_hdd_mounted[u] = true;
        return;
    }
}

/* Re-evaluate the storage backend and (re)mount the images. Triggered at
 * startup and whenever a USB stick is attached/removed. Prefers the USB stick
 * if present, otherwise the SD card. */
static volatile bool g_remount_req = true;
static volatile bool g_remounting  = false;   /* disk_remount() running */

/* M3 Apple-first startup: disk mounting never takes HDMI away from
 * native Apple/IIgs video. All mount/error logs still enter the console
 * ring and Telnet mirror; the operator explicitly presses TAB to view.
 * No delayed hide timer can race a user-requested console/menu view. */

void disk_request_remount(void)
{
    g_remount_req = true;
}

/* ---- Disk II (re)mount, logged to the shared OSD console -------------------
 * Buffered logs remain available by TAB even if storage fails. The mount
 * path does NOT select HDMI video or interfere with an already-active MCU
 * console/menu view. Apple video is the cold-boot default in FPGA reset. */
static void disk_remount(void)
{
    osd_log("DISK II: SEARCHING FOR STORAGE...");

    /* Tear down the previous mount. */
#ifdef A2_NTP_DIRECT
    if(g_ntp_fil_open){f_close(&g_ntp_fil);g_ntp_fil_open=false;}
#endif
    for (int v = 0; v < NDRV; v++) {
        if (g_mounted[v])
            f_close(&g_img[v]);
        g_mounted[v]  = false;
        g_writable[v] = false;
        fpga_spi_reg_write(VOL_READY(v), 0);
        fpga_spi_reg_write(VOL_MOUNTED(v), 0);
    }
    for (int u = 0; u < NHDD; u++) {
        if (g_hdd_mounted[u])
            f_close(&g_hdd_img[u]);
        g_hdd_mounted[u] = false;
        fpga_spi_reg_write(HDD_CTL(u), 0);
    }
    f_mount(NULL, "0:", 0);

    bool usb_present = (g_msc_class != NULL);
    bool use_usb;
    switch (settings()->boot_pref) {
    case BOOT_PREF_USB: use_usb = true;  break;   /* wait for the stick */
    case BOOT_PREF_SD:  use_usb = false; break;
    default:            use_usb = usb_present;    /* AUTO */
    }
    if (use_usb && !usb_present) {
        osd_log("DISK II: WAITING FOR USB STORAGE (PREF)");
        return;   /* the USB attach hook triggers another remount */
    }
    disk_io_set_backend_usb(use_usb);
    osd_log(use_usb ? "DISK II: USB MASS STORAGE"
                    : "DISK II: SD CARD");

    FRESULT fr = f_mount(&g_fs, "0:", 1);
    if (fr != FR_OK) {
        if (use_usb) {
            /* FR=13 FR_NO_FILESYSTEM (not FAT / GPT scheme), FR=1 FR_DISK_ERR
             * (USB read path / block size), FR=3 FR_NOT_READY, etc. */
            osd_log("DISK II: USB MOUNT FAILED (FR=%d)", (int)fr);
            osd_log("DISK II: USB %lu BLK x %u B",
                    (unsigned long)disk_usb_block_count(),
                    (unsigned)disk_usb_block_size());
        } else {
            osd_log("DISK II: INSERT USB DRIVE WITH DISK1.DSK/.NIB");
        }
        return;   /* leave the console up so the message is visible */
    }

#ifdef A2XBUS_BOOT_GATEWAY
    gs_read_gateway();
#endif
    int n_mounted = 0;
    for (int v = 0; v < NDRV; v++) {
        mount_drive(v);
        if (g_mounted[v]) {
            osd_log("DISK II: DRIVE %d %s MOUNTED (%s)", v + 1,
                    g_imgname[v] + 3, g_writable[v] ? "RW" : "RO");
            n_mounted++;
        } else {
            osd_log("DISK II: DRIVE %d %s NOT FOUND", v + 1, g_imgname[v] + 3);
        }
    }
    for (int u = 0; u < NHDD; u++) {
        mount_hdd(u);
        if (g_hdd_mounted[u]) {
            osd_log("HDD: UNIT %d %s MOUNTED (%lu BLK %s)", u + 1,
                    g_hdd_name[u] + 3, (unsigned long)g_hdd_blocks[u],
                    g_hdd_writable[u] ? "RW" : "RO");
            n_mounted++;
        }
    }

    if (n_mounted > 0) {
        osd_log("DISK II: READY - STARTING APPLE II");
    } else {
        osd_log("DISK II: NO DISK IMAGES ON VOLUME");
        /* TAB still reveals the full diagnostic ring, even on mount failure. */
    }
}

void disk_init(void)
{
    fpga_sd_init();   /* SD tunnel defaults; mount happens on the first poll */
}

static void serve_drive(int v)
{
    if (!g_mounted[v])
        return;

    uint8_t rd = fpga_spi_reg_read(VOL_RD(v)) & 0x01;
    uint8_t wr = fpga_spi_reg_read(VOL_WR(v)) & 0x01;
    if (!rd && !wr)
        return;   /* nothing pending */

    uint32_t lba   = reg_read32(VOL_LBA(v));
    uint32_t nblk  = (uint32_t)fpga_spi_reg_read(VOL_BLKCNT(v)) + 1u;
    uint32_t nbyte = nblk * SECTOR_BYTES;
    if (nbyte > MAX_TRACK_BYTES)
        nbyte = MAX_TRACK_BYTES;

    uint32_t addr = DISK_WINDOW_BASE + (uint32_t)v * DISK_WINDOW_STRIDE;

    /* Log disk activity to the console BUFFER on track change (a boot re-polling
     * the same track must not spam). Does NOT force the console visible — the
     * Apple II keeps the screen so the booted disk is actually usable; press
     * Select to review the track log. */
    {
        static int s_last_trk[NDRV] = { -1, -1 };
        int trk = (int)(lba / 13u);
        if (trk != s_last_trk[v]) {
            s_last_trk[v] = trk;
            osd_log("DISK II: D%d %s TRK %d (LBA %lu N%lu)", v + 1,
                    wr ? "WR" : "RD", trk, (unsigned long)lba, (unsigned long)nblk);
        }
    }

    if (wr) {
        /* Flush a dirty track: SDRAM window -> image file. */
        if (g_writable[v]) {
            for (uint32_t off = 0; off < nbyte; off += SECTOR_BYTES) {
                uint32_t chunk = nbyte - off;
                if (chunk > SECTOR_BYTES)
                    chunk = SECTOR_BYTES;
                fpga_spi_xfer_read(FPGA_SPACE_SDRAM, addr + off,
                                   g_trackbuf + off, (uint16_t)chunk);
            }
            if (g_fmt[v] == FMT_DSK) {
                /* Decode the (possibly partly rewritten) nibble track back to
                 * file-order sectors. Preload the current on-file track so any
                 * sector that fails to decode keeps its existing bytes; gate the
                 * write on the found-mask so a bad decode never corrupts the
                 * image. */
                uint32_t track = lba / 13u;
                FSIZE_t  fpos  = (FSIZE_t)g_base[v] +
                                 (FSIZE_t)track * DSK_TRACK_BYTES;
                UINT br = 0;
                if (f_lseek(&g_img[v], fpos) == FR_OK)
                    f_read(&g_img[v], g_secbuf, DSK_TRACK_BYTES, &br);
                if (br < DSK_TRACK_BYTES)
                    memset(g_secbuf + br, 0, DSK_TRACK_BYTES - br);
                uint16_t mask = gcr_decode_dos_track(g_trackbuf, MAX_TRACK_BYTES,
                                                     g_order[v], g_secbuf);
                if (mask != 0) {
                    UINT bw = 0;
                    if (f_lseek(&g_img[v], fpos) == FR_OK) {
                        f_write(&g_img[v], g_secbuf, DSK_TRACK_BYTES, &bw);
                        f_sync(&g_img[v]);
                    }
                }
                if (mask != 0xFFFF)
                    osd_log("DISK II: D%d TRK%lu wr partial mask=%04X",
                            v + 1, (unsigned long)track, (unsigned)mask);
            } else {
                UINT bw = 0;
                if (f_lseek(&g_img[v], (FSIZE_t)g_base[v] +
                                       (FSIZE_t)lba * SECTOR_BYTES) == FR_OK) {
                    f_write(&g_img[v], g_trackbuf, nbyte, &bw);
                    f_sync(&g_img[v]);
                }
            }
        }
    } else {
        /* Load the requested track: image file -> SDRAM window. */
        uint32_t track = lba / 13u;
        if (g_fmt[v] == FMT_DSK) {
            /* Read this track's 16*256 file-order sectors and nibblize them
             * into the 6-and-2 GCR stream the window expects. */
            UINT br = 0;
            if (f_lseek(&g_img[v], (FSIZE_t)g_base[v] +
                                   (FSIZE_t)track * DSK_TRACK_BYTES) == FR_OK)
                f_read(&g_img[v], g_secbuf, DSK_TRACK_BYTES, &br);
            if (br < DSK_TRACK_BYTES)
                memset(g_secbuf + br, 0, DSK_TRACK_BYTES - br);
            gcr_encode_dos_track(g_secbuf, (uint8_t)track, DSK_DEFAULT_VOLUME,
                                 g_order[v], g_trackbuf, MAX_TRACK_BYTES);
        } else {
            /* .nib: raw nibble stream, streamed as-is. */
            UINT br = 0;
            if (f_lseek(&g_img[v], (FSIZE_t)g_base[v] +
                                   (FSIZE_t)lba * SECTOR_BYTES) == FR_OK)
                f_read(&g_img[v], g_trackbuf, nbyte, &br);
            if (br < nbyte) {
                /* EOF: a zero-filled track has no sync/prologue nibbles, so RWTS
                 * finds nothing and DOS I/O-errors at this same track every boot
                 * — pinpoints a truncated/short .nib. */
                osd_console_show();
                osd_log("DISK II: TRK%lu SHORT br=%lu/%lu (EOF) -> zero-fill",
                        (unsigned long)track,
                        (unsigned long)br, (unsigned long)nbyte);
                memset(g_trackbuf + br, 0, nbyte - br);
            }
        }

        for (uint32_t off = 0; off < nbyte; off += SECTOR_BYTES) {
            uint32_t chunk = nbyte - off;
            if (chunk > SECTOR_BYTES)
                chunk = SECTOR_BYTES;
            fpga_spi_xfer_write(FPGA_SPACE_SDRAM, addr + off,
                                g_trackbuf + off, (uint16_t)chunk);
        }
    }

    fpga_spi_reg_write(VOL_ACK(v), 1);   /* request serviced — release the head */
}

/* Serve one ProDOS HDD unit: raw 512-byte blocks, LBA 1:1 into the image
 * payload, one block per request through the unit's SDRAM window. */
static void serve_hdd(int u)
{
    if (!g_hdd_mounted[u])
        return;

    uint8_t req = fpga_spi_reg_read(HDD_REQ(u)) & 0x03;
    if (!req)
        return;   /* nothing pending */

    uint32_t lba = (uint32_t)fpga_spi_reg_read(HDD_LBA_L(u)) |
                   ((uint32_t)fpga_spi_reg_read(HDD_LBA_H(u)) << 8);
    uint32_t addr = HDD_WINDOW_BASE + (uint32_t)u * HDD_WINDOW_STRIDE;
    FSIZE_t  fpos = (FSIZE_t)g_hdd_base[u] + (FSIZE_t)lba * SECTOR_BYTES;

    if (req & 0x02) {
        /* write: SDRAM window -> image file */
        if (g_hdd_writable[u] && lba < g_hdd_blocks[u]) {
            UINT bw = 0;
            fpga_spi_xfer_read(FPGA_SPACE_SDRAM, addr, g_blockbuf, SECTOR_BYTES);
            if (f_lseek(&g_hdd_img[u], fpos) == FR_OK) {
                f_write(&g_hdd_img[u], g_blockbuf, SECTOR_BYTES, &bw);
                f_sync(&g_hdd_img[u]);
            }
        }
    } else {
        /* read: image file -> SDRAM window */
        UINT br = 0;
        if (lba < g_hdd_blocks[u] &&
            f_lseek(&g_hdd_img[u], fpos) == FR_OK)
            f_read(&g_hdd_img[u], g_blockbuf, SECTOR_BYTES, &br);
        if (br < SECTOR_BYTES)
            memset(g_blockbuf + br, 0, SECTOR_BYTES - br);
        fpga_spi_xfer_write(FPGA_SPACE_SDRAM, addr, g_blockbuf, SECTOR_BYTES);
    }

    fpga_spi_reg_write(HDD_ACK(u), 1);   /* request serviced */
}


/* Exported from CherryUSB core, no public prototypes. */
extern int  usbh_enumerate(struct usbh_hubport *hport);
extern void usbh_hubport_release(struct usbh_hubport *hport);

/* DMA target: MUST be in the no-cache section like the driver's g_hub_buf,
 * or the CPU reads back a stale cached line (all zeros) after the transfer. */
static USB_NOCACHE_RAM_SECTION USB_MEM_ALIGNX uint8_t sup_status_buf[32];

/* GET_PORT_STATUS clone of the hub driver's static helper. The driver's own
 * wrapper is static, so mirror its roothub split here: an external hub answers
 * over EP0, while the roothub is served synchronously by the HCD's virtual hub
 * (usbh_roothub_control), which reports CONNECTION/ENABLE and the LOWSPEED/
 * HIGHSPEED bits straight out of PORTSC — so the speed derivation below works
 * unchanged for both. hub->parent is NULL on the roothub; never deref it. */
static int sup_get_portstatus(struct usbh_hub *hub, uint8_t port,
                              struct hub_port_status *ps)
{
    struct usb_setup_packet rh_setup;
    struct usb_setup_packet *setup;

    if (hub->is_roothub) {
        setup = &rh_setup;
        setup->bmRequestType = USB_REQUEST_DIR_IN | USB_REQUEST_CLASS |
                               USB_REQUEST_RECIPIENT_OTHER;
        setup->bRequest = HUB_REQUEST_GET_STATUS;
        setup->wValue = 0;
        setup->wIndex = port;
        setup->wLength = 4;
        return usbh_roothub_control(hub->bus, setup, (uint8_t *)ps);
    }

    setup = hub->parent->setup;
    setup->bmRequestType = USB_REQUEST_DIR_IN | USB_REQUEST_CLASS |
                           USB_REQUEST_RECIPIENT_OTHER;
    setup->bRequest = HUB_REQUEST_GET_STATUS;
    setup->wValue = 0;
    setup->wIndex = port;
    setup->wLength = 4;
    int ret = usbh_control_transfer(hub->parent, setup, sup_status_buf);
    if (ret < 0)
        return ret;
    memcpy(ps, sup_status_buf, 4);
    return 0;
}

/* Enumerate devices sitting on already-powered hub ports. CherryUSB's hub
 * driver only reacts to CHANGE events from the hub's interrupt endpoint;
 * after a firmware jump-restart the hub's ports are long powered and the
 * settled devices never generate one (and this hub has no real per-port
 * power switching, so a power-cycle kick does nothing). Do what the driver
 * would do on a connect change: reset the port, then build and enumerate
 * the child hubport (mirrors usbh_hub_events' connect tail).
 *
 * Works on the ROOTHUB as well as external hubs, and that is the only rung
 * that helps when VBUS is held up externally (see usb_vbus_externally_held):
 * a settled root port sits at CCS=1 with no connect-CHANGE pending, so the
 * HCD's connect handler never re-fires and the reset must be issued by hand.
 * usbh_hub_set_feature/clear_feature already dispatch to the HCD's virtual
 * hub for a roothub, and SET_FEATURE(PORT_RESET) lands in the EHCI driver's
 * own usbh_reset_port() — clear PE, assert PR, hold 55 ms, release, poll —
 * so the reset timing is the driver's, not ours. The roothub's nports/bus
 * fields are populated by usbh_hub_initialize(), so the loop below is safe. */
static int usb_hub_adopt_ports(struct usbh_hub *hub)
{
    int adopted = 0;
    struct hub_port_status ps;

    for (uint8_t port = 0; port < hub->nports; port++) {
        struct usbh_hubport *child = &hub->child[port];
        if (child->connected)
            continue;
        if (sup_get_portstatus(hub, port + 1, &ps) < 0)
            continue;
        if (!(ps.wPortStatus & HUB_PORT_STATUS_CONNECTION))
            continue;

        osd_log("USB: ADOPTING HUB PORT %d", port + 1);
        if (usbh_hub_set_feature(hub, port + 1, HUB_PORT_FEATURE_RESET) < 0)
            continue;
        usb_osal_msleep(150);
        if (sup_get_portstatus(hub, port + 1, &ps) < 0)
            continue;
        if ((ps.wPortStatus & HUB_PORT_STATUS_RESET) ||
            !(ps.wPortStatus & HUB_PORT_STATUS_ENABLE)) {
            osd_log("USB: PORT %d NOT ENABLED (%04X)",
                    port + 1, ps.wPortStatus);
            continue;
        }
        if (ps.wPortChange & HUB_PORT_STATUS_C_RESET)
            usbh_hub_clear_feature(hub, port + 1, HUB_PORT_FEATURE_C_RESET);
        if (ps.wPortChange & HUB_PORT_STATUS_C_CONNECTION)
            usbh_hub_clear_feature(hub, port + 1,
                                   HUB_PORT_FEATURE_C_CONNECTION);

        uint8_t speed = (ps.wPortStatus & HUB_PORT_STATUS_HIGH_SPEED)
                            ? USB_SPEED_HIGH
                            : (ps.wPortStatus & HUB_PORT_STATUS_LOW_SPEED)
                                  ? USB_SPEED_LOW
                                  : USB_SPEED_FULL;

        usbh_hubport_release(child);
        memset(child, 0, sizeof(*child));
        child->parent = hub;
        child->depth = (hub->parent ? hub->parent->depth : 0) + 1;
        child->connected = true;
        child->port = port + 1;
        child->speed = speed;
        child->bus = hub->bus;
        child->mutex = usb_osal_mutex_create();

        if (usbh_enumerate(child) < 0) {
            /* Log what we got before releasing: usbh_enumerate() fills in
             * device_desc long before the class-driver step that usually
             * fails, and usbh_hubport_release() does not clear it. CLASS 09
             * is a hub, and a hub that reaches this point but will not attach
             * is almost always one of CherryUSB's two silent -USB_ERR_NOMEM
             * hard limits: bNbrPorts > CONFIG_USBHOST_MAX_EHPORTS, or
             * wTotalLength > CONFIG_USBHOST_REQUEST_BUFFER_LEN. Both only
             * ever print over UART, which no bench machine has attached. */
            osd_log("USB: PORT %d ENUM FAILED %04X:%04X CLASS %02X",
                    port + 1, child->device_desc.idVendor,
                    child->device_desc.idProduct,
                    child->device_desc.bDeviceClass);
            usbh_hubport_release(child);
        } else {
            adopted++;
        }
    }
    return adopted;
}

/* Find a registered hub whose ports have zero connected children — the
 * signature of the silent post-restart stall: CherryUSB's hub driver only
 * reacts to CHANGE events on the hub's interrupt endpoint, and a hub whose
 * ports stayed powered with settled devices never generates any. */
static struct usbh_hub *find_stalled_hub(struct usbh_hub *hub)
{
    if (!hub)
        return NULL;
    int kids = 0;
    for (int i = 0; i < CONFIG_USBHOST_MAX_EHPORTS; i++) {
        struct usbh_hubport *p = &hub->child[i];
        if (!p->connected)
            continue;
        kids++;
        if (p->self) {
            struct usbh_hub *deeper = find_stalled_hub(p->self);
            if (deeper)
                return deeper;
        }
    }
    return (!hub->is_roothub && hub->connected && kids == 0) ? hub : NULL;
}

/* Count connected non-hub devices under a (root)hub — 0 while enumeration
 * of everything useful has failed, whatever the topology. */
static int usb_leaf_count(struct usbh_hub *hub)
{
    int n = 0;
    if (!hub)
        return 0;
    for (int i = 0; i < CONFIG_USBHOST_MAX_EHPORTS; i++) {
        struct usbh_hubport *p = &hub->child[i];
        if (!p->connected)
            continue;
        if (p->self)
            n += usb_leaf_count(p->self);
        else
            n++;
    }
    return n;
}

/* BL616 USB block registers used by the enumeration supervisor. */
#define USB_PORTSC_ADDR  0x20072030u   /* bit0 = CCS, root-port connect status */
#define USB_OTG_CSR_ADDR 0x20072080u   /* bit5 = A_BUS_DROP_HOV, bit4 = A_BUS_REQ_HOV */

/* Is something other than us driving VBUS? A self-powered hub that back-feeds
 * the rail (USB-C PD-passthrough hubs do this by design) leaves us unable to
 * power-cycle the downstream tree at all, which makes every VBUS-based
 * recovery rung inert.
 *
 * The OTG core cannot answer this directly: bflb_usb_phy_init() puts VBUS-valid
 * into SOFTWARE-FORCED mode (sets PDS_REG_USB_VBUS_VALID_FORCE, clears
 * VALID_FROM_PHY and VALID_FROM_GPIO), so the valid bit reads asserted no
 * matter what the rail is actually doing — reading it back would tell us
 * nothing. Probe the effect instead: drop VBUS briefly and watch the root port.
 * A rail we own collapses the device's D+ pull-up and CCS clears; if CCS
 * survives the drop, someone else is holding VBUS up.
 *
 * 300 ms is for pull-up collapse only, not the full >1 s discharge the VBUS
 * CYCLE rung needs, so this stays cheap enough to run once per stall episode. */
static bool usb_vbus_externally_held(void)
{
    volatile uint32_t *otg = (volatile uint32_t *)USB_OTG_CSR_ADDR;
    uint32_t v;

    v = *otg;
    *otg = (v | (1u << 5)) & ~(1u << 4);       /* DROP=1, REQ=0 -> VBUS off */
    usb_osal_msleep(300);
    bool held = (*(volatile uint32_t *)USB_PORTSC_ADDR & 1u) != 0;
    v = *otg;
    *otg = (v & ~(1u << 5)) | (1u << 4);       /* DROP=0, REQ=1 -> VBUS on  */
    /* Let the port re-register the connect before returning: the caller runs
     * an adopt pass immediately, and at 50 ms the root port still reported no
     * CONNECTION, so the first rung was silently wasted (observed on the bench
     * as ROOT PORT 1/5 -> ADOPTED 0 with no ADOPTING line, then a working
     * ROOT PORT 2/5 eight seconds later). */
    usb_osal_msleep(500);

    return held;
}

void disk_poll(void)
{
    /* Stamp the actual Apple /RES release the moment it is observable -- the
     * FPGA can release on its own native timer (v2+ gateware) BEFORE any 0x2E
     * write, so poll from the top of every tick rather than from the release
     * path (which made the stamp an upper bound). One reg read per 2 ms tick,
     * and only until the release is seen. */
    if (!bt_reset_released()) {
        const uint8_t status = fpga_spi_reg_read(0x06);
        if (status != 0xFFu && (status & FPGA_STATUS_A2BUS_RESET_N))
            bt_mark(BT_RST_RELEASED);
    }

    if (g_remount_req) {
        g_remount_req = false;
        g_remounting  = true;
        disk_remount();
        g_remounting  = false;
    }

    /* Apple II reset release: the FPGA holds the Apple II in RESET from
     * power-on (reg 0x2E, bl616_spi_connector) so the autoboot slot scan does
     * not run before storage is up. Release as soon as a (re)mount has found
     * at least one volume, or after a deadline so a machine with no media
     * still boots. The FPGA has its own 15 s backstop should we never write. */
    {
        static bool s_released = false;
        static uint64_t next_retry_us = 0;
        if (!s_released) {
            bool any = false;
            for (int v = 0; v < NDRV; v++) any = any || g_mounted[v];
            for (int u = 0; u < NHDD; u++) any = any || g_hdd_mounted[u];
            if (any) bt_mark(BT_MOUNT_FOUND);
            const uint64_t now_us = bflb_mtimer_get_time_us();
            const bool deadline = now_us > 7000000u;
            if ((deadline || (any && !g_remount_req)) &&
                now_us >= next_retry_us) {
                next_retry_us = now_us + 100000u;
                /* 0x6B may release /RES: verify audio FIRST. */
                const bool audio_ok = menu_audio_apply_saved_before_release();
                bool slots_ok = g_slots_applied_early;
                if (!slots_ok && audio_ok && !bt_reset_released()) {
                    slots_ok = true;
                    for (int i = 0; i < 8; i++) {
                        uint8_t c = settings_slot_wire(i);
                        bool good = false;
                        for (int a = 0; a < 5 && !good; a++) {
                            fpga_spi_reg_write((uint8_t)(0x60 + i), c);
                            good = fpga_spi_reg_read((uint8_t)(0x60 + i)) == c;
                        }
                        slots_ok = slots_ok && good;
                    }
                    if (slots_ok) {
                        fpga_spi_reg_write(REG_CARDROM_REL, 1);
                        fpga_spi_reg_write(0x6B, 1);
                        g_slots_applied_early = true;
                        bt_mark(BT_SLOTS_APPLIED);
                    }
                }
                /* Retry without blocking disk/media service. At the existing
                 * seven-second deadline, explicitly allow degraded boot;
                 * never strobe an unverified map or re-strobe a running bus. */
                if ((audio_ok && slots_ok) || deadline || bt_reset_released()) {
                    if (!audio_ok || !slots_ok)
                        osd_log("M4 BOOT DEGRADED: AUDIO=%u SLOTS=%u",
                                (unsigned)audio_ok, (unsigned)slots_ok);
                    osd_log("SLOTS: %d %d %d %d %d %d %d %d",
                            fpga_spi_reg_read(0x60), fpga_spi_reg_read(0x61),
                            fpga_spi_reg_read(0x62), fpga_spi_reg_read(0x63),
                            fpga_spi_reg_read(0x64), fpga_spi_reg_read(0x65),
                            fpga_spi_reg_read(0x66), fpga_spi_reg_read(0x67));
                    fpga_spi_reg_write(REG_CARDROM_REL, 1);
                    bt_mark(BT_RST_WRITE);
                    int rst_ok = 0;
                    for (int a = 0; a < 5; a++) {
                        fpga_spi_reg_write(0x2E, 1);
                        if (fpga_spi_reg_read(0x2E) & 0x01) { rst_ok = 1; break; }
                        bflb_mtimer_delay_us(50);
                    }
                    s_released = true;
                    osd_log("A2: RESET RELEASED%s%s", any ? "" : " (NO MEDIA)",
                            rst_ok ? "" : " (0x2E UNCONFIRMED)");
                }
            }
        }
        /* (BT_RST_RELEASED is stamped at the top of disk_poll, independent of
         * this release path -- the FPGA may release on its own timer.) */
    }

    /* Single-pass FatFS console picker scan: directory contents can be 500+
     * modules, so read up to DISK_LIST_MAX and sort ONE snapshot afterwards.
     * The old two-pass readdir() and 2-second menu timeout could report an
     * empty folder while a slow SD scan was still in progress.
     * All FatFS calls remain exclusively on the disk thread. */
    fs_service();

    if (g_list_req) {
        /* Timing is instrumentation only. Record each stage so we can
         * distinguish SD/FPGA SPI tunnel sector I/O from sorting overhead
         * in 39-folder vs 506-MOD directories. Uint32 arithmetic tolerates
         * the 32-bit microsecond counter wrapping mid-scan. */
        const uint32_t scan_start_us=(uint32_t)bflb_mtimer_get_time_us();
        uint32_t opendir_end_us=scan_start_us;
        uint32_t readdir_end_us=scan_start_us;
        unsigned raw_seen=0u, directories=0u, mod_files=0u;
        unsigned nonmods=0u, mod_prefixes=0u, too_long=0u;
        picker_catalog_reset();
        g_list_fr=FR_OK;
        DIR dir;
        FILINFO fno;
        FRESULT fr=f_opendir(&dir,g_list_path);
        opendir_end_us=(uint32_t)bflb_mtimer_get_time_us();
        if(fr!=FR_OK) {
            g_list_fr=(int)fr;
            osd_log("PICK DIR OPEN FAIL: %s FR=%d",g_list_path,(int)fr);
        } else {
            for(;;) {
                fr=f_readdir(&dir,&fno);
                if(fr!=FR_OK) {
                    g_list_fr=(int)fr;
                    osd_log("PICK DIR READ FAIL: %s FR=%d",g_list_path,(int)fr);
                    break;
                }
                if(!fno.fname[0])break; /* normal EOF */
                ++raw_seen;
                if(fno.fname[0]=='.' || fno.fname[0]=='_')
                    continue;
                const bool is_dir=(fno.fattrib & AM_DIR)!=0;
                if(!is_dir) {
                    bool match=false;
                    for(int e=0;g_list_exts[e] && !match;e++) {
                        match=has_ext(fno.fname,g_list_exts[e]);
                        if(!match && !strcmp(g_list_exts[e],"mod"))
                            match=mod_filename_matches(fno.fname);
                    }
                    if(!match) {
                        ++nonmods;
                        continue;
                    }
                    if(!has_ext(fno.fname,"mod") &&
                       mod_filename_matches(fno.fname))
                        ++mod_prefixes;
                }
                if(strlen(fno.fname)>=DISK_LIST_NAME_CAP) {
                    ++too_long;
                    continue;
                }
                const int append_fr=picker_catalog_append(fno.fname,is_dir);
                if(append_fr!=0) {
                    g_list_fr=append_fr;
                    osd_log("PICK LIMIT RC=%d N=%u B=%u",append_fr,
                            picker_catalog_count(),picker_catalog_used());
                    break; /* never publish a partial successful snapshot */
                }
                if(is_dir)++directories; else ++mod_files;
            }
            fr=f_closedir(&dir);
            if(fr!=FR_OK && g_list_fr==FR_OK) {
                g_list_fr=(int)fr;
                osd_log("PICK DIR CLOSE FAIL: %s FR=%d",g_list_path,(int)fr);
            }
        }
        readdir_end_us=(uint32_t)bflb_mtimer_get_time_us();
        if(g_list_fr==FR_OK) picker_catalog_sort();
        const uint32_t sort_end_us=(uint32_t)bflb_mtimer_get_time_us();
        osd_log("PICK DIR: %s raw=%u dirs=%u mods=%u other=%u prefix=%u long=%u rc=%d",
                g_list_path,raw_seen,directories,mod_files,
                nonmods,mod_prefixes,too_long,g_list_fr);
        osd_log("PICK PACKED: N=%u BYTES=%u/%u",picker_catalog_count(),
                picker_catalog_used(),(unsigned)PICKER_NAME_BYTES);
        osd_log("PICK TIMING: /%s",g_list_path);
        osd_log("  OPEN=%lu READ=%lu SORT=%lu ms",
                (unsigned long)((opendir_end_us-scan_start_us)/1000u),
                (unsigned long)((readdir_end_us-opendir_end_us)/1000u),
                (unsigned long)((sort_end_us-readdir_end_us)/1000u));
        g_list_req=false;
        __atomic_store_n(&g_list_done,true,__ATOMIC_RELEASE);
        heap_diag_snapshot("PICK READY");
    }

    for (int v = 0; v < NDRV; v++)
        serve_drive(v);
    for (int u = 0; u < NHDD; u++)
        serve_hdd(u);

    /* Firmware self-update: staged one chunk per poll (FatFS + flash both
     * belong to this thread); the commit phase never returns. */
    fwupdate_poll();
    fpgaupdate_poll();

    /* USB enumeration supervisor. The jump-restart path (fwupdate) re-inits
     * a USB stack whose devices are already up and settled, and CherryUSB's
     * bring-up intermittently loses the race: the port connects (and even
     * the hub can enumerate) but downstream devices never appear, silently.
     * Detect "something on the port but zero usable devices" sustained for
     * 8 s and recycle the whole stack (deinit -> USB block reset -> PHY off
     * -> init). Harmless on cold boots: devices enumerate long before the
     * trigger. Capped so a genuinely empty hub doesn't recycle forever. */
    {
        static uint32_t sup_cnt;
        static int      stall_s, attempts;
        static bool     vbus_held;
        if (++sup_cnt >= 500) {          /* ~1 s of 2 ms polls */
            sup_cnt = 0;
            uint32_t portsc = *(volatile uint32_t *)USB_PORTSC_ADDR;
            int leaves = usb_leaf_count(&g_usbhost_bus[0].hcd.roothub);
            if ((portsc & 1u) && leaves == 0)
                stall_s++;
            else {
                stall_s = 0;
                if (leaves > 0) {
                    attempts  = 0;
                    vbus_held = false;
                }
            }
            if (stall_s >= 8 && attempts < 5) {
                attempts++;
                stall_s = 0;

                /* Probe VBUS ownership once per stall episode. If an external
                 * source holds the rail we skip the VBUS CYCLE rung entirely:
                 * it cannot drop a rail it does not drive, so it would burn
                 * two attempts (~2.5 s each) doing provably nothing. */
                if (attempts == 1) {
                    vbus_held = usb_vbus_externally_held();
                    if (vbus_held)
                        osd_log("USB: VBUS HELD EXTERNALLY");
                }

                struct usbh_hub *stalled =
                    find_stalled_hub(&g_usbhost_bus[0].hcd.roothub);
                if (stalled && attempts == 1) {
                    osd_log("USB: ENUM STALLED - ADOPT %d/5", attempts);
                    int n = usb_hub_adopt_ports(stalled);
                    osd_log("USB: ADOPTED %d DEVICE(S)", n);
                } else if (attempts <= 2 || (vbus_held && attempts <= 4)) {
                    /* Root-port rung. The failure this catches is a root port
                     * that is settled at CCS=1 with no connect-CHANGE pending
                     * — the HCD's connect handler only fires on the change, so
                     * nothing ever enumerates and the hub device itself never
                     * gets an address. Needs no VBUS control, so it is the one
                     * rung that still works against a back-fed rail. */
                    osd_log("USB: ENUM STALLED - ROOT PORT %d/5", attempts);
                    int n = usb_hub_adopt_ports(&g_usbhost_bus[0].hcd.roothub);
                    osd_log("USB: ADOPTED %d DEVICE(S)", n);
                } else if (attempts <= 4) {
                    /* Real power cycle for the downstream tree: >1 s VBUS
                     * drop fully discharges the hub (a short brownout
                     * zombies its port controller: EP0 alive, all ports
                     * report unpowered, SET PORT_POWER ignored). Reconnect
                     * then arrives as a genuine root-port connect change
                     * and the whole tree enumerates as on a cold boot. */
                    osd_log("USB: ENUM STALLED - VBUS CYCLE %d/5", attempts);
                    volatile uint32_t *otg =
                        (volatile uint32_t *)USB_OTG_CSR_ADDR;
                    uint32_t v = *otg;
                    v |= (1u << 5);            /* USB_A_BUS_DROP_HOV */
                    v &= ~(1u << 4);           /* USB_A_BUS_REQ_HOV  */
                    *otg = v;
                    usb_osal_msleep(1200);
                    v = *otg;
                    v &= ~(1u << 5);
                    v |= (1u << 4);
                    *otg = v;
                } else {
                    osd_log("USB: ENUM STALLED - RECYCLE %d/5", attempts);
                    usbh_deinitialize(0);
                    GLB_AHB_MCU_Software_Reset(GLB_AHB_MCU_SW_EXT_USB);
                    PDS_Turn_Off_USB();
                    usb_osal_msleep(100);
                    usbh_initialize(0, 0x20072000u);
                }
            }
        }
    }

}

/* ---- menu accessors (see disk.h) ----------------------------------------- */
void disk_get_floppy_info(int v, disk_info_t *out)
{
    memset(out, 0, sizeof(*out));
    if (v < 0 || v >= NDRV)
        return;
    out->mounted  = g_mounted[v];
    out->writable = g_writable[v];
    {   /* display the basename (paths can exceed the label width) */
        const char *n = g_imgname[v][0] ? g_imgname[v] + 3 : "";
        const char *slash = strrchr(n, '/');
        snprintf(out->name, sizeof(out->name), "%s", slash ? slash + 1 : n);
    }
    if (g_mounted[v])
        snprintf(out->detail, sizeof(out->detail), "%s %s",
                 g_fmt[v] == FMT_NIB ? "NIB" :
                 (g_order[v] == GCR_ORDER_PRODOS ? "PO" : "DSK"),
                 g_writable[v] ? "RW" : "RO");
}

void disk_get_hdd_info(int u, disk_info_t *out)
{
    memset(out, 0, sizeof(*out));
    if (u < 0 || u >= NHDD)
        return;
    out->mounted  = g_hdd_mounted[u];
    out->writable = g_hdd_writable[u];
    {
        const char *n = g_hdd_name[u][0] ? g_hdd_name[u] + 3 : "";
        const char *slash = strrchr(n, '/');
        snprintf(out->name, sizeof(out->name), "%s", slash ? slash + 1 : n);
    }
    if (g_hdd_mounted[u])
        snprintf(out->detail, sizeof(out->detail), "%luBLK %s",
                 (unsigned long)g_hdd_blocks[u],
                 g_hdd_writable[u] ? "RW" : "RO");
}

bool disk_backend_is_usb(void)
{
    /* USB presence does NOT imply the USB drive is selected: STORAGE may
     * explicitly choose SD while a USB stick remains connected. */
    return disk_io_backend_is_usb();
}

bool disk_remount_pending(void)
{
    return g_remount_req || g_remounting;
}

/* ---- async FS proxy (see disk.h) ---------------------------------------- */
#define FS_IDLE 0
#define FS_PEND 1
#define FS_DONE 2
#define FS_CLAIM 3 /* producer owns submission slot, pointer not published */
#define FS_RUN 4   /* disk task owns the live request; never cancel/free */
static fs_req_t *volatile g_fs_req;
static volatile int       g_fs_state = FS_IDLE;
static volatile int       g_fs_fr;
static uint32_t g_fs_fg_waiters,g_fs_bg_waiters,g_fs_fg_streak;
static uint32_t g_fs_async_since,g_fs_post_us;
static FIL                g_fs_fil;
static DIR                g_fs_dir;
static bool               g_fs_fil_open, g_fs_dir_open;
/* Dedicated MOD handle, never alias FTP's g_fs_fil. FatFS remains owned
 * exclusively by disk-thread service dispatch. */
static FIL                g_mod_fil;
static bool               g_mod_fil_open;
static FIL g_inst_fil;
static bool g_inst_fil_open;
static FIL g_trace_fil;
static bool g_trace_fil_open;
/* Dedicated jukebox enumerator, separate from FTP's g_fs_dir. */
static DIR                g_mod_dir;
static bool               g_mod_dir_open;
/* M2: exclusive Apple UI folder cursor; disk task remains FatFS owner. */
static DIR                g_media_dir;
static bool               g_media_dir_open;

bool disk_prepare_fpga_update(void)
{
    /* The disk thread is the exclusive FatFS owner. Never start erasing
     * the core during a remote file transfer or active trace writer. */
    int state=__atomic_load_n(&g_fs_state,__ATOMIC_ACQUIRE);
#ifdef A2_NTP_DIRECT
    if(g_ntp_fil_open)return false;
#endif
    if(disk_remount_pending() || g_fs_fil_open || g_trace_fil_open ||
       state==FS_PEND || state==FS_CLAIM || state==FS_RUN)
        return false;
    for(int v=0;v<NDRV;++v)
        if(g_mounted[v] && g_writable[v] && f_sync(&g_img[v])!=FR_OK)
            return false;
    for(int u=0;u<NHDD;++u)
        if(g_hdd_mounted[u] && g_hdd_writable[u] && f_sync(&g_hdd_img[u])!=FR_OK)
            return false;
    /* No subsequent disk_poll will run on a successful terminal commit. */
    return true;
}

/* FTP/trace are background; host catalogs, MOD, instruments and NTP
 * compete in the foreground lane. Disk II/SmartPort keep existing
 * disk_poll priority. No request is preempted during a FatFS operation. */
static bool fs_foreground(fs_op_t op)
{
    switch(op){
    case FSOP_OPEN_R:case FSOP_OPEN_W:case FSOP_READ:case FSOP_WRITE:
    case FSOP_CLOSE:case FSOP_DELETE:case FSOP_RENAME:case FSOP_MKDIR:
    case FSOP_RMDIR:case FSOP_STAT:case FSOP_LIST_OPEN:case FSOP_LIST_NEXT:
    case FSOP_LIST_CLOSE:case FSOP_FTP_READ_TIMED:case FSOP_FTP_WRITE_TIMED:
    case FSOP_TRACE_OPEN:case FSOP_TRACE_WRITE:case FSOP_TRACE_CLOSE:
        return false;
    default:return true;
    }
}
static bool fs_ntp(fs_op_t op)
{
    return op==FSOP_NTP_OPEN || op==FSOP_NTP_READ ||
           op==FSOP_NTP_CLOSE || op==FSOP_NTP_DIAG_READ_AT;
}
static uint32_t fs_now(void){return (uint32_t)bflb_mtimer_get_time_us();}
static unsigned fs_fg_demand(void)
{
    unsigned n=__atomic_load_n(&g_fs_fg_waiters,__ATOMIC_ACQUIRE);
    uint32_t t=__atomic_load_n(&g_fs_async_since,__ATOMIC_ACQUIRE);
    /* The async media scan retries every service pass. Expiry prevents
     * an abandoned request from reserving the broker indefinitely. */
    return n+(t && fs_qos_lease_live(fs_now(),t,50000u)?1u:0u);
}
static bool fs_claim(bool fg)
{
    unsigned f=fs_fg_demand(),b=__atomic_load_n(&g_fs_bg_waiters,__ATOMIC_ACQUIRE);
    unsigned streak=__atomic_load_n(&g_fs_fg_streak,__ATOMIC_ACQUIRE);
    if(!fs_qos_allowed(fg,f,b,streak))return false;
    int expected=FS_IDLE;
    if(!__atomic_compare_exchange_n(&g_fs_state,&expected,FS_CLAIM,
                    false,__ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE))return false;
    /* Recheck after acquiring to close the arrival-vs-claim window.
     * No request pointer has been published yet. */
    f=fs_fg_demand();b=__atomic_load_n(&g_fs_bg_waiters,__ATOMIC_ACQUIRE);
    streak=__atomic_load_n(&g_fs_fg_streak,__ATOMIC_ACQUIRE);
    if(!fs_qos_allowed(fg,f,b,streak)){
        __atomic_store_n(&g_fs_state,FS_IDLE,__ATOMIC_RELEASE);
        return false;
    }
    __atomic_store_n(&g_fs_fg_streak,fs_qos_next_streak(fg,b,streak),__ATOMIC_RELEASE);
    return true;
}
static void fs_publish(fs_req_t *r,uint32_t start)
{
    r->out=0;r->queue_us=r->service_us=0;
    g_fs_post_us=fs_now();r->claim_us=g_fs_post_us-start;
    g_fs_req=r;
    __atomic_store_n(&g_fs_state,FS_PEND,__ATOMIC_RELEASE);
}
/* No printf or OSD mutex in the deep blocking broker path. A one-record
 * nonblocking mailbox is shared by producers; count lost reports explicitly.
 * State 0=empty, 1=private producer/consumer, 2=published. */
enum { FS_DIAG_SLOW=1,FS_DIAG_CLAIM,FS_DIAG_QUEUE,FS_DIAG_RUN };
typedef struct {
    uint32_t kind,op,claim,queue,run;
    int rc;
    disk_io_diag_t io;
} fs_diag_t;
static fs_diag_t g_fs_diag;
static uint32_t g_fs_diag_state,g_fs_diag_dropped;
static void fs_diag_record(const fs_req_t *r,int rc,unsigned kind,uint32_t run,
                           const disk_io_diag_t *io)
{
    uint32_t expected=0;
    if(!__atomic_compare_exchange_n(&g_fs_diag_state,&expected,1u,false,
                                   __ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE)){
        __atomic_fetch_add(&g_fs_diag_dropped,1u,__ATOMIC_RELAXED);
        return;
    }
    g_fs_diag=(fs_diag_t){.kind=kind,.op=r->op,.claim=r->claim_us,
                         .queue=kind==FS_DIAG_RUN?0u:r->queue_us,.run=run,.rc=rc};
    if(io)g_fs_diag.io=*io;
    __atomic_store_n(&g_fs_diag_state,2u,__ATOMIC_RELEASE);
}
static void fs_slow(const fs_req_t *r,int rc)
{
    /* Include background FTP operations; R6 only logged foreground. */
    if(r->service_us<=100000u &&
       (r->claim_us>100000u || r->queue_us>100000u))
        fs_diag_record(r,rc,FS_DIAG_SLOW,r->service_us,NULL);
}
void disk_fs_diag_poll(void)
{
    uint32_t expected=2u;
    if(!__atomic_compare_exchange_n(&g_fs_diag_state,&expected,1u,false,
                                   __ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE))return;
    fs_diag_t d=g_fs_diag;
    __atomic_store_n(&g_fs_diag_state,0u,__ATOMIC_RELEASE);
    osd_log("FS R6A EVENT=%u OP=%u RC=%d",(unsigned)d.kind,(unsigned)d.op,d.rc);
    osd_log("FS R6A US CLAIM=%lu QUEUE=%lu RUN=%lu",
            (unsigned long)d.claim,(unsigned long)d.queue,(unsigned long)d.run);
    if(d.io.calls)
        osd_log("FS R6A SD N=%lu SEC=%lu E=%lu",(unsigned long)d.io.calls,
                (unsigned long)d.io.sectors,(unsigned long)d.io.errors);
    if(d.io.calls)
        osd_log("FS R6A SD US TOTAL=%lu MAX=%lu",(unsigned long)d.io.us,
                (unsigned long)d.io.max_us);
    uint32_t dropped=__atomic_exchange_n(&g_fs_diag_dropped,0u,__ATOMIC_ACQ_REL);
    if(dropped)osd_log("FS R6A DIAG DROPPED=%lu",(unsigned long)dropped);
}
int disk_fs_request(fs_req_t *r)
{
    if(!r)return -1;
    const bool fg=fs_foreground(r->op),ntp=fs_ntp(r->op);
    uint32_t *waiters=fg?&g_fs_fg_waiters:&g_fs_bg_waiters;
    const uint32_t start=fs_now();
    __atomic_fetch_add(waiters,1u,__ATOMIC_ACQ_REL);
    while(!fs_claim(fg)){
        /* Safe to fail before publication; no caller pointer is live.
         * NTP host has a finite per-command ACK deadline. */
        if(ntp && (uint32_t)(fs_now()-start)>=250000u){
            __atomic_fetch_sub(waiters,1u,__ATOMIC_ACQ_REL);
            r->claim_us=fs_now()-start;r->queue_us=r->service_us=r->out=0;
            fs_diag_record(r,-1,FS_DIAG_CLAIM,0u,NULL);
            return -1;
        }
        usb_osal_msleep(1);
    }
    __atomic_fetch_sub(waiters,1u,__ATOMIC_ACQ_REL);
    fs_publish(r,start);
    bool warned=false;
    while(__atomic_load_n(&g_fs_state,__ATOMIC_ACQUIRE)!=FS_DONE){
        uint32_t elapsed=fs_now()-g_fs_post_us;
        if(ntp && elapsed>=350000u){
            int expected=FS_PEND;
            /* Only cancel a job that the disk task has NOT taken.
             * FS_RUN protects all stack buffers until real completion. */
            if(__atomic_compare_exchange_n(&g_fs_state,&expected,FS_CLAIM,
                          false,__ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE)){
                r->queue_us=elapsed;
                g_fs_req=NULL;
                __atomic_store_n(&g_fs_state,FS_IDLE,__ATOMIC_RELEASE);
                fs_diag_record(r,-1,FS_DIAG_QUEUE,0u,NULL);
                return -1;
            }
            if(!warned && expected==FS_RUN){
                warned=true;
                /* Do not read disk-task-owned fields during FS_RUN. */
                fs_diag_record(r,0,FS_DIAG_RUN,elapsed,NULL);
            }
        }
        usb_osal_msleep(1);
    }
    const int result=g_fs_fr;
    g_fs_req=NULL;
    __atomic_store_n(&g_fs_state,FS_IDLE,__ATOMIC_RELEASE);
    fs_slow(r,result);
    /* Report real result, not a false failure after a successful mutation. */
    return result;
}
bool disk_fs_try_submit(fs_req_t *r)
{
    if(!r)return false;
    const uint32_t now=fs_now();
    __atomic_store_n(&g_fs_async_since,now?now:1u,__ATOMIC_RELEASE);
    if(!fs_claim(true))return false;
    __atomic_store_n(&g_fs_async_since,0u,__ATOMIC_RELEASE);
    fs_publish(r,now);
    return true;
}
bool disk_fs_try_complete(fs_req_t *r,int *result)
{
    if(!r || __atomic_load_n(&g_fs_state,__ATOMIC_ACQUIRE)!=FS_DONE ||
       g_fs_req!=r)return false;
    const int fr=g_fs_fr;
    g_fs_req=NULL;
    __atomic_store_n(&g_fs_state,FS_IDLE,__ATOMIC_RELEASE);
    if(result)*result=fr;
    fs_slow(r,fr);
    return true;
}

bool disk_path_mounted(const char *path)
{
    char full[SETTINGS_NAME_LEN + 4];
    snprintf(full, sizeof(full), "0:/%s", path);
    for (int v = 0; v < NDRV; v++)
        if (g_fmt[v] != FMT_NONE && !strcasecmp(full, g_imgname[v]))
            return true;
    for (int u = 0; u < NHDD; u++)
        if (g_hdd_name[u][0] && !strcasecmp(full, g_hdd_name[u]))
            return true;
    return false;
}

/* Execute one bounded step of the pending FS job (disk thread only). READ
 * and WRITE move at most one r->len chunk (<=4 KB from ftpd) per poll so
 * track serving keeps its cadence; everything else completes in one step. */
static void fs_service(void)
{
    int expected=FS_PEND;
    if(!__atomic_compare_exchange_n(&g_fs_state,&expected,FS_RUN,
                    false,__ATOMIC_ACQ_REL,__ATOMIC_ACQUIRE))return;
    fs_req_t *r=g_fs_req;
    if(!r){g_fs_fr=FR_INVALID_PARAMETER;
        __atomic_store_n(&g_fs_state,FS_DONE,__ATOMIC_RELEASE);return;}
    const uint32_t run_start=fs_now();
    r->queue_us=run_start-g_fs_post_us;
    disk_io_diag_begin();
    char full[SETTINGS_NAME_LEN + 4];
    FRESULT fr = FR_OK;
    UINT n = 0;

#ifdef A2_NTP_DIRECT
    /* FatFS FF_FS_LOCK=0: deny mutations during source snapshot.
     * Directory listings and read-only FTP remain independent. */
    if(g_ntp_fil_open && (r->op==FSOP_OPEN_W || r->op==FSOP_WRITE ||
        r->op==FSOP_FTP_WRITE_TIMED || r->op==FSOP_DELETE ||
        r->op==FSOP_RENAME || r->op==FSOP_RMDIR || r->op==FSOP_MKDIR ||
        r->op==FSOP_TRACE_OPEN || r->op==FSOP_TRACE_WRITE)){
        r->service_us=fs_now()-run_start;
        g_fs_fr=FR_DENIED;
        __atomic_store_n(&g_fs_state,FS_DONE,__ATOMIC_RELEASE);
        return;
    }
#endif
    switch (r->op) {
#ifdef A2_NTP_DIRECT
    case FSOP_NTP_DIAG_READ_AT:
    case FSOP_NTP_OPEN:
        if(g_ntp_fil_open || g_ftp_write_open || g_trace_fil_open ||
           disk_remount_pending() || disk_backend_is_usb()){
            fr=FR_DENIED;break;
        }
        if(!r->path || !r->path[0] || r->path[0]=='/' ||
           strstr(r->path,"..") || strchr(r->path,':') ||
           strchr(r->path,'\\') || strlen(r->path)+4u>=sizeof(full) ||
           disk_path_mounted(r->path)){
            fr=FR_INVALID_NAME;break;
        }
        snprintf(full,sizeof(full),"0:/%s",r->path);
        fr=f_open(&g_ntp_fil,full,FA_READ);
        g_ntp_fil_open=(fr==FR_OK);
        if(fr==FR_OK && r->op==FSOP_NTP_DIAG_READ_AT){
            /* Single broker operation, no persistent additional FIL and no
             * FTP/MOD handle alias. Never change the staged SDRAM. */
            if(!r->buf || !r->len || r->len>32u ||
               f_size(&g_ntp_fil)!=r->size || r->offset>=r->size ||
               r->len>r->size-r->offset)fr=FR_INVALID_PARAMETER;
            else{
                fr=f_lseek(&g_ntp_fil,(FSIZE_t)r->offset);
                if(fr==FR_OK)fr=f_read(&g_ntp_fil,r->buf,r->len,&n);
                if(fr==FR_OK)r->out=n;
            }
            FRESULT close_fr=f_close(&g_ntp_fil);
            if(close_fr==FR_OK)g_ntp_fil_open=false;
            else fr=close_fr;
        }else if(fr==FR_OK)r->size=(uint32_t)f_size(&g_ntp_fil);
        break;
    case FSOP_NTP_READ:
        fr=g_ntp_fil_open && !disk_remount_pending() && r->len<=1024u ?
            f_read(&g_ntp_fil,r->buf,r->len,&n):FR_NOT_ENABLED;
        r->out=n;break;
    case FSOP_NTP_CLOSE:
        if(g_ntp_fil_open){
            fr=f_close(&g_ntp_fil);
            if(fr==FR_OK)g_ntp_fil_open=false;
        }
        break;
#endif
    case FSOP_TRACE_OPEN:
        if (g_trace_fil_open) {
            f_close(&g_trace_fil);
            g_trace_fil_open=false;
        }
        // Never overwrite existing traces or alias the FTP/MOD handles.
        for (unsigned i=0; i<100; ++i) {
            snprintf(r->name,sizeof(r->name),"MBTRACE%02u.BIN",i);
            snprintf(full,sizeof(full),"0:/%s",r->name);
            fr=f_open(&g_trace_fil,full,FA_WRITE|FA_CREATE_NEW);
            if (fr!=FR_EXIST) break;
        }
        g_trace_fil_open=(fr==FR_OK);
        break;
    case FSOP_TRACE_WRITE:
        fr=g_trace_fil_open ? f_write(&g_trace_fil,r->buf,r->len,&n)
                           : FR_NOT_ENABLED;
        r->out=n;
        break;
    case FSOP_TRACE_CLOSE:
        if (g_trace_fil_open) {
            fr=f_close(&g_trace_fil);
            g_trace_fil_open=false;
        }
        break;
    case FSOP_INST_OPEN:
        if (g_inst_fil_open) {
            f_close(&g_inst_fil);
            g_inst_fil_open=false;
        }
        if (!r->path || strstr(r->path,"..") ||
            strlen(r->path)+4u>=sizeof(full) ||
            disk_path_mounted(r->path)) {
            fr=FR_INVALID_NAME;
            break;
        }
        snprintf(full,sizeof(full),"0:/%s",r->path);
        fr=f_open(&g_inst_fil,full,FA_READ);
        g_inst_fil_open=(fr==FR_OK);
        if(fr==FR_OK)r->size=(uint32_t)f_size(&g_inst_fil);
        break;
    case FSOP_INST_READ:
        fr=g_inst_fil_open ? f_read(&g_inst_fil,r->buf,r->len,&n)
                          : FR_NOT_ENABLED;
        r->out=n;
        break;
    case FSOP_INST_CLOSE:
        if(g_inst_fil_open) {
            fr=f_close(&g_inst_fil);
            g_inst_fil_open=false;
        }
        break;
    case FSOP_MOD_OPEN:
        if (g_mod_fil_open) {
            f_close(&g_mod_fil);
            g_mod_fil_open=false;
        }
        if (!r->path || strstr(r->path,"..") ||
            strlen(r->path)+4u>=sizeof(full) ||
            disk_path_mounted(r->path)) {
            fr=FR_INVALID_NAME;
            break;
        }
        snprintf(full,sizeof(full),"0:/%s",r->path);
        fr=f_open(&g_mod_fil,full,FA_READ);
        g_mod_fil_open=(fr==FR_OK);
        if(fr==FR_OK)r->size=(uint32_t)f_size(&g_mod_fil);
        break;
    case FSOP_MOD_READ:
        fr=g_mod_fil_open ? f_read(&g_mod_fil,r->buf,r->len,&n)
                          : FR_NOT_ENABLED;
        r->out=n;
        break;
    case FSOP_MOD_CLOSE:
        if(g_mod_fil_open) {
            fr=f_close(&g_mod_fil);
            g_mod_fil_open=false;
        }
        break;
    case FSOP_MOD_LIST_OPEN:
        if (g_mod_dir_open) {
            f_closedir(&g_mod_dir);
            g_mod_dir_open=false;
        }
        if (!r->path || strstr(r->path,"..") || r->path[0]=='/' ||
            strchr(r->path,':') || strchr(r->path,'\\') ||
            strlen(r->path)+4u>=sizeof(full)) {
            fr=FR_INVALID_NAME;
            break;
        }
        snprintf(full,sizeof(full),"0:/%s",r->path);
        fr=f_opendir(&g_mod_dir,full);
        g_mod_dir_open=(fr==FR_OK);
        break;
    case FSOP_MOD_LIST_NEXT: {
        FILINFO fno;
        r->name[0]=0;
        fr=g_mod_dir_open ? f_readdir(&g_mod_dir,&fno) : FR_NOT_ENABLED;
        if(fr==FR_OK && fno.fname[0]) {
            snprintf(r->name,sizeof(r->name),"%s",fno.fname);
            r->attr=fno.fattrib;
            r->size=(uint32_t)fno.fsize;
        }
        break;
    }
    case FSOP_MOD_LIST_CLOSE:
        if(g_mod_dir_open) {
            fr=f_closedir(&g_mod_dir);
            g_mod_dir_open=false;
        }
        break;
    case FSOP_MEDIA_LIST_OPEN:
        if(g_media_dir_open) {
            f_closedir(&g_media_dir);
            g_media_dir_open=false;
        }
        if(!r->path || strlen(r->path)+4u>=sizeof(full) ||
           strstr(r->path,"..") || r->path[0]=='/' ||
           strchr(r->path,':') || strchr(r->path,'\\')) {
            fr=FR_INVALID_NAME;
            break;
        }
        snprintf(full,sizeof(full),"0:/%s",r->path);
        fr=f_opendir(&g_media_dir,full);
        g_media_dir_open=(fr==FR_OK);
        break;
    case FSOP_MEDIA_LIST_NEXT: {
        FILINFO fno;
        r->name[0]=0;
        fr=g_media_dir_open ? f_readdir(&g_media_dir,&fno) : FR_NOT_ENABLED;
        if(fr==FR_OK && fno.fname[0]) {
            snprintf(r->name,sizeof(r->name),"%s",fno.fname);
            r->attr=fno.fattrib;
            r->size=(uint32_t)fno.fsize;
        }
        break;
    }
    case FSOP_MEDIA_LIST_CLOSE:
        if(g_media_dir_open) {
            fr=f_closedir(&g_media_dir);
            g_media_dir_open=false;
        }
        break;
    case FSOP_OPEN_R:
    case FSOP_OPEN_W:
        if (g_fs_fil_open) {
            f_close(&g_fs_fil);
            g_fs_fil_open = false;
        }
        snprintf(full, sizeof(full), "0:/%s", r->path);
        fr = f_open(&g_fs_fil, full,
                    r->op == FSOP_OPEN_R ? FA_READ
                                         : FA_WRITE | FA_CREATE_ALWAYS);
        g_fs_fil_open = (fr == FR_OK);
#ifdef A2_NTP_DIRECT
        g_ftp_write_open=g_fs_fil_open && r->op==FSOP_OPEN_W;
#endif
        if (fr == FR_OK)
            r->size = (uint32_t)f_size(&g_fs_fil);
        break;
    case FSOP_READ:
        fr = g_fs_fil_open ? f_read(&g_fs_fil, r->buf, r->len, &n)
                           : FR_NOT_ENABLED;
        r->out = n;
        break;
    case FSOP_WRITE:
        fr = g_fs_fil_open ? f_write(&g_fs_fil, r->buf, r->len, &n)
                           : FR_NOT_ENABLED;
        r->out = n;
        break;
    case FSOP_FTP_READ_TIMED:
    case FSOP_FTP_WRITE_TIMED: {
        /* FTP only: two timer reads around FatFS service. Normal MOD,
         * media and disk image paths and broker scheduling are unchanged. */
        const uint32_t start=(uint32_t)bflb_mtimer_get_time_us();
        if(!g_fs_fil_open) fr=FR_NOT_ENABLED;
        else if(r->op==FSOP_FTP_READ_TIMED)
            fr=f_read(&g_fs_fil,r->buf,r->len,&n);
        else fr=f_write(&g_fs_fil,r->buf,r->len,&n);
        r->service_us=(uint32_t)bflb_mtimer_get_time_us()-start;
        r->out=n;
        break;
    }
    case FSOP_CLOSE:
#ifdef A2_NTP_DIRECT
        g_ftp_write_open=false;
#endif
        if (g_fs_fil_open) {
            fr = f_close(&g_fs_fil);
            g_fs_fil_open = false;
        }
        break;
    case FSOP_DELETE:
    case FSOP_MKDIR:
    case FSOP_RMDIR:
        snprintf(full, sizeof(full), "0:/%s", r->path);
        fr = r->op == FSOP_DELETE ? f_unlink(full)
           : r->op == FSOP_MKDIR  ? f_mkdir(full)
                                  : f_unlink(full);   /* rmdir==unlink */
        break;
    case FSOP_RENAME: {
        char full2[SETTINGS_NAME_LEN + 4];
        snprintf(full, sizeof(full), "0:/%s", r->path);
        snprintf(full2, sizeof(full2), "0:/%s", r->path2);
        fr = f_rename(full, full2);
        break;
    }
    case FSOP_STAT: {
        FILINFO fno;
        snprintf(full, sizeof(full), "0:/%s", r->path);
        if (!r->path[0]) {             /* volume root */
            r->size = 0;
            r->attr = AM_DIR;
            fr = FR_OK;
            break;
        }
        fr = f_stat(full, &fno);
        if (fr == FR_OK) {
            r->size  = (uint32_t)fno.fsize;
            r->attr  = fno.fattrib;
            r->fdate = fno.fdate;
            r->ftime = fno.ftime;
        }
        break;
    }
    case FSOP_LIST_OPEN:
        if (g_fs_dir_open) {
            f_closedir(&g_fs_dir);
            g_fs_dir_open = false;
        }
        snprintf(full, sizeof(full), "0:/%s", r->path);
        fr = f_opendir(&g_fs_dir, full);
        g_fs_dir_open = (fr == FR_OK);
        break;
    case FSOP_LIST_NEXT: {
        FILINFO fno;
        r->name[0] = 0;
        fr = g_fs_dir_open ? f_readdir(&g_fs_dir, &fno) : FR_NOT_ENABLED;
        if (fr == FR_OK && fno.fname[0]) {
            snprintf(r->name, sizeof(r->name), "%s", fno.fname);
            r->size  = (uint32_t)fno.fsize;
            r->attr  = fno.fattrib;
            r->fdate = fno.fdate;
            r->ftime = fno.ftime;
        }
        break;
    }
    case FSOP_LIST_CLOSE:
        if (g_fs_dir_open) {
            f_closedir(&g_fs_dir);
            g_fs_dir_open = false;
        }
        break;
    default:
        fr = FR_INVALID_PARAMETER;
        break;
    }

    r->service_us=fs_now()-run_start;
    if(r->service_us>100000u){
        const disk_io_diag_t io=disk_io_diag_snapshot();
        fs_diag_record(r,fr,FS_DIAG_SLOW,r->service_us,&io);
    }
    g_fs_fr = fr;
    __atomic_store_n(&g_fs_state,FS_DONE,__ATOMIC_RELEASE);
}

void disk_list_begin(const char *path, const char *const *exts)
{
    __atomic_store_n(&g_list_done,false,__ATOMIC_RELEASE);
    g_list_fr = FR_OK;
    g_list_exts = exts;
    snprintf(g_list_path, sizeof(g_list_path), "0:/%s", path ? path : "");
    g_list_req  = true;           /* serviced by the next disk_poll */
}

int disk_list_poll_page(disk_list_ent_t *ents,int max,int offset,int *total)
{
    if (!__atomic_load_n(&g_list_done,__ATOMIC_ACQUIRE))return -1;
    /* -1 pending; -2-code is completed with error (100/101/102 limits). */
    if(g_list_fr!=FR_OK)return -2-(int)g_list_fr;
    if(total)*total=(int)picker_catalog_count();
    return picker_catalog_page(ents,max,offset);
}

int disk_list_poll(disk_list_ent_t *ents, int max)
{
    return disk_list_poll_page(ents,max,0,NULL);
}
