/*
 * disk.h — Apple II Disk II image serving (track-on-demand) for the host build.
 *
 * The FPGA Disk II controller (hdl/disk/drive_ii.sv) keeps only the track the
 * head is currently over resident in a small SDRAM window. On a seek it raises
 * a per-drive read request over the drive_volume_if block protocol (exposed by
 * bl616_spi_connector as SPI volume registers 0x40-0x5F). This module mounts the
 * SD card, opens .nib disk images, and services those requests: it reads the
 * requested track from the file and DMAs it into the FPGA SDRAM track window via
 * XFER SPACE 1, then acknowledges.
 *
 * Supports read (track load) and write (dirty-track flush) when the image opens
 * read-write; falls back to read-only for write-protected images.
 */

#ifndef _DISK_H
#define _DISK_H
#include <stdint.h>

/* Mount the SD card and open the disk images. Call once before disk_poll(). */
void disk_init(void);

/* Service any pending track requests for both drives. Call repeatedly. */
void disk_poll(void);

/* Request a re-mount on the next poll (e.g. after a USB stick is attached or
 * removed). Safe to call from the USB host thread. */
void disk_request_remount(void);

/* ---- menu accessors ------------------------------------------------------ */
#include <stdbool.h>

typedef struct {
    bool mounted;
    bool writable;
    char name[32];     /* image filename (no volume prefix), or "" */
    char detail[16];   /* short format/size tag, e.g. "DSK RW", "65535 BLK" */
} disk_info_t;

/* Snapshot mount state for floppy drive v (0/1) or HDD unit u (0/1). */
void disk_get_floppy_info(int v, disk_info_t *out);
void disk_get_hdd_info(int u, disk_info_t *out);

/* True when the current FatFS backend is the USB stick (vs SD card). */
bool disk_backend_is_usb(void);

/* True while a requested remount has not finished yet. */
bool disk_remount_pending(void);
/* Disk-task only: refuse active external file sessions and sync images
 * before an FPGA update that will stop all device services. */
bool disk_prepare_fpga_update(void);

/* Async directory listing (FatFS is NOT re-entrant — FF_FS_REENTRANT=0 — so
 * all filesystem access must run in the disk thread). Begin posts a request
 * for one directory (path relative to the volume root, "" = root); poll
 * returns -1 while pending, else the number of entries filled. Directories
 * are always included (is_dir set); files are filtered by exts, a
 * NULL-terminated list of extensions (no dot, case-insensitive).
 * Directories sort before files; each group is sorted alphabetically. */
#define DISK_LIST_MAX 512 /* full sorted snapshot, up to 500+ MODs per folder */
#define DISK_LIST_NAME_CAP 80
#define DISK_LIST_ERR_COUNT 100
#define DISK_LIST_ERR_BYTES 101
#define DISK_LIST_ERR_NAME 102
typedef struct {
    char name[DISK_LIST_NAME_CAP];   /* entry name within the directory (LFN; longer skipped) */
    bool is_dir;
} disk_list_ent_t;
void disk_list_begin(const char *path, const char *const *exts);
int  disk_list_poll(disk_list_ent_t *ents, int max);
/* Read a page of the same alphabetized listing; total returns number in
 * the complete snapshot (capped at DISK_LIST_MAX). */
int  disk_list_poll_page(disk_list_ent_t *ents, int max, int offset, int *total);

/* ---- async FS proxy for network services (ftpd) --------------------------
 * FatFS is single-threaded (FF_FS_REENTRANT=0, disk thread owns it). Network
 * services submit one job at a time; the disk thread executes it in bounded
 * steps between image-serving polls. disk_fs_request() blocks the CALLING
 * thread until done and returns the FRESULT (int). Paths are relative to
 * the volume root, no "0:/" prefix. */
typedef enum {
    FSOP_NONE = 0,
    FSOP_OPEN_R,      /* path                       */
    FSOP_OPEN_W,      /* path (create/truncate)     */
    FSOP_READ,        /* buf,len -> out             */
    FSOP_WRITE,       /* buf,len -> out             */
    FSOP_CLOSE,
    FSOP_DELETE,      /* path                       */
    FSOP_RENAME,      /* path -> path2              */
    FSOP_MKDIR,       /* path                       */
    FSOP_RMDIR,       /* path                       */
    FSOP_STAT,        /* path -> size,attr          */
    FSOP_LIST_OPEN,   /* path                       */
    FSOP_LIST_NEXT,   /* -> name,size,attr,date,time; name[0]==0 at end */
    FSOP_LIST_CLOSE,
    /* Dedicated seekable MOD file handle, independent of FTP's handle.
     * All FatFS calls remain serialized in disk's service thread. */
    FSOP_MOD_OPEN,
    FSOP_MOD_READ,
    FSOP_MOD_CLOSE,
    /* Jukebox uses an independent directory handle; FTP listing is untouched. */
    FSOP_MOD_LIST_OPEN,
    FSOP_MOD_LIST_NEXT,
    FSOP_MOD_LIST_CLOSE,
    /* M2 Apple FAT browser owns a third independent directory handle.
     * Never alias FTP's or the HxCMOD jukebox's FatFS directory. */
    FSOP_MEDIA_LIST_OPEN,
    FSOP_MEDIA_LIST_NEXT,
    FSOP_MEDIA_LIST_CLOSE,
    FSOP_INST_OPEN, FSOP_INST_READ, FSOP_INST_CLOSE,
    FSOP_TRACE_OPEN, FSOP_TRACE_WRITE, FSOP_TRACE_CLOSE,
    FSOP_FTP_READ_TIMED, FSOP_FTP_WRITE_TIMED,
    FSOP_NTP_OPEN, FSOP_NTP_READ, FSOP_NTP_CLOSE,
    FSOP_NTP_DIAG_READ_AT, /* path, size=expected file size, offset, len<=32 */
} fs_op_t;

typedef struct {
    fs_op_t     op;
    const char *path;
    const char *path2;
    void       *buf;
    uint32_t    len;
    uint32_t    out;          /* bytes transferred          */
    uint32_t    size;         /* STAT/LIST size             */
    uint8_t     attr;         /* FatFS AM_* bits            */
    uint16_t    fdate, ftime; /* FatFS packed date/time     */
    char        name[128];    /* LIST_NEXT entry name       */
    uint32_t    service_us;  /* disk-task execution time */
    uint32_t    claim_us;    /* producer admission wait */
    uint32_t    queue_us;    /* publish to disk-task dispatch */
    uint32_t    offset;      /* NTP diagnostic read-at */
} fs_req_t;

int  disk_fs_request(fs_req_t *r);          /* returns FRESULT */
/* Shallow MEDIA service loop only; drain bounded deferred broker telemetry. */
void disk_fs_diag_poll(void);

/* Nonblocking FS broker for the Apple M2 FAT catalog builder. Submit returns
 * false when the single broker slot is busy; poll returns false until the
 * disk thread has executed the request. Keep *r and any path/buffer pointers
 * valid until poll succeeds. Only the submitting thread may poll its request.
 * The caller MUST eventually poll completion before reusing *r. */
bool disk_fs_try_submit(fs_req_t *r);
bool disk_fs_try_complete(fs_req_t *r, int *result);


/* True if the path (volume-root relative) is one of the currently mounted
 * disk/HDD images — network services must not overwrite those. */
bool disk_path_mounted(const char *path);

#endif
