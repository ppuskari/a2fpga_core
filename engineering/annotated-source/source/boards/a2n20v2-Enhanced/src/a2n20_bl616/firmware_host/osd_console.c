// EDU: EDUCATIONAL READING COPY - NOT A BUILD TARGET
// EDU: Baseline: 83b407a5c2a4d93fc513930e039e699ea4886719
// EDU: Original path: boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/osd_console.c
// EDU: Original blob: 09b8d62a06158c5385199cbb83e9da8f13d1fd06
// EDU: Remove only EDU-marked lines to recover the original fetched source.
// EDU: Small MCU RAM line ring for logging and OSD rendering. Logging tasks append text; a lower-rate
// EDU: service repaints at most once per second when visible. This is a throughput/latency optimization:
// EDU: frequent SPI text writes consumed shared bandwidth and caused audio deadline pressure even though
// EDU: each was individually small. Telnet has a separate tee/snapshot path; log producers must not block
// EDU: on a slow TCP peer. Lockout prevents ordinary console activity from repainting update pages.
// EDU: Original code and notices follow.
/*
 * osd_console — see osd_console.h. A small line ring-buffer rendered to the
 * FPGA OSD text page. J2R10 batches status changes in MCU RAM and repaints
 * at most once per second when the console view is visible. No dedicated
 * refresh thread, no new FPGA register/SDRAM accesses in the audio task.
 */
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>

#include "usb_osal.h"
#include "fpga_spi.h"
#include "fpga_screen.h"
#include "bflb_mtimer.h"
#include "osd_console.h"
#include "telnetd.h"

#define REG_VIDEO_ENABLE  0x10u
#define REG_TEXT_MODE     0x11u
#define REG_COL80         0x17u

#define CON_ROWS OSD_CONSOLE_ROWS
#define CON_COLS OSD_CONSOLE_COLS /* one blank rightmost column avoids wrap */

static char  s_lines[CON_ROWS][CON_COLS + 1];
static int   s_count;
static bool  s_visible;
static bool  s_lockout;   /* menu owns the screen; buffer only */
static uint32_t s_last_visible_activity_us;  /* boot console idle timeout */
static uint32_t s_last_repaint_us;
static bool s_dirty;
#define OSD_CONSOLE_REPAINT_INTERVAL_US 1000000u
static usb_osal_mutex_t s_lock;

/* The very first osd_log()/show() runs single-threaded at boot (the startup
 * banner), so creating the mutex lazily here is race-free in practice. */
// EDU: Initialize the console's synchronization object before use.
static void ensure_lock(void)
{
    if (!s_lock)
        s_lock = usb_osal_mutex_create();
}

/* Repaint the whole buffer to the OSD text page. Caller holds s_lock. */
// EDU: Render the retained line ring into the FPGA OSD page when service policy allows.
static void repaint(void)
{
    fpga_screen_clear();
    fpga_screen_home();
    for (int i = 0; i < s_count; i++) {
        fpga_screen_puts(s_lines[i]);
        fpga_screen_puts("\n");
    }
}

// EDU: Format bounded message and append to RAM ring; avoid direct per-line hardware repaint.
void osd_log(const char *fmt, ...)
{
    ensure_lock();
    usb_osal_mutex_take(s_lock);

    char line[CON_COLS + 1];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(line, sizeof(line), fmt, ap);
    va_end(ap);

    /* Uppercase so it renders in the Apple II primary character set. */
    for (char *p = line; *p; p++)
        if (*p >= 'a' && *p <= 'z')
            *p = (char)(*p - 32);

    telnetd_console_tee(line);
    if (s_count < CON_ROWS) {
        strcpy(s_lines[s_count++], line);
    } else {
        for (int i = 1; i < CON_ROWS; i++)
            strcpy(s_lines[i - 1], s_lines[i]);
        strcpy(s_lines[CON_ROWS - 1], line);
    }

    /* Never repaint inside a producer's osd_log call. In the old firmware,
     * each status line cleared + redrew 23 FPGA text rows. Seven MOD stats
     * could monopolize the same SPI bus used for audio sample refills.
     * The menu/HID thread owns throttled repaint via service(). */
    s_dirty = true;
    if (s_visible)
        s_last_visible_activity_us = (uint32_t)bflb_mtimer_get_time_us();

    usb_osal_mutex_give(s_lock);
}

void osd_console_show(void)
{
    ensure_lock();
    usb_osal_mutex_take(s_lock);
    if (s_lockout) {                 /* menu owns the screen: buffer only */
        usb_osal_mutex_give(s_lock);
        return;
    }
    s_visible = true;
    fpga_screen_set_columns(FPGA_SCREEN_WIDE_W);
    s_last_visible_activity_us = (uint32_t)bflb_mtimer_get_time_us();
    s_last_repaint_us = s_last_visible_activity_us;
    repaint();   /* Explicit user show: render latest buffered snapshot now. */
    s_dirty = false;
    fpga_spi_reg_write(REG_TEXT_MODE, 1);
    fpga_spi_reg_write(REG_COL80, 1);
    fpga_spi_reg_write(REG_VIDEO_ENABLE, 1);
    usb_osal_mutex_give(s_lock);
}

/* Called by the existing menu/HID thread, NOT by the PCM mixer. Unlike
 * osd_log(), this is allowed to touch FPGA SDRAM; it coalesces any number
 * of log lines into a single full-screen update once per second. */
// EDU: Coalesce changes and repaint at the permitted cadence only if the view is visible.
void osd_console_service(void)
{
    /* Lock-free early exit in the common Apple II/MCU menu views. */
    if (!__atomic_load_n(&s_visible, __ATOMIC_ACQUIRE))
        return;
    uint32_t now = (uint32_t)bflb_mtimer_get_time_us();
    if ((uint32_t)(now - s_last_repaint_us) <
        OSD_CONSOLE_REPAINT_INTERVAL_US)
        return;
    ensure_lock();
    usb_osal_mutex_take(s_lock);
    if (s_visible && !s_lockout && s_dirty &&
        (uint32_t)(now - s_last_repaint_us) >=
          OSD_CONSOLE_REPAINT_INTERVAL_US) {
        repaint();
        s_dirty = false;
        s_last_repaint_us = now;
        /* VIDEO_ENABLE and TEXT_MODE are already asserted by show().
         * The ownership state is unchanged; no extra reg writes needed. */
    }
    usb_osal_mutex_give(s_lock);
}

// EDU: Suppress normal repaint during a critical status page such as install.
void osd_console_set_lockout(bool lockout)
{
    ensure_lock();
    usb_osal_mutex_take(s_lock);
    s_lockout = lockout;
    if (lockout)
        s_visible = false;           /* menu will paint; logs buffer */
    usb_osal_mutex_give(s_lock);
}

void osd_console_hide(void)
{
    ensure_lock();
    usb_osal_mutex_take(s_lock);
    s_visible = false;
    /* While the menu owns the screen (lockout), do NOT touch the video
     * takeover — a background hide (e.g. disk_remount's scheduled hide)
     * would otherwise yank the display back to the Apple II mid-menu. */
    if (!s_lockout)
        fpga_spi_reg_write(REG_VIDEO_ENABLE, 0);
    usb_osal_mutex_give(s_lock);
}

/* Copy the current backlog for a newly connected remote console. Returns
 * the number of lines copied. */
/* Periodically called from the menu input thread, even if no USB controller
 * is connected. Keep the log buffer intact so it remains available on demand. */
void osd_console_hide_if_idle(uint32_t timeout_us)
{
    ensure_lock();
    usb_osal_mutex_take(s_lock);
    uint32_t now = (uint32_t)bflb_mtimer_get_time_us();
    if (s_visible && !s_lockout &&
        (uint32_t)(now - s_last_visible_activity_us) >= timeout_us) {
        s_visible = false;
        fpga_spi_reg_write(REG_VIDEO_ENABLE, 0);
    }
    usb_osal_mutex_give(s_lock);
}

// EDU: Copy a consistent bounded console history for remote viewer.
int osd_console_snapshot(char dst[][OSD_CONSOLE_LINE_CAP], int max)
{
    ensure_lock();
    usb_osal_mutex_take(s_lock);
    int n = s_count < max ? s_count : max;
    /* Both arrays are statically bounded to 79 printable bytes plus NUL.
     * Avoid snprintf's expensive formatting and false host-GCC size
     * warnings in a path used by the remote console. */
    for (int i = 0; i < n; i++)
        memcpy(dst[i], s_lines[i], CON_COLS + 1);
    usb_osal_mutex_give(s_lock);
    return n;
}
