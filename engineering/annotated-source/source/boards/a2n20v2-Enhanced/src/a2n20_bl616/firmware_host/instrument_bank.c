// EDU: EDUCATIONAL READING COPY - NOT A BUILD TARGET
// EDU: Baseline: 83b407a5c2a4d93fc513930e039e699ea4886719
// EDU: Original path: boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/instrument_bank.c
// EDU: Original blob: 416e409cc8f701d5dcb66f5927bdeda094fac30b
// EDU: Remove only EDU-marked lines to recover the original fetched source.
// EDU: A2I1 legacy 5,632 PCM bytes, A2I2 up to 64 KiB, A2I3 up to 128 KiB. Newer formats use a 16-byte
// EDU: header, 128-byte descriptor table, and PCM. Each descriptor specifies AY-period boundary, WTP, RTS,
// EDU: frequency numerator and articulation flag. Verify exact length/CRC, ascending zone bounds,
// EDU: page-aligned tables and valid nonzero offset-binary waveform bytes; zero is a DOC end marker. Two
// EDU: physical external 128 KiB slots at 0x080000 and 0x0A0000 support inactive-bank staging, not
// EDU: concurrent playback of two independent instruments. Native DOC region 0x040000..0x05FFFF stays
// EDU: untouched. Read 2 KiB from FAT at a time, transfer and verify segments <=512 B; compare bytes and
// EDU: final CRC before activating. This avoids large MCU allocations and keeps failure atomic at the
// EDU: active-bank selector. A bank switch briefly reinitializes the bridge via Original mode; profile
// EDU: choices depend on the bank flags. The selection is volatile. Generated release uses decaying
// EDU: sustain, not a separately recorded release.
// EDU: Original code and notices follow.
/* Instrument Loader A1: fixed SynthLAB-compatible seven-zone layout.
 * Stage an entire validated payload in the inactive external slot.
 * No writes to native DOC RAM or the active external slot. */
#include "instrument_bank.h"
#include "disk.h"
#include "fpga_spi.h"
#include "ff.h"
#include "settings.h"
#include "osd_console.h"
#include <stdio.h>
#include "FreeRTOS.h"
#include "task.h"
#include <stdint.h>
#include <string.h>

#define INST_CTRL 0x800200u
#define INST_LEGACY_A 0x060000u
#define INST_LEGACY_B 0x070000u
#define INST_BASE_A 0x080000u
#define INST_BASE_B 0x0a0000u
#define INST_BYTES 5632u
#define INST_LAYOUT 1u
#define INST_META_ADDR 0x800300u
#define INST_META_BYTES 128u
#define INST_MAX_BYTES 131072u
#define INST_BATCH 2048u
#define INST_SEGMENT 512u
/* Each 2 KiB file read is staged in <=512-byte SPI segments. */
#define INST_RETRIES 2u
#define REG_AUDIO 0x6fu
#define REG_ROUTE 0x6bu

static int loaded_bank=-1;
static unsigned loaded_flags, loaded_bytes;
static char loaded_path[SETTINGS_NAME_LEN];

// EDU: Read the active bank selector/capability through the dedicated control aperture.
static int bank_read(void)
{
    uint8_t s[6];
    fpga_spi_xfer_read(FPGA_SPACE_LOCAL, INST_CTRL, s, sizeof(s));
    if (!((!memcmp(s,"INS1",4) && s[5]<=3u) || (!memcmp(s,"INS2",4) && s[5]==4u)) ||
        (s[4] & 0xf8u) != 0xa0u ||
        (s[4] & 3u) == 3u || ((s[4] & 7u) == 4u)) return -1;
    return s[4] & 7u;
}
bool instrument_bank_supported(void) { return bank_read() >= 0; }
// EDU: Distinguish older bank formats/maps so an incompatible MCU does not write relocated slots.
static unsigned bank_capability(void)
{
    uint8_t s[6];
    fpga_spi_xfer_read(FPGA_SPACE_LOCAL,INST_CTRL,s,sizeof(s));
    if (!memcmp(s,"INS2",4) && s[5]==4u) return 4u;
    if (!memcmp(s,"INS1",4) && s[5]<=3u) return s[5];
    return 0u;
}
int instrument_bank_profile(void)
{
    if (bank_capability()!=4u) return -1;
    uint8_t v=0;
    fpga_spi_xfer_read(FPGA_SPACE_LOCAL,INST_CTRL+6u,&v,1);
    return (v&0xfcu)==0xa0u && (v&3u)<3u ? (int)(v&3u) : -1;
}
// EDU: Allow only profiles that the loaded descriptor flags can support.
bool instrument_bank_profile_allowed(unsigned p)
{
    if (p>2u || instrument_bank_profile()<0) return false;
    if (!p) return true;
    int bank=bank_read();
    if (bank<0) return false;
    // Embedded and A2I1 are ordinary looping tables, not one-shots.
    if (!(bank&4)) return p==1u;
    if (loaded_bank<0 || bank!=loaded_bank || !loaded_flags) return false;
    // Never offer sustain for a bank with any attack-only zone.
    if (p==1u) return !(loaded_flags&2u);
    // No-release override only makes sense for an all-half-loop bank.
    return !(loaded_flags&3u);
}
const char *instrument_bank_name(void)
{
    int bank=bank_read();
    if (bank==0) return "BUILT-IN SYNTHLAB";
    if (bank<0) return "FPGA UNAVAILABLE";
    if (bank!=loaded_bank) return "EXTERNAL (UNKNOWN FILE)";
    const char *leaf=strrchr(loaded_path,'/');
    return leaf ? leaf+1 : loaded_path;
}
unsigned instrument_bank_size(void)
{
    return loaded_bank>0 && bank_read()==loaded_bank ? loaded_bytes : 0u;
}
const char *instrument_bank_type(void)
{
    int bank=bank_read();
    if (bank==0) return "BUILT-IN";
    if (bank<0) return "UNAVAILABLE";
    if (bank!=loaded_bank) return "UNKNOWN";
    if (!(bank&4)) return "LEGACY LOOP";
    switch (loaded_flags) {
        case 1u: return "SUSTAIN ONLY";
        case 2u: return "ATTACK ONLY";
        case 4u: return "ATK+SUS+REL";
        case 8u: return "ATK+SUSTAIN";
        default: return "MIXED ZONES";
    }
}

// EDU: Request and verify the audio mode transition used to reinitialize ownership safely.
static bool mode_set(uint8_t mode)
{
    for (unsigned i=0; i<8; ++i) {
        fpga_spi_reg_write(REG_AUDIO, mode);
        if (fpga_spi_reg_read(REG_AUDIO) == (uint8_t)(0xa0u | mode) &&
            fpga_spi_reg_read(REG_ROUTE) == (uint8_t)(0xd0u | mode))
            return true;
        vTaskDelay(1);
    }
    return false;
}
// EDU: Wait for outstanding hardware writes before changing the active bank.
static bool writes_idle(void)
{
    return !(fpga_spi_read_status() & FPGA_STATUS_WR_PENDING);
}
/* Switch only after all bytes are verified; briefly use Original mode.
 * Do not persist a temporary audio personality in flash. */
// EDU: Publish a verified inactive bank and check the expected selector; do not commit on a partial file.
static bool bank_commit(unsigned bank, int expected)
{
    uint8_t route = fpga_spi_reg_read(REG_ROUTE);
    if ((route != 0xd0u && route != 0xd1u) || bank_read() != expected)
        return false;
    uint8_t previous = route & 3u;
    bool ok = false;
    if (writes_idle() && mode_set(1)) {
        uint8_t command = (uint8_t)(0xa0u | bank);
        fpga_spi_xfer_write(FPGA_SPACE_LOCAL, INST_CTRL+4u, &command, 1);
        ok = bank_read() == (int)bank;
    }
    bool restored = mode_set(previous);
    return ok && restored;
}
// EDU: Change articulation policy without pretending unsupported attack/release data exists.
bool instrument_bank_set_profile(unsigned profile)
{
    if (instrument_bank_busy() || !instrument_bank_profile_allowed(profile)) return false;
    uint8_t route=fpga_spi_reg_read(REG_ROUTE);
    if (route!=0xd0u && route!=0xd1u) return false;
    bool ok=false;
    // Stop music before selection; bridge reinitializes when returning
    // to Enhanced. Do not write saved boot audio configuration.
    if (writes_idle() && mode_set(1u)) {
        uint8_t cmd=(uint8_t)(0xa0u|profile);
        fpga_spi_xfer_write(FPGA_SPACE_LOCAL,INST_CTRL+6u,&cmd,1);
        ok=instrument_bank_profile()==(int)profile;
    }
    bool restored=mode_set(route&3u);
    return ok && restored;
}
// EDU: Return to the built-in ROM instrument through the same ownership controls.
bool instrument_bank_builtin(void)
{
    if (instrument_bank_busy()) return false;
    int old = bank_read();
    return old >= 0 && bank_commit(0, old);
}

// EDU: Decode the format's explicit little-endian header fields.
static uint32_t le32(const uint8_t *p)
{
    return (uint32_t)p[0] | ((uint32_t)p[1]<<8) |
           ((uint32_t)p[2]<<16) | ((uint32_t)p[3]<<24);
}
// EDU: Incrementally accumulate payload CRC so the full instrument need not fit in SRAM.
static uint32_t crc_update(uint32_t c, const uint8_t *p, unsigned n)
{
    while(n--) {
        c ^= *p++;
        for(unsigned i=0;i<8;++i)
            c=(c>>1) ^ (0xedb88320u & (0u-(c&1u)));
    }
    return c;
}
/* The keyboard/menu service calls poll once per tick, including when Apple
 * video is selected. FatFS owns one static request until completion.
 * No waiting for the broker, no new task/heap allocation, no stack lifetime
 * hazards. The staged bank is never committed on an error or timeout. */
typedef enum {
    I_IDLE, I_PROBE, I_OPEN, I_HEADER, I_META_READ, I_META_WRITE,
    I_META_VERIFY, I_READ, I_WRITE, I_DRAIN,
    I_VERIFY, I_CLOSE, I_COMMIT
} inst_state_t;
static inst_state_t state;
static fs_req_t fs;
static bool pending, failed, opened;
static TickType_t deadline_start;
static char path_copy[SETTINGS_NAME_LEN];
static char status[80]="INSTRUMENT: READY";
static uint8_t h[16], buf[INST_BATCH], got[INST_SEGMENT];
static uint8_t meta[INST_META_BYTES];
static bool a2_format, a3_format;
static unsigned pending_flags;
static uint8_t instrument_capability;
static uint32_t file_size, sample_bytes;
static int old_bank;
static unsigned next_bank;
static uint32_t base, off, crc;
static unsigned batch_len, batch_pos;
static TickType_t load_start;
static uint8_t original_route;
static unsigned chunk_retries, total_retries;

// EDU: Transition the asynchronous loader state and record its timing.
static void phase(inst_state_t next)
{
    state=next;
    deadline_start=xTaskGetTickCount();
}
// EDU: Bound waiting on storage or FPGA responses.
static bool expired(unsigned ms)
{
    return (TickType_t)(xTaskGetTickCount()-deadline_start) >= pdMS_TO_TICKS(ms);
}
// EDU: Report failure and move to cleanup without exposing the incomplete bank.
static void inst_fail(const char *why)
{
    if (!failed) {
        snprintf(status,sizeof(status),"INST ERR: %s",why);
        osd_log("%s",status);
    }
    failed=true;
}
// EDU: Release file/operation state after success or error.
static void finish(void)
{
    if (!failed) {
        loaded_bank=(int)(next_bank | (a2_format?4u:0u));
        loaded_flags=pending_flags;
        loaded_bytes=(unsigned)sample_bytes;
        memcpy(loaded_path,path_copy,strlen(path_copy)+1u);
        unsigned long ms=(unsigned long)(TickType_t)(xTaskGetTickCount()-load_start)*portTICK_PERIOD_MS;
        snprintf(status,sizeof(status),"INST LOADED %lu B IN %lu.%03lu S",(unsigned long)sample_bytes,ms/1000ul,ms%1000ul);
        osd_log("INST: LOAD TIME %lu.%03lu S",ms/1000ul,ms%1000ul);
        osd_log("INST: BANK %u CRC %08lX OK",next_bank,(unsigned long)(crc^0xffffffffu));
        osd_log("INST: ACTIVE - %lu WAVEFORM BYTES",(unsigned long)sample_bytes);
        if (total_retries) osd_log("INST: RECOVERED RETRIES %u",total_retries);
    }
    phase(I_IDLE);
}
bool instrument_bank_busy(void) { return state!=I_IDLE; }
const char *instrument_bank_status(void) { return status; }

// EDU: Queue a selected path and establish a new load operation.
bool instrument_bank_load(const char *path)
{
    if (instrument_bank_busy() || !path || !*path ||
        strlen(path)>=sizeof(path_copy)) return false;
    memcpy(path_copy,path,strlen(path)+1u);
    failed=opened=pending=false;
    off=0;
    batch_len=batch_pos=0;
    load_start=xTaskGetTickCount();
    chunk_retries=total_retries=0;
    a2_format=a3_format=false;
    pending_flags=0u;
    sample_bytes=INST_BYTES;
    crc=0xffffffffu;
    memset(h,0,sizeof(h));
    snprintf(status,sizeof(status),"INST: CHECKING FPGA");
    osd_log("%s",status);
    phase(I_PROBE);
    return true;
}

/* 0 = still pending, 1 = complete, -1 = not submitted before timeout.
 * A submitted request cannot be abandoned, even on timeout. Keep polling
 * the static request and then close the file; menu remains responsive. */
// EDU: Delegate file operations to the storage broker so multiple clients don't independently manipulate
// EDU: FatFS.
static int fs_step(fs_op_t op, void *data, unsigned len, int *fr)
{
    if (!pending) {
        if (expired(10000)) { inst_fail("FS BROKER BUSY"); return -1; }
        memset(&fs,0,sizeof(fs));
        fs.op=op;
        fs.path=path_copy;
        fs.buf=data;
        fs.len=len;
        if (!disk_fs_try_submit(&fs)) return 0;
        pending=true;
        deadline_start=xTaskGetTickCount();
        return 0;
    }
    if (expired(10000)) inst_fail("FS TIMEOUT - DRAINING");
    if (!disk_fs_try_complete(&fs,fr)) return 0;
    pending=false;
    return 1;
}
// EDU: Close the open file before finishing the state machine.
static void close_or_finish(void)
{
    if (opened) phase(I_CLOSE);
    else finish();
}

/* All 16 descriptors are present; unused entries repeat the final one.
 * Bounds are ascending in AY period, last 4095. Validate every DOC
 * address/size/resolution, and guard the bank's entire sample extent. */
// EDU: Validate descriptor and payload constraints before using hardware addresses or committing the bank.
static bool validate_meta(void)
{
    unsigned previous=0;
    pending_flags=0u;
    for(unsigned i=0;i<16;++i) {
        const uint8_t *d=meta+i*8u;
        unsigned limit=(unsigned)d[0]|((unsigned)d[1]<<8);
        uint32_t start=((uint32_t)d[2]<<8) | ((d[3]&0x40u)?65536u:0u);
        uint32_t size=256u<<((d[3]>>3)&7u);
        uint32_t k=(uint32_t)d[4]|((uint32_t)d[5]<<8)|((uint32_t)d[6]<<16);
        unsigned low=previous?previous+1u:2u;
        if(limit<previous || limit>4095u || limit<2u ||
            (d[3]&(a3_format?0x80u:0xc0u)) || (start&(size-1u)) || start+size>sample_bytes ||
            (start&65535u)+size>65536u ||
            d[7]>(a3_format?3u:(instrument_capability>=3u?2u:1u)) || !k || k/limit==0u) return false;
        pending_flags |= 1u<<d[7];
        if (i && limit==previous) {
            if (memcmp(d,d-8,8)) return false;
        } else if (k/low>65535u) return false;
        previous=limit;
    }
    return previous==4095u;
}

// EDU: Advance header/read/stage/verify/commit states incrementally; maintain active-bank protection and
// EDU: progress feedback.
void instrument_bank_poll(void)
{
    int fr=FR_OK, done;
    switch(state) {
    case I_IDLE: return;
    case I_PROBE:
        old_bank=bank_read();
        original_route=fpga_spi_reg_read(REG_ROUTE);
        if (old_bank<0 || (original_route!=0xd0u && original_route!=0xd1u)) {
            inst_fail("FPGA OR AUDIO MODE");
            finish();
            return;
        }
        next_bank=(old_bank & 3)==1 ? 2u : 1u;
        instrument_capability=(uint8_t)bank_capability();
        base=instrument_capability==4u ? (next_bank==1 ? INST_BASE_A : INST_BASE_B) :
                                      (next_bank==1 ? INST_LEGACY_A : INST_LEGACY_B);
        snprintf(status,sizeof(status),"INST: OPENING FILE");
        phase(I_OPEN);
        return;
    case I_OPEN:
        done=fs_step(FSOP_INST_OPEN,NULL,0,&fr);
        if (!done) return;
        opened=done>0 && fr==FR_OK;
        file_size=fs.size;
        if (!opened || file_size<sizeof(h) ||
            file_size>sizeof(h)+INST_META_BYTES+INST_MAX_BYTES) inst_fail("OPEN OR FILE SIZE");
        if (failed) { close_or_finish(); return; }
        snprintf(status,sizeof(status),"INST: CHECKING HEADER");
        phase(I_HEADER);
        return;
    case I_HEADER:
        done=fs_step(FSOP_INST_READ,h,sizeof(h),&fr);
        if (!done) return;
        if (done<0 || fr!=FR_OK || fs.out!=sizeof(h)) inst_fail("HEADER READ");
        if (!failed) {
            uint32_t bytes=le32(h+4);
            if (file_size != sizeof(h)+bytes) inst_fail("FILE LENGTH");
            else if (!memcmp(h,"A2I1",4) && bytes==INST_BYTES &&
                     le32(h+12)==INST_LAYOUT) {
                sample_bytes=INST_BYTES;
            } else if (((!memcmp(h,"A2I2",4) && le32(h+12)==2u) ||
                        (!memcmp(h,"A2I3",4) && le32(h+12)==3u)) &&
                       bytes>INST_META_BYTES && bytes<=INST_META_BYTES+INST_MAX_BYTES &&
                       (bytes%256u)==INST_META_BYTES) {
                a3_format=!memcmp(h,"A2I3",4);
                if (instrument_capability<2u || (a3_format && instrument_capability!=4u))
                    inst_fail("NEW FPGA REQUIRED");
                a2_format=true;
                sample_bytes=bytes-INST_META_BYTES;
                if (!a3_format && sample_bytes>65536u) inst_fail("A2I2 BANK TOO LARGE");
            } else inst_fail("INVALID A2I HEADER");
        }
        if (failed) { close_or_finish(); return; }
        phase(a2_format?I_META_READ:I_READ);
        return;
    case I_META_READ:
        done=fs_step(FSOP_INST_READ,meta,sizeof(meta),&fr);
        if (!done) return;
        if (done<0 || fr!=FR_OK || fs.out!=sizeof(meta)) inst_fail("ZONE TABLE READ");
        if (!failed && !validate_meta()) inst_fail("INVALID ZONE TABLE");
        if (failed) { close_or_finish(); return; }
        crc=crc_update(crc,meta,sizeof(meta));
        phase(I_META_WRITE);
        return;
    case I_META_WRITE:
        if (bank_read()!=old_bank ||
            fpga_spi_reg_read(REG_ROUTE)!=original_route) {
            inst_fail("AUDIO OR BANK CHANGED"); close_or_finish(); return;
        }
        fpga_spi_xfer_write(FPGA_SPACE_LOCAL,INST_META_ADDR+(next_bank-1u)*128u,meta,sizeof(meta));
        phase(I_META_VERIFY);
        return;
    case I_META_VERIFY:
        fpga_spi_xfer_read(FPGA_SPACE_LOCAL,INST_META_ADDR+(next_bank-1u)*128u,got,sizeof(meta));
        if(memcmp(meta,got,sizeof(meta))) { inst_fail("ZONE TABLE READBACK"); close_or_finish(); return; }
        phase(I_READ);
        return;
    case I_READ:
        // off remains unchanged until this read completes. The final batch
        // may be shorter, including A2I1 and custom A2I2/A2I3 banks.
        if (!pending) {
            uint32_t remaining=sample_bytes-off;
            batch_len=remaining>INST_BATCH ? INST_BATCH : (unsigned)remaining;
            batch_pos=0;
        }
        done=fs_step(FSOP_INST_READ,buf,batch_len,&fr);
        if (!done) return;
        if (done<0 || fr!=FR_OK || fs.out!=batch_len) inst_fail("FILE READ");
        if (!failed) {
            for(unsigned j=0;j<batch_len;++j)
                if(!buf[j]) { inst_fail("ZERO SAMPLE BYTE"); break; }
        }
        if (failed) { close_or_finish(); return; }
        // Each source byte contributes exactly once, even on SPI retry.
        crc=crc_update(crc,buf,batch_len);
        chunk_retries=0;
        phase(I_WRITE);
        return;
    case I_WRITE: {
        if (bank_read()!=old_bank ||
            fpga_spi_reg_read(REG_ROUTE)!=original_route) {
            inst_fail("AUDIO OR BANK CHANGED");
            close_or_finish(); return;
        }
        if (!writes_idle()) {
            if (expired(2000)) { inst_fail("SDRAM BUSY"); close_or_finish(); }
            return;
        }
        unsigned n=batch_len-batch_pos;
        if(n>INST_SEGMENT) n=INST_SEGMENT;
        fpga_spi_xfer_write(FPGA_SPACE_SDRAM,base+off,buf+batch_pos,(uint16_t)n);
        phase(I_DRAIN);
        // Advance immediately if the write has drained. No busy waiting.
    }
        /* fall through */
    case I_DRAIN:
        if (fpga_spi_read_status() & FPGA_STATUS_WR_PENDING) {
            if(expired(2000)) { inst_fail("SDRAM WRITE TIMEOUT"); close_or_finish(); }
            return;
        }
        phase(I_VERIFY);
        /* fall through */
    case I_VERIFY: {
        unsigned n=batch_len-batch_pos;
        if(n>INST_SEGMENT) n=INST_SEGMENT;
        if (bank_read()!=old_bank || fpga_spi_reg_read(REG_ROUTE)!=original_route) {
            inst_fail("AUDIO OR BANK CHANGED");
            close_or_finish(); return;
        }
        fpga_spi_xfer_read(FPGA_SPACE_SDRAM,base+off,got,(uint16_t)n);
        if (memcmp(buf+batch_pos,got,n)) {
            // Retry just this segment, keeping its bytes, offset and CRC.
            if (chunk_retries < INST_RETRIES) {
                ++chunk_retries;
                ++total_retries;
                snprintf(status,sizeof(status),"INST: RETRY %u @%lu",chunk_retries,(unsigned long)off);
                osd_log("INST: RETRY %u OFFSET %lu",chunk_retries,(unsigned long)off);
                phase(I_WRITE);
                return;
            }
            osd_log("INST: VERIFY FAILED OFFSET %lu",(unsigned long)off);
            inst_fail("SDRAM READBACK");
            close_or_finish(); return;
        }
        off+=n;
        batch_pos+=n;
        chunk_retries=0;
        if ((off % (a2_format?2048u:512u))==0u || off==sample_bytes) {
            unsigned long ms=(unsigned long)(TickType_t)(xTaskGetTickCount()-load_start)*portTICK_PERIOD_MS;
            snprintf(status,sizeof(status),"INST: VERIFIED %lu/%lu B (%lu%%) %lu.%01lu S",
                     (unsigned long)off,(unsigned long)sample_bytes,
                     (unsigned long)((off*100u)/sample_bytes),ms/1000ul,(ms%1000ul)/100ul);
            osd_log("%s",status);
        }
        if(off==sample_bytes) {
            if ((crc^0xffffffffu)!=le32(h+8)) inst_fail("PAYLOAD CRC");
            close_or_finish();
        } else if(batch_pos==batch_len) phase(I_READ);
        else phase(I_WRITE);
        // At most one segment is written and verified per menu poll.
        return;
    }
    case I_CLOSE:
        done=fs_step(FSOP_INST_CLOSE,NULL,0,&fr);
        if (!done) return;
        // If the broker never accepted CLOSE, retain ownership and retry.
        // Never let a new load reuse the file/request until CLOSE is serviced.
        if (done<0) { phase(I_CLOSE); return; }
        if (fr!=FR_OK) inst_fail("FILE CLOSE");
        opened=false;
        if(failed) { finish(); return; }
        snprintf(status,sizeof(status),"INST: COMMITTING BANK");
        osd_log("%s",status);
        phase(I_COMMIT);
        return;
    case I_COMMIT:
        if (!writes_idle()) {
            if (expired(2000)) { inst_fail("COMMIT WRITE TIMEOUT"); finish(); }
            return;
        }
        if (fpga_spi_reg_read(REG_ROUTE)!=original_route ||
            !bank_commit(next_bank | (a2_format?4u:0u),old_bank)) inst_fail("BANK COMMIT OR ROUTE");
        finish();
        return;
    }
}
