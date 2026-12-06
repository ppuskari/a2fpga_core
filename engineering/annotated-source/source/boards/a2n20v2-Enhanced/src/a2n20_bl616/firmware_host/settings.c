// EDU: EDUCATIONAL READING COPY - NOT A BUILD TARGET
// EDU: Baseline: 83b407a5c2a4d93fc513930e039e699ea4886719
// EDU: Original path: boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/settings.c
// EDU: Original blob: a257e8a872283a45db719a70cc16d18c92a93604
// EDU: Remove only EDU-marked lines to recover the original fetched source.
// EDU: Persistent settings use a version-3 blob in the last flash sector with CRC and readback. M8
// EDU: repurposes reserved bytes for S2 tag and eight packed slot entries, retaining binary size and an
// EDU: old-format projection for rollback. One byte holds high IOSEL nibble and low DEVSEL nibble; upper F
// EDU: means IOSEL empty. The capability register prevents sending packed IDs to older FPGA versions.
// EDU: Validation is O(7 + number of card IDs) with fixed small arrays: reject duplicate owners, enforce
// EDU: paired slots for SSC/Disk II/HDD/Videx, restrict Videx to slot 3 and non-GS, and guard Native/Shared
// EDU: DOC's required DEVSEL on II/IIe. This only checks virtual assignments, not arbitrary physical
// EDU: peripheral conflicts. The legacy projection is intentionally lossy for shared configurations.
// EDU: Original code and notices follow.
/*
 * settings.c — see settings.h. Blob lives in the last 4 KB flash sector.
 */
#include <stdio.h>
#include <string.h>

#include "bflb_flash.h"
#include "settings.h"
#include "fpga_spi.h"

#define SETTINGS_SECTOR_BYTES 4096u

/* Legacy v3 defaults for migration and rollback. */
const uint8_t settings_slot_hw_defaults[8] = {0,0,3,8,2,4,6,0};
// EDU: Pack owners; use F for absent IOSEL when DEVSEL exists, zero for both absent.
uint8_t settings_slot_pack(uint8_t dev,uint8_t io)
{
    if(!dev && !io) return 0;
    return (uint8_t)(((io ? io : 15u)<<4) | dev);
}
// EDU: Extract the low four-bit DEVSEL owner.
uint8_t settings_slot_dev(uint8_t c) { return (uint8_t)(c & 15u); }
// EDU: Extract IOSEL and normalize sentinel F to empty.
uint8_t settings_slot_io(uint8_t c) { uint8_t i=c>>4; return i==15u?0:i; }
// EDU: Migrate legacy IDs to the packed representation and reject unsupported legacy choices.
uint8_t settings_slot_resolve(uint8_t c,int slot)
{
    if(slot<=0 || slot>7) return 0;
    if(c==0xFF) c=settings_slot_hw_defaults[slot];
    if(c==CARD_SUPERSPRITE || c>CARD_MEDIA_MAILBOX) return 0;
    if((c==CARD_VIDEX || c==CARD_MEDIA_MAILBOX) && slot!=3) return 0;
    if(c==CARD_MEDIA_MAILBOX || c==CARD_UTHERNET) return settings_slot_pack(c,0);
    return settings_slot_pack(c,c);
}
// EDU: Choose S2 saved table when tagged, otherwise migrate old single-card settings.
uint8_t settings_slot_effective(int i)
{
    if(i<=0 || i>7) return 0;
    a2_settings_t *s=settings();
    if(s->split_tag[0]=='S' && s->split_tag[1]=='2') return s->split_cards[i];
    return settings_slot_resolve(s->slot_cards[i],i);
}
// EDU: Read the masked capability signature before selecting the SPI wire representation.
bool settings_slot_split_supported(void)
{
    return (fpga_spi_reg_read(SLOT_CAP_REG)&SLOT_CAP_MASK)==SLOT_CAP_SPLIT;
}
// EDU: Read the split-capable machine DIP bit, not a software guess.
bool settings_slot_is_gs(void)
{
    return fpga_spi_reg_read(SLOT_CAP_REG)==(SLOT_CAP_SPLIT|1u);
}
/* Do not send packed bytes to older FPGA firmware. */
// EDU: Send a packed byte only to a capable FPGA; use the legacy projection otherwise.
uint8_t settings_slot_wire(int i)
{
    if(i<=0 || i>7) return 0;
    if(settings_slot_split_supported()) return settings_slot_effective(i);
    uint8_t c=settings()->slot_cards[i];
    if(c==0xFF) c=settings_slot_hw_defaults[i];
    if(c==CARD_SUPERSPRITE || c>CARD_MEDIA_MAILBOX) return 0;
    if((c==CARD_VIDEX || c==CARD_MEDIA_MAILBOX) && i!=3) return 0;
    return c;
}
// EDU: Build two small owner-to-slot tables and enforce uniqueness and per-device constraints before flash
// EDU: or live writes.
bool settings_slot_map_valid(const uint8_t map[8],uint8_t audio,bool gs)
{
    uint8_t dev_slot[9]={0},io_slot[9]={0};
    if(map[0]!=0) return false;
    for(int i=1;i<8;i++) {
        uint8_t d=settings_slot_dev(map[i]),o=settings_slot_io(map[i]);
        if(d>8 || o>8 || d==1 || o==1 || o==5 || o==8) return false;
        if(map[i] && (map[i]>>4)==0) return false;
        if((d==7 || o==7) && (i!=3 || gs)) return false;
        if(d && dev_slot[d]) return false;
        if(o && io_slot[o]) return false;
        if(d) dev_slot[d]=(uint8_t)i;
        if(o) io_slot[o]=(uint8_t)i;
    }
    for(int c=2;c<=8;c++) {
        if(dev_slot[c] && io_slot[c] && dev_slot[c]!=io_slot[c]) return false;
        if((c==3 || c==4 || c==6 || c==7) && dev_slot[c]!=io_slot[c]) return false;
    }
    if(dev_slot[2] && !io_slot[2]) return false;
    if(!gs && (audio==AUDIO_DOC_NATIVE || audio==AUDIO_SHARED) &&
       (!dev_slot[2] || dev_slot[2]!=io_slot[2])) return false;
    return true;
}
// EDU: Copy the checked map, tag S2, and update legacy projection without changing the v3 blob layout.
void settings_slot_set_map(const uint8_t map[8])
{
    a2_settings_t *s=settings();
    memcpy(s->split_cards,map,8);
    s->split_tag[0]='S'; s->split_tag[1]='2';
    for(int i=0;i<8;i++) {
        uint8_t d=settings_slot_dev(map[i]),o=settings_slot_io(map[i]);
        uint8_t c=o?o:d;
        if((c==8 || c==7) && i!=3) c=0;
        s->slot_cards[i]=c;
    }
}
static a2_settings_t s_cfg;
static bool          s_from_flash;
static uint32_t      s_flash_addr;   /* 0 until settings_init() */
static uint32_t      s_flash_size;

/* diagnostics */
static const char *s_load_why = "?";     /* OK/RD/MAG/SZ/VER/CRC */
static char        s_save_why[12] = "-"; /* OK / E<rc>@ER|WR|RB|VF */

/* CRC-32 (IEEE, reflected), bitwise — tiny and fast enough for 128 bytes. */
// EDU: Compute integrity checksum on a byte buffer.
static uint32_t crc32_calc(const uint8_t *p, uint32_t n)
{
    uint32_t crc = 0xFFFFFFFFu;
    while (n--) {
        crc ^= *p++;
        for (int i = 0; i < 8; i++)
            crc = (crc >> 1) ^ (0xEDB88320u & (0u - (crc & 1u)));
    }
    return ~crc;
}

// EDU: Calculate the persistent settings checksum using the layout's defined coverage.
static uint32_t blob_crc(const a2_settings_t *c)
{
    return crc32_calc((const uint8_t *)c,
                      (uint32_t)((const uint8_t *)&c->crc - (const uint8_t *)c));
}

// EDU: Restore defined defaults rather than reusing uninitialized flash bytes.
void settings_reset_defaults(void)
{
    memset(&s_cfg, 0, sizeof(s_cfg));
    s_cfg.magic       = SETTINGS_MAGIC;
    s_cfg.version     = SETTINGS_VERSION;
    s_cfg.size        = sizeof(s_cfg);
    s_cfg.boot_pref   = BOOT_PREF_AUTO;
    s_cfg.audio_mode  = AUDIO_MB_ENHANCED;
    s_cfg.dhcp_enable = 1;
    memset(s_cfg.slot_cards, 0xFF, sizeof(s_cfg.slot_cards));  /* hw default */
}

// EDU: Locate settings sector, load and validate magic/version/size/CRC; fall back safely on invalid data.
void settings_init(void)
{
    s_flash_size = bflb_flash_get_size();
    if (s_flash_size < 0x100000u)        /* sanity: at least 1 MB */
        s_flash_size = 0x400000u;
    s_flash_addr = s_flash_size - SETTINGS_SECTOR_BYTES;

    a2_settings_t blob;
    settings_reset_defaults();
    s_from_flash = false;

    if (bflb_flash_read(s_flash_addr, (uint8_t *)&blob, sizeof(blob)) != 0) {
        s_load_why = "RD";
        return;
    }
    if (blob.magic != SETTINGS_MAGIC) { s_load_why = "MAG"; return; }
    if (blob.size != sizeof(blob))    { s_load_why = "SZ";  return; }
    if (blob.version != SETTINGS_VERSION) { s_load_why = "VER"; return; }
    if (blob_crc(&blob) != blob.crc)  { s_load_why = "CRC"; return; }

    s_cfg = blob;
    /* Old v3 blobs put zero here; reject an invalid future/corrupt value. */
    if (s_cfg.audio_mode >= AUDIO_MODE_COUNT)
        s_cfg.audio_mode = AUDIO_MB_ENHANCED;
    s_from_flash = true;
    s_load_why = "OK";
}

a2_settings_t *settings(void)
{
    return &s_cfg;
}

// EDU: Erase/program/read back the settings sector and report verification failure instead of claiming
// EDU: success.
bool settings_save(void)
{
    int rc;
    if (!s_flash_addr)
        return false;
    s_cfg.magic   = SETTINGS_MAGIC;
    s_cfg.version = SETTINGS_VERSION;
    s_cfg.size    = sizeof(s_cfg);
    s_cfg.crc     = blob_crc(&s_cfg);

    rc = bflb_flash_erase(s_flash_addr, SETTINGS_SECTOR_BYTES);
    if (rc != 0) {
        snprintf(s_save_why, sizeof(s_save_why), "E%d@ER", rc);
        return false;
    }
    rc = bflb_flash_write(s_flash_addr, (uint8_t *)&s_cfg, sizeof(s_cfg));
    if (rc != 0) {
        snprintf(s_save_why, sizeof(s_save_why), "E%d@WR", rc);
        return false;
    }

    /* verify */
    a2_settings_t back;
    rc = bflb_flash_read(s_flash_addr, (uint8_t *)&back, sizeof(back));
    if (rc != 0) {
        snprintf(s_save_why, sizeof(s_save_why), "E%d@RB", rc);
        return false;
    }
    if (memcmp(&back, &s_cfg, sizeof(s_cfg)) != 0) {
        snprintf(s_save_why, sizeof(s_save_why), "VF");
        return false;
    }
    snprintf(s_save_why, sizeof(s_save_why), "OK");
    return true;
}

void settings_debug_line(char *out, int cap)
{
    snprintf(out, cap, "FLASH %luM @%05lX LD:%s SV:%s",
             (unsigned long)(s_flash_size >> 20),
             (unsigned long)s_flash_addr, s_load_why, s_save_why);
}

bool settings_loaded_from_flash(void)
{
    return s_from_flash;
}
