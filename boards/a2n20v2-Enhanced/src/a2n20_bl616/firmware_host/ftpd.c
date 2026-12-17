/*
 * ftpd — LAN-only FTP server for the storage volume (port 21, one diagnostic worker).
 *
 * Purpose: copy disk images on/off the USB stick over the LAN with a
 * mature client (Cyberduck, FileZilla, lftp) instead of shuttling the
 * stick between machines. Plaintext, LAN-threat-model; any USER/PASS is
 * accepted. PASV and EPSV supported; active mode is not supported.
 *
 * Implemented: USER PASS SYST FEAT PWD CWD CDUP TYPE PASV EPSV LIST NLST RETR
 * STOR DELE MKD RMD RNFR RNTO SIZE NOOP QUIT. Transfers stream through
 * the disk thread's FS proxy (disk_fs_request) in 4 KB steps, so Disk II
 * track serving never misses its cadence, and the currently MOUNTED
 * image files are protected from STOR/DELE/RNTO (550).
 */
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <ctype.h>

#include "lwip/sockets.h"
#include "lwip/netif.h"
#include "usb_osal.h"
#include "usb_config.h"
#include "FreeRTOS.h"
#include "task.h"
#include "bflb_mtimer.h"

#include "disk.h"
#include "osd_console.h"
#include "heap_diag.h"
#include "ftpd.h"
#include "media_mailbox.h"
#include "lwip_alloc_guard.h"

#define FTP_PORT     21
#define XFER_CHUNK   4096
#define CWD_MAX      128

/* Cyberduck (and friends) open a SEPARATE control connection per transfer,
 * so a single-client server times out their uploads. Small session pool;
 * the FS proxy has exactly one FIL/DIR, so open->close operation groups
 * are serialized with s_fslock. */
#define MAX_SESSIONS 1
#define FTP_STACK_BYTES 4096u

typedef struct {
    int     ctl;                      /* control connection        */
    int     pasv;                     /* passive listener          */
    char    cwd[CWD_MAX];             /* "" = volume root          */
    char    rnfr[CWD_MAX];            /* pending RNFR source       */
    TaskHandle_t worker;
    StaticTask_t task;
    StackType_t stack[FTP_STACK_BYTES/sizeof(StackType_t)];
    volatile bool in_use;
} ftps_t;

static ftps_t s_sess[MAX_SESSIONS];
static usb_osal_mutex_t s_fslock;
/* Transfers own s_fslock, so the worker reuses one buffer. */
static uint8_t s_xbuf[XFER_CHUNK];
static const char *volatile s_phase="FTP: IDLE";
const char *ftpd_diag_phase(void) { return s_phase; }
static void phase(const char *label) { s_phase=label; osd_log("%s",label); }

static bool send_all(int fd,const void *buf,size_t n)
{
    const uint8_t *p=buf;
    while(n) {
        int sent=lwip_send(fd,p,n,0);
        if(sent<=0) return false;
        p+=sent;
        n-=(size_t)sent;
    }
    return true;
}

static void socket_timeouts(int fd,unsigned recv_sec,unsigned send_sec)
{
    struct timeval rv={.tv_sec=recv_sec,.tv_usec=0};
    struct timeval sv={.tv_sec=send_sec,.tv_usec=0};
    lwip_setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&rv,sizeof(rv));
    lwip_setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&sv,sizeof(sv));
}

static void reply(ftps_t *fs,const char *s)
{
    char line[192];
    int n=snprintf(line,sizeof(line),"%s\r\n",s);
    if(n>0 && (size_t)n<sizeof(line)) send_all(fs->ctl,line,(size_t)n);
}

static void replyf(ftps_t *fs, const char *fmt, ...)
{
    char b[160];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(b, sizeof(b), fmt, ap);
    va_end(ap);
    reply(fs, b);
}

/* Resolve an FTP path argument against the cwd into out (volume-root
 * relative, no leading slash). Handles absolute paths, "." and "..".
 * Returns false on overflow or attempts to escape the root. */
static bool resolve(ftps_t *fs, const char *arg, char *out, size_t cap)
{
    char tmp[CWD_MAX * 2];
    int written;
    if (strchr(arg,':') || strchr(arg,'\\')) return false;
    if (arg[0] == '/')
        written=snprintf(tmp, sizeof(tmp), "%s", arg + 1);
    else if (fs->cwd[0])
        written=snprintf(tmp, sizeof(tmp), "%s/%s", fs->cwd, arg);
    else
        written=snprintf(tmp, sizeof(tmp), "%s", arg);
    if(written<0 || (size_t)written>=sizeof(tmp)) return false;

    /* normalize component by component */
    char comp[CWD_MAX];
    size_t olen = 0;
    out[0] = 0;
    const char *p = tmp;
    while (*p) {
        const char *slash = strchr(p, '/');
        size_t n = slash ? (size_t)(slash - p) : strlen(p);
        if (n >= sizeof(comp))
            return false;
        memcpy(comp, p, n);
        comp[n] = 0;
        p += n + (slash ? 1 : 0);
        if (!n || !strcmp(comp, "."))
            continue;
        if (!strcmp(comp, "..")) {
            char *ls = strrchr(out, '/');
            if (ls)
                *ls = 0;
            else
                out[0] = 0;
            olen = strlen(out);
            continue;
        }
        if (olen + n + 2 > cap)
            return false;
        if (olen)
            out[olen++] = '/';
        memcpy(out + olen, comp, n + 1);
        olen += n;
    }
    return true;
}

/* ---- passive data connections -------------------------------------------- */
static void pasv_close(ftps_t *fs)
{
    if (fs->pasv >= 0) {
        lwip_close(fs->pasv);
        fs->pasv = -1;
    }
}

static void cmd_pasv(ftps_t *fs,bool extended)
{
    phase("FTP: PASV CLOSE OLD LISTENER");
    pasv_close(fs);
    unsigned failures=lwip_alloc_failure_count();
    phase("FTP: PASV SOCKET CREATE");
    fs->pasv = lwip_socket(AF_INET, SOCK_STREAM, 0);
    if(fs->pasv<0) {
        osd_log("FTP: SOCKET FAILED ALLOC FAILURES +%u",lwip_alloc_failure_count()-failures);
        reply(fs,"425 Cannot allocate passive socket.");
        s_phase="FTP: CONTROL";
        return;
    }
    struct sockaddr_in sa;
    memset(&sa, 0, sizeof(sa));
    sa.sin_family = AF_INET;
    sa.sin_port = 0;                  /* ephemeral */
    sa.sin_addr.s_addr = PP_HTONL(INADDR_ANY);
    phase("FTP: PASV BIND");
    if(lwip_bind(fs->pasv,(struct sockaddr *)&sa,sizeof(sa))<0) {
        pasv_close(fs);
        reply(fs,"425 Passive bind failed.");
        s_phase="FTP: CONTROL";
        return;
    }
    phase("FTP: PASV LISTEN");
    if(lwip_listen(fs->pasv,1)<0) {
        osd_log("FTP: LISTEN FAILED ALLOC FAILURES +%u",lwip_alloc_failure_count()-failures);
        pasv_close(fs);
        reply(fs,"425 Passive listen failed.");
        s_phase="FTP: CONTROL";
        return;
    }
    phase("FTP: PASV GETSOCKNAME");
    socklen_t sl = sizeof(sa);
    if(lwip_getsockname(fs->pasv,(struct sockaddr *)&sa,&sl)<0 || !sa.sin_port) {
        pasv_close(fs);
        reply(fs,"425 Cannot determine data port.");
        return;
    }
    uint16_t port=lwip_ntohs(sa.sin_port);
    osd_log("FTP: %s PORT %u",extended?"EPSV":"PASV",(unsigned)port);
    if(extended) {
        phase("FTP: EPSV REPLY 229");
        replyf(fs,"229 Entering Extended Passive Mode (|||%u|)",(unsigned)port);
        s_phase="FTP: CONTROL";
        return;
    }
    /* Use the local address of THIS control connection. */
    struct sockaddr_in local;
    socklen_t ll=sizeof(local);
    memset(&local,0,sizeof(local));
    if(lwip_getsockname(fs->ctl,(struct sockaddr *)&local,&ll)<0 ||
       !local.sin_addr.s_addr) {
        pasv_close(fs);
        reply(fs,"425 Cannot determine local IP.");
        return;
    }
    const uint8_t *o=(const uint8_t *)&local.sin_addr.s_addr;
    replyf(fs,"227 Entering Passive Mode (%u,%u,%u,%u,%u,%u)",
           o[0],o[1],o[2],o[3],port>>8,port&0xff);
}

/* Accept the queued data connection (client connects after the 227). */
static int data_accept(ftps_t *fs)
{
    if (fs->pasv < 0)
        return -1;
    socket_timeouts(fs->pasv,15,15);
    phase("FTP: DATA ACCEPT");
    int fd=lwip_accept(fs->pasv,NULL,NULL);
    pasv_close(fs);
    if(fd>=0) {
        socket_timeouts(fd,30,30);
        osd_log("FTP: DATA CONNECTED");
    } else osd_log("FTP: DATA ACCEPT FAILED/TIMEOUT");
    s_phase="FTP: DATA TRANSFER";
    return fd;
}

/* ---- directory listing ---------------------------------------------------- */
static const char *k_mon[12] = { "Jan", "Feb", "Mar", "Apr", "May", "Jun",
                                 "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };

/* Read-only operations reserve one broker request. No reservation during
 * accept, send, receive, or the gap between directory entries. In strict
 * isolation an already-open cursor may pause; never report a truncated
 * directory listing as successful. */
#define FTP_R6_BUSY (-2)
static int ftp_read_fs(fs_req_t *r)
{
    uint64_t start=bflb_mtimer_get_time_us();
    while(!media_mailbox_ftp_enter_readonly()){
        if(bflb_mtimer_get_time_us()-start>=30000000ull){
            osd_log("FTP R6 PAUSE TIMEOUT OP=%u",(unsigned)r->op);
            return FTP_R6_BUSY;
        }
        usb_osal_msleep(10);
    }
    uint64_t wait=bflb_mtimer_get_time_us()-start;
    int rc=disk_fs_request(r);
    media_mailbox_ftp_leave();
    if(wait>=50000ull)osd_log("FTP R6 PAUSE OP=%u MS=%lu",(unsigned)r->op,
                             (unsigned long)(wait/1000ull));
    return rc;
}
static bool send_list(int dfd, const char *path, bool names_only)
{
    usb_osal_mutex_take(s_fslock);
    fs_req_t r = { .op = FSOP_LIST_OPEN, .path = path };
    int fr=ftp_read_fs(&r);
    if(fr!=0) {
        usb_osal_mutex_give(s_fslock);
        osd_log("FTP: LIST OPEN FR=%d",fr);
        return false;
    }
    bool ok=true;
    uint64_t claim=r.claim_us,queue=r.queue_us,run=r.service_us;
    uint32_t entries=0,max_run=r.service_us;
    for (;;) {
        fs_req_t e = { .op = FSOP_LIST_NEXT };
        fr=ftp_read_fs(&e);
        claim+=e.claim_us;queue+=e.queue_us;run+=e.service_us;
        if(e.service_us>max_run)max_run=e.service_us;
        if(fr!=0) { ok=false; osd_log("FTP: LIST NEXT FR=%d",fr); break; }
        if(!e.name[0]) break;
        entries++;
        char line[256];
        int n;
        if (names_only) {
            n = snprintf(line, sizeof(line), "%s\r\n", e.name);
        } else {
            int yr = 1980 + ((e.fdate >> 9) & 0x7F);
            int mo = (e.fdate >> 5) & 0x0F;
            int dy = e.fdate & 0x1F;
            if (mo < 1 || mo > 12)
                mo = 1;
            n = snprintf(line, sizeof(line),
                         "%crw-r--r--   1 a2fpga a2fpga %10lu %s %2d  %4d %s\r\n",
                         (e.attr & 0x10) ? 'd' : '-',   /* AM_DIR */
                         (unsigned long)e.size, k_mon[mo - 1], dy, yr, e.name);
        }
        if(n<0 || (size_t)n>=sizeof(line) || !send_all(dfd,line,(size_t)n)) {
            ok=false;
            break;
        }
    }
    fs_req_t c = { .op = FSOP_LIST_CLOSE };
    if(disk_fs_request(&c)!=0) ok=false;
    usb_osal_mutex_give(s_fslock);
    osd_log("FTP R6 LIST N=%lu CLAIM=%lu QUEUE=%lu RUN=%lu MS MAX=%lu US",
            (unsigned long)entries,(unsigned long)(claim/1000ull),
            (unsigned long)(queue/1000ull),(unsigned long)(run/1000ull),
            (unsigned long)max_run);
    osd_log("FTP: LIST %s",ok?"OK":"FAILED");
    return ok;
}

/* ---- transfers ------------------------------------------------------------ */
/* A2R7: per-transfer stack-local totals; no new buffer/task or periodic
 * logging. Times include preemption and queue waits. 64-bit accumulators
 * avoid microsecond/byte overflow for long transfers. */
typedef struct {
    uint64_t start_us,bytes,fs_us,fat_us,net_us,close_us;
    uint32_t chunks;
} ftp_perf_t;

static uint64_t perf_now(void)
{
    return bflb_mtimer_get_time_us();
}

static int perf_fs(ftp_perf_t *p,fs_req_t *r)
{
    uint64_t start=perf_now();
    int rc=r->op==FSOP_FTP_READ_TIMED?ftp_read_fs(r):disk_fs_request(r);
    p->fs_us+=perf_now()-start;
    p->fat_us+=r->service_us;
    return rc;
}

static void perf_report(const char *op,bool ok,const ftp_perf_t *p)
{
    const uint64_t elapsed=perf_now()-p->start_us;
    const uint64_t rate=elapsed ? p->bytes*1000000ull/elapsed : 0;
    const uint64_t wait=p->fs_us>=p->fat_us?p->fs_us-p->fat_us:0;
    /* Integer rates and ms, no float printf or per-chunk output. */
    osd_log("FTP PERF %s %s KIB=%lu MS=%lu",op,ok?"OK":"FAIL",
        (unsigned long)(p->bytes/1024u),(unsigned long)(elapsed/1000u));
    osd_log("FTP PERF B/S=%lu CHUNKS=%lu",(unsigned long)rate,(unsigned long)p->chunks);
    osd_log("FTP PERF MS FAT=%lu WAIT=%lu NET=%lu",
        (unsigned long)(p->fat_us/1000u),(unsigned long)(wait/1000u),
        (unsigned long)(p->net_us/1000u));
    osd_log("FTP PERF CLOSE MS=%lu",(unsigned long)(p->close_us/1000u));
}
static void do_retr(ftps_t *fs, const char *path)
{
    usb_osal_mutex_take(s_fslock);
    fs_req_t o = { .op = FSOP_OPEN_R, .path = path };
    if (ftp_read_fs(&o) != 0) {
        usb_osal_mutex_give(s_fslock);
        reply(fs, "550 Not found.");
        return;
    }
    reply(fs, "150 Opening data connection.");
    int dfd = data_accept(fs);
    if (dfd < 0) {
        fs_req_t c = { .op = FSOP_CLOSE };
        disk_fs_request(&c);
        usb_osal_mutex_give(s_fslock);
        reply(fs, "425 No data connection.");
        return;
    }
    bool ok = true;
    ftp_perf_t perf={.start_us=perf_now()};
    for (;;) {
        fs_req_t rd = { .op = FSOP_FTP_READ_TIMED, .buf = s_xbuf, .len = XFER_CHUNK };
        if (perf_fs(&perf,&rd) != 0) {
            ok = false;
            break;
        }
        if (rd.out == 0)
            break;
        uint64_t start=perf_now();
        bool sent=send_all(dfd,s_xbuf,rd.out);
        perf.net_us+=perf_now()-start;
        if (!sent) {
            ok = false;
            break;
        }
        perf.bytes+=rd.out;
        ++perf.chunks;
        if (rd.out < XFER_CHUNK)
            break;
    }
    uint64_t close_start=perf_now();
    fs_req_t c = { .op = FSOP_CLOSE };
    if(disk_fs_request(&c)!=0) ok=false;
    usb_osal_mutex_give(s_fslock);
    lwip_close(dfd);
    perf.close_us=perf_now()-close_start;
    reply(fs, ok ? "226 Transfer complete." : "426 Transfer aborted.");
    perf_report("RETR",ok,&perf);
}

static void do_stor(ftps_t *fs, const char *path)
{
    if(disk_path_mounted(path)) {
        reply(fs,"550 File is a mounted disk image; eject it first.");
        return;
    }
    /* Do not truncate an existing file unless the data socket connected. */
    reply(fs,"150 Opening data connection.");
    int dfd=data_accept(fs);
    if(dfd<0) { reply(fs,"425 No data connection."); return; }
    /* A write transaction must protect the NTP snapshot until close,
     * but do not reserve admission while waiting for the data socket. */
    if(!media_mailbox_ftp_enter()){
        lwip_close(dfd);reply(fs,"450 media load pending; retry shortly.");
        osd_log("FTP R6 DEFER STOR");return;
    }
    usb_osal_mutex_take(s_fslock);
    fs_req_t o={.op=FSOP_OPEN_W,.path=path};
    if(disk_path_mounted(path) || disk_fs_request(&o)!=0) {
        usb_osal_mutex_give(s_fslock);
        lwip_close(dfd);
        media_mailbox_ftp_leave();
        reply(fs,"550 Cannot create file.");
        return;
    }
    bool ok = true;
    ftp_perf_t perf={.start_us=perf_now()};
    for (;;) {
        uint64_t start=perf_now();
        int r = lwip_recv(dfd, s_xbuf, XFER_CHUNK, 0);
        perf.net_us+=perf_now()-start;
        if (r == 0)
            break;
        if (r < 0) {
            ok = false;
            break;
        }
        fs_req_t wr = { .op = FSOP_FTP_WRITE_TIMED, .buf = s_xbuf, .len = (uint32_t)r };
        if (perf_fs(&perf,&wr) != 0 || wr.out != (uint32_t)r) {
            ok = false;               /* volume full? */
            break;
        }
        perf.bytes+=wr.out;
        ++perf.chunks;
    }
    uint64_t close_start=perf_now();
    fs_req_t c = { .op = FSOP_CLOSE };
    if(disk_fs_request(&c)!=0) ok=false;
    usb_osal_mutex_give(s_fslock);
    lwip_close(dfd);
    perf.close_us=perf_now()-close_start;
    media_mailbox_ftp_leave();
    reply(fs, ok ? "226 Transfer complete." : "426 Transfer aborted.");
    perf_report("STOR",ok,&perf);
    if (ok)
        osd_log("FTP: STORED %s", path);
}

/* ---- command loop ---------------------------------------------------------- */
static void session(ftps_t *fs)
{
    char line[256];
    int  len = 0;
    bool overflow=false;
    fs->cwd[0] = 0;
    fs->rnfr[0] = 0;

    reply(fs, "220 A2FPGA a2n20v2-Enhanced FTP ready.");

    for (;;) {
        char c;
        int r = lwip_recv(fs->ctl, &c, 1, 0);
        if (r <= 0)
            return;
        if (c == '\n') {
            line[len] = 0;
            len = 0;
            if(overflow) { overflow=false; reply(fs,"500 Command too long."); continue; }
            /* strip CR */
            char *cr = strchr(line, '\r');
            if (cr)
                *cr = 0;
            if (!line[0])
                continue;

            char *arg = strchr(line, ' ');
            if (arg)
                *arg++ = 0;
            else
                arg = line + strlen(line);
            for (char *p = line; *p; p++)
                *p = (char)toupper((unsigned char)*p);

            /* Do not log USER/PASS arguments. */
            s_phase="FTP: CONTROL COMMAND";
            osd_log("FTP: CMD %.16s",line);
            char path[CWD_MAX];
            /* R6: readonly requests acquire admission at each FS call.
             * STOR reserves only after data_accept. Other mutations hold
             * a single short transaction reservation. */
            const bool data_cmd=!strcmp(line,"LIST") || !strcmp(line,"NLST") ||
                                !strcmp(line,"RETR") || !strcmp(line,"STOR");
            const bool fs_cmd=!strcmp(line,"DELE") ||
                !strcmp(line,"MKD") || !strcmp(line,"XMKD") ||
                !strcmp(line,"RMD") || !strcmp(line,"XRMD") ||
                !strcmp(line,"RNTO");
            if(fs_cmd && !media_mailbox_ftp_enter()){
                if(data_cmd)pasv_close(fs);
                osd_log("FTP R4 DEFER %.16s",line);
                reply(fs,"450 media load in progress; retry shortly.");
                continue;
            }
            /* The single-iteration block routes the existing early
             * continues through reservation release. QUIT never owns it. */
            do {
            if (!strcmp(line, "USER")) {
                reply(fs, "230 Logged in.");
            } else if (!strcmp(line, "PASS")) {
                reply(fs, "230 Logged in.");
            } else if (!strcmp(line, "SYST")) {
                reply(fs, "215 UNIX Type: L8");
            } else if (!strcmp(line, "FEAT")) {
                reply(fs, "211-Features:");
                reply(fs, " SIZE");
                reply(fs, " EPSV");
                reply(fs, "211 End");
            } else if (!strcmp(line,"AUTH")) {
                reply(fs,"534 TLS not available; plain FTP only.");
            } else if (!strcmp(line,"OPTS") || !strcmp(line,"CLNT")) {
                reply(fs,"200 OK.");
            } else if (!strcmp(line, "TYPE")) {
                reply(fs, "200 Type set.");
            } else if (!strcmp(line, "NOOP")) {
                reply(fs, "200 NOOP.");
            } else if (!strcmp(line, "PWD") || !strcmp(line, "XPWD")) {
                replyf(fs, "257 \"/%s\"", fs->cwd);
            } else if (!strcmp(line, "CWD")) {
                if (resolve(fs, arg, path, sizeof(path))) {
                    fs_req_t st = { .op = FSOP_STAT, .path = path };
                    int fr=ftp_read_fs(&st);
                    if(fr==FTP_R6_BUSY){reply(fs,"450 media load pending; retry shortly.");continue;}
                    if (fr == 0 && (st.attr & 0x10)) {
                        snprintf(fs->cwd, sizeof(fs->cwd), "%s", path);
                        replyf(fs, "250 \"/%s\"", fs->cwd);
                    } else {
                        reply(fs, "550 No such directory.");
                    }
                } else {
                    reply(fs, "550 Bad path.");
                }
            } else if (!strcmp(line, "CDUP")) {
                char *ls = strrchr(fs->cwd, '/');
                if (ls)
                    *ls = 0;
                else
                    fs->cwd[0] = 0;
                replyf(fs, "250 \"/%s\"", fs->cwd);
            } else if (!strcmp(line, "PASV")) {
                cmd_pasv(fs,false);
            } else if (!strcmp(line,"EPSV")) {
                if(!arg[0] || !strcmp(arg,"1")) cmd_pasv(fs,true);
                else reply(fs,"522 Use EPSV with IPv4.");
            } else if (!strcmp(line, "PORT") || !strcmp(line,"EPRT")) {
                reply(fs, "502 Use passive mode.");
            } else if (!strcmp(line, "LIST") || !strcmp(line, "NLST")) {
                bool nl = !strcmp(line, "NLST");
                /* ignore -a style flags; optional path argument */
                const char *a = (arg[0] && arg[0] != '-') ? arg : "";
                if (!resolve(fs, a, path, sizeof(path))) {
                    reply(fs, "550 Bad path.");
                    continue;
                }
                reply(fs, "150 Here comes the directory listing.");
                int dfd = data_accept(fs);
                if (dfd < 0) {
                    reply(fs, "425 No data connection.");
                    continue;
                }
                bool ok=send_list(dfd,path,nl);
                lwip_close(dfd);
                reply(fs,ok?"226 Directory send OK.":"451 Directory listing failed.");
            } else if (!strcmp(line, "SIZE")) {
                if (resolve(fs, arg, path, sizeof(path))) {
                    fs_req_t st = { .op = FSOP_STAT, .path = path };
                    int fr=ftp_read_fs(&st);
                    if(fr==FTP_R6_BUSY){reply(fs,"450 media load pending; retry shortly.");continue;}
                    if (fr == 0 && !(st.attr & 0x10)) {
                        replyf(fs, "213 %lu", (unsigned long)st.size);
                        continue;
                    }
                }
                reply(fs, "550 Not found.");
            } else if (!strcmp(line, "RETR")) {
                if (resolve(fs, arg, path, sizeof(path)))
                    do_retr(fs, path);
                else
                    reply(fs, "550 Bad path.");
            } else if (!strcmp(line, "STOR")) {
                if (resolve(fs, arg, path, sizeof(path)))
                    do_stor(fs, path);
                else
                    reply(fs, "550 Bad path.");
            } else if (!strcmp(line, "DELE")) {
                if (resolve(fs, arg, path, sizeof(path)) &&
                    !disk_path_mounted(path)) {
                    fs_req_t d = { .op = FSOP_DELETE, .path = path };
                    if (disk_fs_request(&d) == 0) {
                        reply(fs, "250 Deleted.");
                        continue;
                    }
                }
                reply(fs, "550 Delete failed (mounted image?).");
            } else if (!strcmp(line, "MKD") || !strcmp(line, "XMKD")) {
                if (resolve(fs, arg, path, sizeof(path))) {
                    fs_req_t d = { .op = FSOP_MKDIR, .path = path };
                    if (disk_fs_request(&d) == 0) {
                        replyf(fs, "257 \"/%s\" created.", path);
                        continue;
                    }
                }
                reply(fs, "550 Mkdir failed.");
            } else if (!strcmp(line, "RMD") || !strcmp(line, "XRMD")) {
                if (resolve(fs, arg, path, sizeof(path))) {
                    fs_req_t d = { .op = FSOP_RMDIR, .path = path };
                    if (disk_fs_request(&d) == 0) {
                        reply(fs, "250 Removed.");
                        continue;
                    }
                }
                reply(fs, "550 Rmdir failed (not empty?).");
            } else if (!strcmp(line, "RNFR")) {
                if (resolve(fs, arg, fs->rnfr, sizeof(fs->rnfr)))
                    reply(fs, "350 Ready for RNTO.");
                else
                    reply(fs, "550 Bad path.");
            } else if (!strcmp(line, "RNTO")) {
                if (fs->rnfr[0] && resolve(fs, arg, path, sizeof(path)) &&
                    !disk_path_mounted(fs->rnfr) && !disk_path_mounted(path)) {
                    fs_req_t d = { .op = FSOP_RENAME,
                                   .path = fs->rnfr, .path2 = path };
                    if (disk_fs_request(&d) == 0) {
                        reply(fs, "250 Renamed.");
                        fs->rnfr[0] = 0;
                        continue;
                    }
                }
                reply(fs, "550 Rename failed.");
                fs->rnfr[0] = 0;
            } else if (!strcmp(line, "QUIT")) {
                reply(fs, "221 Goodbye.");
                return;
            } else {
                reply(fs, "502 Not implemented.");
            }
            } while(0);
            if(fs_cmd)media_mailbox_ftp_leave();
        } else if (len < (int)sizeof(line) - 1) {
            line[len++] = c;
        } else overflow=true;
    }
}

static void session_thread(void *arg)
{
    ftps_t *fs = (ftps_t *)arg;
    /* Persistent static workers: no task allocation when clients connect.
     * SDK usb_osal_thread_create spins forever on allocation failure. */
    for(;;) {
        ulTaskNotifyTake(pdTRUE,portMAX_DELAY);
        socket_timeouts(fs->ctl,300,15);
        int one=1,idle=30,intvl=10,cnt=3;
        lwip_setsockopt(fs->ctl,SOL_SOCKET,SO_KEEPALIVE,&one,sizeof(one));
        lwip_setsockopt(fs->ctl,IPPROTO_TCP,TCP_KEEPIDLE,&idle,sizeof(idle));
        lwip_setsockopt(fs->ctl,IPPROTO_TCP,TCP_KEEPINTVL,&intvl,sizeof(intvl));
        lwip_setsockopt(fs->ctl,IPPROTO_TCP,TCP_KEEPCNT,&cnt,sizeof(cnt));
        osd_log("FTP: WORKER READY - SENDING 220");
        s_phase="FTP: CONTROL";
        heap_diag_ftp(true);
        heap_diag_snapshot("FTP OPEN");
        session(fs);
        s_phase="FTP: SESSION CLEANUP";
        pasv_close(fs);
        lwip_close(fs->ctl);
        fs->ctl=-1;
        heap_diag_ftp(false);
        heap_diag_snapshot("FTP CLOSE");
        __atomic_store_n(&fs->in_use,false,__ATOMIC_RELEASE);
        s_phase="FTP: IDLE";
        osd_log("FTP: CLIENT DISCONNECTED");
    }
}

static void ftpd_thread(void *arg)
{
    (void)arg;
    while (netif_default == NULL)     /* lwIP core init + link (see telnetd) */
        usb_osal_msleep(200);

    int lfd = lwip_socket(AF_INET, SOCK_STREAM, 0);
    if (lfd < 0)
        return;
    struct sockaddr_in sa;
    memset(&sa, 0, sizeof(sa));
    sa.sin_family = AF_INET;
    sa.sin_port = PP_HTONS(FTP_PORT);
    sa.sin_addr.s_addr = PP_HTONL(INADDR_ANY);
    int one = 1;
    lwip_setsockopt(lfd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    if(lwip_bind(lfd,(struct sockaddr *)&sa,sizeof(sa))<0 || lwip_listen(lfd,MAX_SESSIONS)<0) {
        osd_log("FTP: BIND/LISTEN FAILED"); lwip_close(lfd); return;
    }
    osd_log("FTP: LISTENING ON PORT 21");

    for (;;) {
        int fd = lwip_accept(lfd, NULL, NULL);
        if (fd < 0) {
            usb_osal_msleep(500);
            continue;
        }
        ftps_t *fs = NULL;
        for (int i = 0; i < MAX_SESSIONS; i++) {
            if (s_sess[i].worker && !__atomic_load_n(&s_sess[i].in_use,__ATOMIC_ACQUIRE)) {
                fs = &s_sess[i];
                break;
            }
        }
        if (!fs) {
            const char *busy = "421 Too many connections.\r\n";
            lwip_send(fd, busy, (int)strlen(busy), 0);
            lwip_close(fd);
            continue;
        }
        fs->ctl=fd;
        fs->pasv=-1;
        __atomic_store_n(&fs->in_use,true,__ATOMIC_RELEASE);
        osd_log("FTP: CLIENT CONNECTED");
        xTaskNotifyGive(fs->worker);
    }
}

void ftpd_init(void)
{
    s_fslock = usb_osal_mutex_create();
    for(unsigned i=0;i<MAX_SESSIONS;++i) {
        ftps_t *fs=&s_sess[i];
        fs->ctl=fs->pasv=-1;
        fs->worker=xTaskCreateStatic(session_thread,"ftps",FTP_STACK_BYTES/sizeof(StackType_t),fs,
            configMAX_PRIORITIES-1-(CONFIG_USBHOST_PSC_PRIO+1),fs->stack,&fs->task);
    }
    usb_osal_thread_create("ftpd", 3072, CONFIG_USBHOST_PSC_PRIO + 1,
                           ftpd_thread, NULL);
}
