/* Instrument Loader A1: fixed SynthLAB-compatible seven-zone layout.
 * Stage an entire validated payload in the inactive external slot.
 * No writes to native DOC RAM or the active external slot. */
#include "instrument_bank.h"
#include "disk.h"
#include "fpga_spi.h"
#include "ff.h"
#include "FreeRTOS.h"
#include "task.h"
#include <stdint.h>
#include <string.h>

#define INST_CTRL 0x800200u
#define INST_BASE_A 0x060000u
#define INST_BASE_B 0x070000u
#define INST_BYTES 5632u
#define INST_LAYOUT 1u
#define INST_CHUNK 128u
#define REG_AUDIO 0x6fu
#define REG_ROUTE 0x6bu

static int bank_read(void)
{
    uint8_t s[5];
    fpga_spi_xfer_read(FPGA_SPACE_LOCAL, INST_CTRL, s, sizeof(s));
    if (memcmp(s, "INS1", 4) || (s[4] & 0xfcu) != 0xa0u ||
        (s[4] & 3u) == 3u) return -1;
    return s[4] & 3u;
}
bool instrument_bank_supported(void) { return bank_read() >= 0; }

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
static bool wait_writes(void)
{
    for (unsigned i=0; i<1000; ++i) {
        if (!(fpga_spi_read_status() & FPGA_STATUS_WR_PENDING)) return true;
        vTaskDelay(1);
    }
    return false;
}
/* Switch only after all bytes are verified; briefly use Original mode.
 * Do not persist a temporary audio personality in flash. */
static bool bank_commit(unsigned bank, int expected)
{
    uint8_t route = fpga_spi_reg_read(REG_ROUTE);
    if ((route != 0xd0u && route != 0xd1u) || bank_read() != expected)
        return false;
    uint8_t previous = route & 3u;
    bool ok = false;
    if (wait_writes() && mode_set(1)) {
        uint8_t command = (uint8_t)(0xa0u | bank);
        fpga_spi_xfer_write(FPGA_SPACE_LOCAL, INST_CTRL+4u, &command, 1);
        ok = bank_read() == (int)bank;
    }
    bool restored = mode_set(previous);
    return ok && restored;
}
bool instrument_bank_builtin(void)
{
    int old = bank_read();
    return old >= 0 && bank_commit(0, old);
}

static uint32_t le32(const uint8_t *p)
{
    return (uint32_t)p[0] | ((uint32_t)p[1]<<8) |
           ((uint32_t)p[2]<<16) | ((uint32_t)p[3]<<24);
}
static uint32_t crc_update(uint32_t c, const uint8_t *p, unsigned n)
{
    while(n--) {
        c ^= *p++;
        for(unsigned i=0;i<8;++i)
            c=(c>>1) ^ (0xedb88320u & (0u-(c&1u)));
    }
    return c;
}
static bool read_exact(uint8_t *p, unsigned n)
{
    fs_req_t r = { .op=FSOP_INST_READ, .buf=p, .len=n };
    return disk_fs_request(&r)==FR_OK && r.out==n;
}
bool instrument_bank_load(const char *path)
{
    int old = bank_read();
    uint8_t route=fpga_spi_reg_read(REG_ROUTE);
    if(old<0 || (route!=0xd0u && route!=0xd1u)) return false;
    unsigned next = old==1 ? 2u : 1u;
    uint32_t base = next==1 ? INST_BASE_A : INST_BASE_B;
    fs_req_t req = { .op=FSOP_INST_OPEN, .path=path };
    if(disk_fs_request(&req)!=FR_OK) return false;
    uint8_t h[16], buf[INST_CHUNK], got[INST_CHUNK];
    bool ok = req.size==INST_BYTES+sizeof(h) &&
              read_exact(h,sizeof(h)) && !memcmp(h,"A2I1",4) &&
              le32(h+4)==INST_BYTES && le32(h+12)==INST_LAYOUT;
    uint32_t crc=0xffffffffu;
    for(uint32_t off=0;ok && off<INST_BYTES;off+=INST_CHUNK) {
        ok=read_exact(buf,INST_CHUNK);
        if(!ok) break;
        /* Zero is the DOC end-of-wave marker, not signed PCM silence. */
        for(unsigned j=0;j<INST_CHUNK;++j) if(buf[j]==0) ok=false;
        if(!ok || bank_read()!=old) { ok=false; break; }
        crc=crc_update(crc,buf,INST_CHUNK);
        fpga_spi_xfer_write(FPGA_SPACE_SDRAM,base+off,buf,INST_CHUNK);
        if(!wait_writes()) { ok=false; break; }
        fpga_spi_xfer_read(FPGA_SPACE_SDRAM,base+off,got,INST_CHUNK);
        ok=!memcmp(buf,got,INST_CHUNK);
        vTaskDelay(1);
    }
    fs_req_t close_req={.op=FSOP_INST_CLOSE};
    if(disk_fs_request(&close_req)!=FR_OK) ok=false;
    if(!ok || (crc^0xffffffffu)!=le32(h+8)) return false;
    return bank_commit(next,old);
}
