// EDU: EDUCATIONAL READING COPY - NOT A BUILD TARGET
// EDU: Baseline: 83b407a5c2a4d93fc513930e039e699ea4886719
// EDU: Original path: boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/fwupdate.c
// EDU: Original blob: 7b6711d2cd6c58a63d98f390ac6e5872d39a0d12
// EDU: Remove only EDU-marked lines to recover the original fetched source.
// EDU: MCU application normally executes directly from flash (XIP). It cannot erase its own instruction
// EDU: stream while still calling XIP-resident routines. The installer stages the candidate in a separate
// EDU: flash region, validates length/CRC, and copies verified data into the stage2 app region with
// EDU: interrupts quiesced and the destructive loop in tightly coupled memory (TCM). All transitive calls
// EDU: and the trap vector must also be TCM-safe, including status beacons; an inlined or flash-resident
// EDU: helper can cause an exception during erase. Preserve Sipeed stage1 at 0 and settings. The warm entry
// EDU: at 0xA0000000 re-runs startup after USB shutdown; real recovery remains via ROM boot mode. The new
// EDU: app address is derived/validated instead of blindly using an unsafe erase base. Do not treat CRC as
// EDU: cryptographic signature or interrupted flash install as automatically recoverable.
// EDU: Original code and notices follow.
/*
 * fwupdate.c — see fwupdate.h for the two-phase design.
 */
#include <stdarg.h>
#include <stdio.h>
#include <string.h>

#include "ff.h"
#include "bflb_core.h"
#include "bflb_flash.h"
#include "bflb_irq.h"
#include "bl616_irq.h"   /* BL616_IRQ_USB */
#include "bflb_l1c.h"
#include "bflb_spi.h"

#include "usb_osal.h"
#include "usbh_core.h"
#include "bl616_hbn.h"
#include "bl616_glb.h"
#include "bl616_pds.h"

#include "osd_console.h"
#include "fwupdate.h"
#include "fpgaupdate.h"
#include "fpga_spi.h"

/* Flash layout (4 MB part; settings live in the last 4 KB sector):
 *   0x000000  Sipeed Stage-1 bootloader (never touched)
 *   0x040000  application (XIP)                       <- FWU_APP_ADDR
 *   0x200000  update staging area                     <- FWU_STAGE_ADDR
 *   0x3FF000  settings blob (settings.c)
 */
#define FWU_STAGE_ADDR  0x200000u
#define FWU_MIN_SIZE    0x10000u                          /* sanity   */
#define FWU_CHUNK       4096u

/* Where does the RUNNING image live in flash? Not a constant: chain-loaded
 * boards (fused Sipeed Stage 1, or friend_20k on unfused boards) run us
 * from 0x40000, but a standalone unfused install runs us from 0x0. The
 * update must be written where THIS image boots from, and the flash
 * controller knows: Stage 1 / BootROM programmed the XIP image offset,
 * which maps flash base+0x1000 (the boot header occupies the first 4 KB)
 * to the code window. */
// EDU: Determine the mapped application flash location from controller/boot configuration.
uint32_t fwupdate_app_base(void)
{
    uint32_t off = bflb_flash_get_image_offset();
    return off >= 0x1000u ? off - 0x1000u : 0u;
}

// EDU: Reject unsafe layout/address values before writing application flash.
static bool app_base_sane(uint32_t base)
{
    return base == 0x0u || base == 0x040000u;
}

static volatile fwu_state_t s_state = FWU_IDLE;
static char     s_path[132];          /* "0:/" + relative path */
static char     s_msg[41];
static FIL      s_file;
static bool     s_file_open;
static uint32_t s_size;
static uint32_t s_off;                /* staging/verify position */
static uint32_t s_crc;                /* running CRC             */
static uint32_t s_file_crc;           /* CRC of the file         */
static bool     s_dirty = true;
static volatile bool s_restart_req;
static uint8_t  s_buf[FWU_CHUNK];

/* ---- commit-time visibility (all TCM) -----------------------------------
 * The 2026-07-08 install wedge: the board froze silently inside the commit
 * and power-cycling left the first app sector erased. A full audit of the
 * .elf shows everything reachable from commit_tcm already lives in TCM or
 * mask ROM, and every SDK/ROM busy-poll is bounded — but the TRAP VECTOR
 * (freertos_risc_v_trap_handler) and the fault hooks in main.c are XIP
 * flash-resident. Any synchronous exception during the commit therefore
 * vectors into the region being erased and wedges the core with no trace.
 * commit_tcm also ignored every bflb_flash_* error and, after a failed CRC,
 * still jumped into the unverified region — executing garbage, which raises
 * exactly such an exception.
 *
 * So: a TCM-resident DebugOverlay beacon (fpga_spi_reg_write_raw is flash-
 * resident and unusable here), a TCM trap stub that paints mcause/mepc
 * instead of wedging invisibly, per-chunk progress, and a halt-with-marker
 * instead of a restart when the commit cannot be verified.
 *
 * Overlay encoding (byte0 @0x07 disambiguates):
 *   0xF1/0xF2 copy/verify phase: 0x0C=chunk, 0x0D=total, 0x0E=flash-op
 *             errors so far, 0x0F=attempt
 *   0xF9      verified OK, jumping to the new image
 *   0xEE      trap during commit: 0x0C=mcause, 0x0D:0E:0F=mepc[23:0]
 *   0xED+0xE3 commit failed CRC twice; halted (recover via UPDATE-button
 *             boot mode + a2n20-mcu-program --stage2, same as power loss)
 */
#define FWU_GLB_BASE      0x20000000u
#define FWU_GPIO_SET_OFF  0xAECu   /* GLB_GPIO_CFG138: 1<<pin drives high */
#define FWU_GPIO_CLR_OFF  0xAF4u   /* GLB_GPIO_CFG140: 1<<pin drives low  */
#define FWU_SPI_CS_PIN    0u       /* fpga_spi.c SPI_CS_PIN (GPIO_PIN_0)  */

static struct bflb_device_s *s_spi0;  /* cached before commit_tcm starts */

/* Prepack these frames into RAM BEFORE rewriting XIP flash. The TCM
 * commit writer uses no strings, formatting, heap, or screen library.
 * Existing MCU 80-column OSD uses adjacent byte lanes swapped (1,0,3,2).
 * Row 19: SDRAM 0x020800 + 0x50*2 + (3<<8) = 0x020BA0.
 * Exactly 80 bytes, aligned full SDRAM words, existing bytewise SPI path. */
enum { FWU_ROW_COPY, FWU_ROW_VERIFY, FWU_ROW_OK, FWU_ROW_FAIL,
       FWU_ROW_TRAP, FWU_ROW_COUNT };
static uint8_t s_commit_rows[FWU_ROW_COUNT][87];

// EDU: Prebuild status output in RAM before XIP flash becomes unavailable.
static void prepare_commit_rows(void)
{
    static const char *const messages[FWU_ROW_COUNT] = {
        "MCU FLASH: PROGRAMMING APPLICATION - DO NOT POWER OFF",
        "MCU FLASH: VERIFYING APPLICATION - DO NOT POWER OFF",
        "MCU FLASH: CRC OK - RESTARTING; IF STUCK, POWER CYCLE",
        "MCU FLASH: VERIFY FAILED - RECOVER WITH PC STAGE2 FLASH",
        "MCU FLASH: CPU EXCEPTION - RECOVER WITH PC STAGE2 FLASH"
    };
    for (unsigned row=0;row<FWU_ROW_COUNT;++row) {
        uint8_t *p=s_commit_rows[row];
        p[0]=0x7f; p[1]=0x12; /* XFER INC, SDRAM space 1, write */
        p[2]=0xa0; p[3]=0x0b; p[4]=0x02;
        p[5]=80; p[6]=0;
        unsigned n=(unsigned)strlen(messages[row]);
        for(unsigned i=0;i<80u;++i) {
            unsigned logical=i^1u;
            p[7+i]=(uint8_t)(0x80u+(logical<n ? messages[row][logical] : ' '));
        }
    }
}

/* Only called with interrupts off and the SPI bus reserved. No calls to
 * flash-resident code. The SDK SPI exchange is already used by fwu_beacon. */
__attribute__((noinline))
// EDU: Write a prebuilt diagnostic row from TCM without fetching strings or functions from erased XIP.
static void ATTR_TCM_SECTION fwu_screen_row(unsigned row)
{
    if (!s_spi0 || row>=FWU_ROW_COUNT) return;
    uint8_t rx;
    *(volatile uint32_t *)(FWU_GLB_BASE + FWU_GPIO_CLR_OFF) = 1u << FWU_SPI_CS_PIN;
    for(unsigned i=0;i<87u;++i)
        bflb_spi_poll_exchange(s_spi0,&s_commit_rows[row][i],&rx,1);
    *(volatile uint32_t *)(FWU_GLB_BASE + FWU_GPIO_SET_OFF) = 1u << FWU_SPI_CS_PIN;
}

/* Lock-free scratch-register write, same contract as fpga_spi_reg_write_raw
 * (all other contexts stopped) but TCM-clean: CS by direct GLB poke, data
 * via the TCM-resident bflb_spi_poll_exchange. */
// EDU: Use the minimal safe hardware I/O path to show install progress/failure.
static void ATTR_TCM_SECTION fwu_beacon(uint8_t reg, uint8_t val)
{
    uint8_t tx[2] = { (uint8_t)(reg & 0x7F), val };
    uint8_t rx[2];

    if (!s_spi0)
        return;
    *(volatile uint32_t *)(FWU_GLB_BASE + FWU_GPIO_CLR_OFF) = 1u << FWU_SPI_CS_PIN;
    bflb_spi_poll_exchange(s_spi0, tx, rx, 2);
    *(volatile uint32_t *)(FWU_GLB_BASE + FWU_GPIO_SET_OFF) = 1u << FWU_SPI_CS_PIN;
}

/* Parked in mtvec for the duration of the commit. Never returns, so no
 * context save is needed; alignment satisfies mtvec's base-field rules. */
__attribute__((aligned(64), noreturn))
// EDU: Trap handler remains executable during flash rewrite and preserves failure evidence.
static void ATTR_TCM_SECTION fwu_trap_tcm(void)
{
    unsigned long mcause, mepc;
    __asm volatile ("csrr %0, mcause" : "=r"(mcause));
    __asm volatile ("csrr %0, mepc"   : "=r"(mepc));
    /* End a possibly interrupted transaction before emitting the error. */
    *(volatile uint32_t *)(FWU_GLB_BASE + FWU_GPIO_SET_OFF) = 1u << FWU_SPI_CS_PIN;
    fwu_screen_row(FWU_ROW_TRAP);
    fwu_beacon(0x07, 0xEE);
    fwu_beacon(0x0C, (uint8_t)mcause);
    fwu_beacon(0x0D, (uint8_t)(mepc >> 16));
    fwu_beacon(0x0E, (uint8_t)(mepc >> 8));
    fwu_beacon(0x0F, (uint8_t)mepc);
    while (1) { }
}

/* CRC-32 (IEEE), running form. Also compiled into TCM for the commit-time
 * verify, when no flash-resident code may execute. */
__attribute__((noinline))
// EDU: Running CRC32 available even during the TCM-only destructive phase.
static uint32_t ATTR_TCM_SECTION crc32_step(uint32_t crc, const uint8_t *p,
                                            uint32_t n)
{
    while (n--) {
        crc ^= *p++;
        for (int i = 0; i < 8; i++)
            crc = (crc >> 1) ^ (0xEDB88320u & (0u - (crc & 1u)));
    }
    return crc;
}

static void set_msg(const char *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(s_msg, sizeof(s_msg), fmt, ap);
    va_end(ap);
    s_dirty = true;
}

static void fail(const char *why)
{
    if (s_file_open) {
        f_close(&s_file);
        s_file_open = false;
    }
    s_state = FWU_ERROR;
    set_msg("%s", why);
    osd_log("FWUPDATE: %s", why);
}

/* Software restart by jumping to the app entry at the XIP base. No chip
 * reset is involved (none fires on fused boards): with interrupts hard-off
 * and both caches cleaned/invalidated (the icache still holds lines of the
 * OLD image after an update!), transferring control to the entry point
 * re-runs the app's startup exactly as Stage-1's chain-load does. noinline
 * is LOAD-BEARING (see commit_tcm). */
#define FWU_APP_ENTRY  0xA0000000u

__attribute__((noinline))
// EDU: Jump to the application's warm entry after preparation; avoid executing stale flash code.
void ATTR_TCM_SECTION fwupdate_restart_app(void)
{
    __asm volatile ("csrci mstatus, 8");   /* MIE off, no going back */

    bflb_l1c_dcache_clean_all();
    bflb_l1c_dcache_invalidate_all();
    bflb_l1c_icache_invalid_all();
    __asm volatile ("fence iorw, iorw\n\tfence.i" ::: "memory");

    ((void (*)(void))FWU_APP_ENTRY)();
    while (1) { }
}

/* ---- the point of no return --------------------------------------------
 * Runs entirely from TCM with interrupts disabled: the XIP app region is
 * erased and rewritten underneath us. Only TCM-resident SDK calls are used
 * (bflb_flash_*, bflb_irq_*, GLB_SW_POR_Reset — all ATTR_TCM_SECTION).
 * Never returns. */
/* noinline is LOAD-BEARING: without it GCC inlines this single-call static
 * into fwupdate_poll (flash-resident), silently discarding the TCM section —
 * and the commit loop would execute from the region it is erasing. */
__attribute__((noinline))
// EDU: Critical erase/copy/readback loop executes from TCM with interrupts disabled; preserve all error
// EDU: checks, placement attributes and noinline constraints.
static void ATTR_TCM_SECTION commit_tcm(uint32_t app_base, uint32_t len,
                                        uint32_t want_crc)
{
    uintptr_t flags = bflb_irq_save();

    /* From here until the new image sets up its own trap handling, any
     * exception must land in TCM, not in mid-rewrite XIP flash. */
    __asm volatile ("csrw mtvec, %0" : : "r"((uintptr_t)&fwu_trap_tcm));

    uint8_t nchunks = (uint8_t)((len + FWU_CHUNK - 1) / FWU_CHUNK);
    uint8_t errors = 0;
    bool ok = false;

    for (int attempt = 0; attempt < 2 && !ok; attempt++) {
        fwu_screen_row(FWU_ROW_COPY);
        fwu_beacon(0x0F, (uint8_t)attempt);
        fwu_beacon(0x0D, nchunks);
        for (uint32_t off = 0; off < len; off += FWU_CHUNK) {
            uint32_t n = len - off;
            if (n > FWU_CHUNK)
                n = FWU_CHUNK;
            fwu_beacon(0x07, 0xF1);
            fwu_beacon(0x0C, (uint8_t)(off / FWU_CHUNK));
            /* The SDK ops time out (bounded) and return errors rather than
             * spin; a chunk that failed once usually succeeds on retry. */
            for (int try = 0; try < 3; try++) {
                if (bflb_flash_read(FWU_STAGE_ADDR + off, s_buf, n) == 0 &&
                    bflb_flash_erase(app_base + off, FWU_CHUNK) == 0 &&
                    bflb_flash_write(app_base + off, s_buf, n) == 0)
                    break;
                if (errors != 0xFF)
                    errors++;
                fwu_beacon(0x0E, errors);
            }
        }
        /* verify */
        fwu_screen_row(FWU_ROW_VERIFY);
        uint32_t crc = 0xFFFFFFFFu;
        for (uint32_t off = 0; off < len; off += FWU_CHUNK) {
            uint32_t n = len - off;
            if (n > FWU_CHUNK)
                n = FWU_CHUNK;
            fwu_beacon(0x07, 0xF2);
            fwu_beacon(0x0C, (uint8_t)(off / FWU_CHUNK));
            bflb_flash_read(app_base + off, s_buf, n);
            crc = crc32_step(crc, s_buf, n);
        }
        ok = (~crc == want_crc);
    }

    (void)flags;
    if (ok) {
        /* A signature in the FPGA's volatile scratch registers survives
         * the application jump, but not FPGA power-on reset. Publish stage
         * last so an interrupted sequence cannot look like success. */
        fwu_beacon(0x0C, 0xA2);
        fwu_beacon(0x0D, 0xF6);
        fwu_beacon(0x0E, 0x16);
        fwu_beacon(0x0F, 0xC3);
        fwu_beacon(0x07, 0xF9);
        fwu_screen_row(FWU_ROW_OK);
        fwupdate_restart_app();
    }

    /* Both passes failed CRC: the region does NOT hold the staged image.
     * The old code rebooted into it anyway — executing garbage, which traps
     * into an unfetchable handler and freezes with no trace. Halt visibly
     * instead; recovery is the UPDATE-button boot mode + --stage2, exactly
     * as for a mid-commit power loss. */
    fwu_screen_row(FWU_ROW_FAIL);
    fwu_beacon(0x07, 0xED);
    fwu_beacon(0x0C, 0xE3);
    fwu_beacon(0x0D, 0xE3);
    fwu_beacon(0x0E, errors);
    fwu_beacon(0x0F, 0xED);
    while (1) { }
}

/* Consume before the ordinary boot heartbeat overwrites scratch registers.
 * A cold boot resets these registers; an older firmware cannot acknowledge
 * this receipt, which is intentionally supported by new builds only. */
// EDU: Report the previous verified outcome on the next startup.
bool fwupdate_consume_boot_receipt(void)
{
    bool ok=fpga_spi_reg_read(0x07)==0xF9 &&
            fpga_spi_reg_read(0x0C)==0xA2 &&
            fpga_spi_reg_read(0x0D)==0xF6 &&
            fpga_spi_reg_read(0x0E)==0x16 &&
            fpga_spi_reg_read(0x0F)==0xC3;
    if (ok) fpga_spi_reg_write(0x07,0);
    return ok;
}

/* ---- public API ---------------------------------------------------------- */
// EDU: Begin non-destructive file staging and validation.
bool fwupdate_request(const char *path)
{
    if (fpgaupdate_owns_stage()) {
        osd_log("FWUPDATE: CANCEL FPGA STAGING FIRST");
        return false;
    }
    if (s_state == FWU_STAGING || s_state == FWU_VERIFYING ||
        s_state == FWU_COMMIT_REQ)
        return false;
    snprintf(s_path, sizeof(s_path), "0:/%s", path);
    s_state = FWU_STAGING;   /* opened by the disk thread in poll */
    s_off = 0;
    s_size = 0;
    s_crc = 0xFFFFFFFFu;
    set_msg("STAGING...");
    return true;
}

// EDU: Request a coordinated warm restart through the owner/service task.
void fwupdate_request_restart(void)
{
    s_restart_req = true;
}

// EDU: Authorize destructive install only when the candidate is ready.
void fwupdate_commit(void)
{
    if (s_state == FWU_STAGED && !fpgaupdate_owns_stage()) {
        s_state = FWU_COMMIT_REQ;
        s_dirty = true;
    }
}

// EDU: Cancel preparation and release staging ownership when safe.
void fwupdate_cancel(void)
{
    if (s_state == FWU_STAGED || s_state == FWU_ERROR) {
        s_state = FWU_IDLE;
        set_msg("");
    }
}

fwu_state_t fwupdate_state(void) { return s_state; }

int fwupdate_progress(void)
{
    if (!s_size)
        return 0;
    return (int)((uint64_t)s_off * 100u / s_size);
}

const char *fwupdate_message(void) { return s_msg; }

bool fwupdate_dirty(void)
{
    static int last_pct = -1;
    static fwu_state_t last_state = FWU_IDLE;
    bool d = s_dirty || fwupdate_progress() != last_pct ||
             s_state != last_state;
    s_dirty = false;
    last_pct = fwupdate_progress();
    last_state = s_state;
    return d;
}

/* Both warm-restart entry points use the same full VBUS discharge.
 * No class-driver teardown: a stuck URB could block it indefinitely. */
// EDU: Quiesce USB and related service state before the warm jump.
void fwupdate_prepare_usb_restart(void)
{
    bflb_irq_disable(BL616_IRQ_USB);
    volatile uint32_t *otg=(volatile uint32_t *)0x20072080u;
    uint32_t v=*otg;
    v |= (1u<<5); /* USB_A_BUS_DROP_HOV */
    v &= ~(1u<<4); /* USB_A_BUS_REQ_HOV */
    *otg=v;
    usb_osal_msleep(1000);
    GLB_AHB_MCU_Software_Reset(GLB_AHB_MCU_SW_EXT_USB);
    PDS_Turn_Off_USB();
    HBN_Set_User_Boot_Config(0);
}

/* ---- disk-thread state machine ------------------------------------------ */
// EDU: Service staged read/verify progress and enter commit only after authorization.
void fwupdate_poll(void)
{
    UINT br;

    if (s_restart_req && s_state != FWU_COMMIT_REQ) {
        osd_log("FWUPDATE: RESTARTING");
        usb_osal_msleep(200);
        fwupdate_prepare_usb_restart();
        fpga_spi_lock_for_restart();
        fwupdate_restart_app();
    }

    switch (s_state) {

    case FWU_STAGING:
        if (!s_file_open) {
            if (f_open(&s_file, s_path, FA_READ) != FR_OK) {
                fail("CANNOT OPEN FILE");
                return;
            }
            s_file_open = true;
            s_size = (uint32_t)f_size(&s_file);
            uint32_t base = fwupdate_app_base();
            if (!app_base_sane(base)) {
                fail("UNKNOWN FLASH LAYOUT");
                return;
            }
            if (s_size < FWU_MIN_SIZE ||
                s_size > FWU_STAGE_ADDR - base) {
                fail("BAD FILE SIZE");
                return;
            }
            osd_log("FWUPDATE: APP BASE 0x%lX", (unsigned long)base);
            osd_log("FWUPDATE: STAGING %s (%lu B)", s_path + 3,
                    (unsigned long)s_size);
        }
        /* one chunk per poll: disk serving stays responsive */
        br = 0;
        if (f_read(&s_file, s_buf, FWU_CHUNK, &br) != FR_OK || br == 0) {
            fail("READ ERROR");
            return;
        }
        if (s_off == 0) {
            /* Bouffalo bootheader magic, and it must match the installed
             * app (same image type Stage-1 chain-loads today) */
            uint8_t cur[4];
            if (memcmp(s_buf, "BFNP", 4) != 0 ||
                bflb_flash_read(fwupdate_app_base(), cur, 4) != 0 ||
                memcmp(s_buf, cur, 4) != 0) {
                fail("NOT A FIRMWARE IMAGE");
                return;
            }
        }
        if (bflb_flash_erase(FWU_STAGE_ADDR + s_off, FWU_CHUNK) != 0 ||
            bflb_flash_write(FWU_STAGE_ADDR + s_off, s_buf, br) != 0) {
            fail("FLASH WRITE ERROR");
            return;
        }
        s_crc = crc32_step(s_crc, s_buf, br);
        s_off += br;
        set_msg("STAGING %d%%", fwupdate_progress());
        if (s_off >= s_size) {
            f_close(&s_file);
            s_file_open = false;
            s_file_crc = ~s_crc;
            s_state = FWU_VERIFYING;
            s_off = 0;
            s_crc = 0xFFFFFFFFu;
        }
        break;

    case FWU_VERIFYING: {
        uint32_t n = s_size - s_off;
        if (n > FWU_CHUNK)
            n = FWU_CHUNK;
        if (bflb_flash_read(FWU_STAGE_ADDR + s_off, s_buf, n) != 0) {
            fail("VERIFY READ ERROR");
            return;
        }
        s_crc = crc32_step(s_crc, s_buf, n);
        s_off += n;
        set_msg("VERIFYING %d%%", fwupdate_progress());
        if (s_off >= s_size) {
            if (~s_crc != s_file_crc) {
                fail("VERIFY MISMATCH");
                return;
            }
            s_state = FWU_STAGED;
            set_msg("READY: %lu BYTES VERIFIED", (unsigned long)s_size);
            osd_log("FWUPDATE: STAGED OK (%lu B)", (unsigned long)s_size);
        }
        break;
    }

    case FWU_COMMIT_REQ:
        osd_log("FWUPDATE: INSTALLING - DO NOT POWER OFF");
        /* Save everything needed before the terminal SPI lock. The app
         * base comes from the running image's XIP mapping. */
        usb_osal_msleep(500);
        prepare_commit_rows();
        s_spi0 = bflb_device_get_by_name("spi0");
        uint32_t base = fwupdate_app_base();
        fwupdate_prepare_usb_restart();
        fpga_spi_lock_for_restart();
        /* commit_tcm disables interrupts first; no normal SPI users can
         * interleave with its raw beacons/OSD writes. Never returns. */
        commit_tcm(base, s_size, s_file_crc);
        break;

    default:
        break;
    }
}
