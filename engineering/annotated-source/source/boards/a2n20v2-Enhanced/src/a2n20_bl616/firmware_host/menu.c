// EDU: EDUCATIONAL READING COPY - NOT A BUILD TARGET
// EDU: Baseline: 83b407a5c2a4d93fc513930e039e699ea4886719
// EDU: Original path: boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/menu.c
// EDU: Original blob: 4de999b1ffb5f618efa35cc5c6dcdb7440aca871
// EDU: Remove only EDU-marked lines to recover the original fetched source.
// EDU: Presentation/controller layer for MCU OSD. It builds rows from state, maintains a screen stack, maps
// EDU: HID/gamepad and remote Telnet buttons to actions, and submits operations to their owning tasks.
// EDU: Avoid making a UI action perform a long FAT/SPI/flash operation synchronously. Screen redraw should
// EDU: be bounded; a text page is memory-mapped through shared SPI, and a console burst can steal audio
// EDU: refill bandwidth. Slot editor keeps a draft separate from saved and live state; validate both planes
// EDU: before writing settings, write all slot registers/read back then publish the map. Audio mode changes
// EDU: must validate current and saved maps; they are an ownership transition, not just gain. A2R1 still
// EDU: contains legacy diagnostic menu code, but the corresponding FPGA capability may be absent. Never
// EDU: infer capture hardware exists simply because a menu item exists.
// EDU: Original code and notices follow.
/*
 * menu.c — see menu.h for the model. 80x24 Apple II text page renderer,
 * gamepad navigation, screens for slots / disk images / storage / network /
 * USB device tree, and a generic file picker (no text input anywhere).
 */
#include <stdio.h>
#include <string.h>

#include "ff.h"
#include "fpga_spi.h"
#include "fpga_screen.h"
#include "bflb_mtimer.h"
#include "usbh_core.h"

#include "usbh_xinput.h"
#include "osd_console.h"
#include "settings.h"
#include "disk.h"
#include "mcu_mod_audio.h"
#include "mcu_mod_gain.h"
#include "mcu_mod_now_playing.h"
#include "media_mailbox.h"
#include "fwupdate.h"
#include "fpgaupdate.h"
#include "menu.h"
#include "instrument_bank.h"

/* Button mapping by PAD LABEL: the 8BitDo SN30-style pads (our reference
 * controller) use SNES button positions, so the button PRINTED "A" reports as
 * XInput B, "B" as A, and "X"/"Y" likewise swapped. The on-screen hints show
 * printed labels, so map by label here. If an Xbox-layout pad shows reversed
 * buttons, this becomes a settings toggle (NINTENDO/XBOX labels). */
#define BTN_OK    XINPUT_B     /* labelled "A" */
#define BTN_BACK  XINPUT_A     /* labelled "B" */
#define BTN_VIEW  XINPUT_X     /* labelled "Y" */
#define BTN_BIGUP   XINPUT_RB  /* +16 on numeric choices */
#define BTN_BIGDOWN XINPUT_LB  /* -16 on numeric choices */

/* FPGA video takeover registers (same as osd_console) */
#define REG_VIDEO_ENABLE  0x10u
#define REG_TEXT_MODE     0x11u
#define REG_COL80         0x17u
/* Slot config registers */
#define REG_SLOT_BASE     0x60u
#define REG_SLOT_RECONFIG 0x6Bu

/* ---- display modes ------------------------------------------------------ */
typedef enum { VIEW_APPLE, VIEW_CONSOLE, VIEW_MENU } view_t;

static view_t s_view       = VIEW_APPLE;
static view_t s_mcu_view   = VIEW_CONSOLE; /* TAB first opens the console;
                                           * Y switches to the full menu.
                                           * Last selected MCU view is retained
                                           * when TAB returns to Apple video. */
#define MCU_SCREEN_TIMEOUT_US 180000000u
static uint32_t s_last_mcu_input_us;

/* ---- item model ---------------------------------------------------------- */
typedef enum {
    MI_INFO,      /* label + value, not activatable                       */
    MI_SUBMENU,   /* A enters (action() pushes the screen)                */
    MI_ACTION,    /* A runs action()                                      */
    MI_CHOICE,    /* LEFT/RIGHT/A cycle: on_change(id, dir)               */
    MI_TOGGLE,    /* LEFT/RIGHT/A flip: on_change(id, dir)                */
} mi_type_t;

#define MENU_MAX_ITEMS 64
#define MENU_COLS FPGA_SCREEN_WIDE_W
#define MENU_LABEL_LEN (MENU_COLS - 2) /* full row when the value is empty */
#define MENU_VALUE_LEN 24

typedef struct menu_item {
    mi_type_t type;
    char label[MENU_LABEL_LEN + 1];
    char value[MENU_VALUE_LEN + 1];
    void (*action)(int id);            /* SUBMENU / ACTION                */
    void (*on_change)(int id, int dir);/* CHOICE / TOGGLE                 */
    int  id;
} menu_item_t;

typedef struct menu_screen {
    const char *title;
    void (*build)(void);               /* regenerate items on entry/refresh */
    bool (*on_back)(void);             /* optional: B pressed; true = stay */
} menu_screen_t;

static menu_item_t s_items[MENU_MAX_ITEMS];
static int         s_nitems;

/* navigation stack */
#define MENU_MAX_DEPTH 6
static const menu_screen_t *s_stack[MENU_MAX_DEPTH];
static int s_cursor[MENU_MAX_DEPTH];
static int s_scroll[MENU_MAX_DEPTH];
static int s_depth;

static char s_status[MENU_COLS + 1];              /* one-line status (SAVED, etc.) */
static bool s_wait_remount;            /* auto-refresh when remount finishes */

/* item builder helpers */
// EDU: Create a bounded menu model item describing a choice, action or info row.
static menu_item_t *mi_add(mi_type_t t, const char *label, const char *value)
{
    if (s_nitems >= MENU_MAX_ITEMS)
        return &s_items[MENU_MAX_ITEMS - 1];
    menu_item_t *m = &s_items[s_nitems++];
    memset(m, 0, sizeof(*m));
    m->type = t;
    snprintf(m->label, sizeof(m->label), "%s", label ? label : "");
    snprintf(m->value, sizeof(m->value), "%s", value ? value : "");
    return m;
}

static void set_status(const char *msg)
{
    snprintf(s_status, sizeof(s_status), "%s", msg ? msg : "");
}

/* ---- rendering ----------------------------------------------------------- */
/* Layout: row 0 title bar (inverse), rows 2..20 items (19 visible),
 * row 21 status, row 23 key hints (inverse). */
#define ROW_ITEMS_TOP   2
#define ROWS_ITEMS      19

static void put_row(int row, const char *text, bool inverse)
{
    char line[MENU_COLS + 1];
    snprintf(line, sizeof(line), "%-*.*s", MENU_COLS, MENU_COLS, text ? text : "");
    fpga_screen_set_inverse(inverse);
    fpga_screen_goto(0, row);
    fpga_screen_puts(line);
    fpga_screen_set_inverse(false);
}

static void selectable_hint(const menu_item_t *m, char *out, int cap)
{
    switch (m->type) {
    case MI_SUBMENU: snprintf(out, cap, ">");  break;
    case MI_CHOICE:
    case MI_TOGGLE:  snprintf(out, cap, "%s", m->value); break;
    case MI_ACTION:  snprintf(out, cap, "*");  break;
    default:         snprintf(out, cap, "%s", m->value); break;
    }
}

// EDU: Render the model into the current 40/80-column OSD layout; keep SPI traffic outside audio deadlines.
static void paint(void)
{
    if (s_view != VIEW_MENU)
        return;

    const menu_screen_t *scr = s_stack[s_depth];
    int cur = s_cursor[s_depth];
    int top = s_scroll[s_depth];

    fpga_screen_clear();

    char bar[MENU_COLS + 1];
    snprintf(bar, sizeof(bar), " A2FPGA  %-*.*s", MENU_COLS - 9, MENU_COLS - 9, scr->title);
    put_row(0, bar, true);

    for (int i = 0; i < ROWS_ITEMS; i++) {
        int idx = top + i;
        if (idx >= s_nitems)
            break;
        const menu_item_t *m = &s_items[idx];
        char val[MENU_VALUE_LEN + 2];
        selectable_hint(m, val, sizeof(val));
        char line[MENU_COLS + 1];
        if (val[0]) {
            /* File/action rows need only one marker; retain maximum filename space. */
            const int vw = (m->type == MI_SUBMENU || m->type == MI_ACTION) ? 1 : MENU_VALUE_LEN;
            const int lw = MENU_LABEL_LEN - vw;
            snprintf(line, sizeof(line), " %-*.*s%*.*s ",
                     lw, lw, m->label, vw, vw, val);
        } else
            snprintf(line, sizeof(line), " %-*.*s ", MENU_LABEL_LEN, MENU_LABEL_LEN, m->label);
        put_row(ROW_ITEMS_TOP + i, line, idx == cur);
    }

    if (s_nitems > ROWS_ITEMS) {
        char pos[MENU_COLS + 1];
        snprintf(pos, sizeof(pos), "%*s%s", MENU_COLS - 2, "",
                 (top + ROWS_ITEMS < s_nitems) ? "+" : " ");
        put_row(21, s_status[0] ? s_status : pos, false);
    } else {
        put_row(21, s_status, false);
    }

    /* Keyboard keys AND gamepad labels; A/B are not keyboard letters. */
    put_row(23, " ENTER/A: OK   ESC/B: BACK   TAB: APPLE VIDEO   Y: CONSOLE/MENU ", true);

    fpga_spi_reg_write(REG_TEXT_MODE, 1);
    fpga_spi_reg_write(REG_VIDEO_ENABLE, 1);
}

/* ---- navigation ---------------------------------------------------------- */
// EDU: Enter a submenu using the screen stack and build its model.
static void screen_push(const menu_screen_t *scr)
{
    if (s_depth + 1 >= MENU_MAX_DEPTH)
        return;
    s_depth++;
    s_stack[s_depth]  = scr;
    s_cursor[s_depth] = 0;
    s_scroll[s_depth] = 0;
    set_status("");
    s_nitems = 0;
    scr->build();
}

// EDU: Leave a screen; honor unsaved-edit handling before returning.
static void screen_pop(void)
{
    if (s_depth == 0)
        return;
    s_depth--;
    set_status("");
    s_nitems = 0;
    s_stack[s_depth]->build();
}

// EDU: Rebuild the active screen from current state without altering the navigation stack.
static void screen_refresh(void)
{
    s_nitems = 0;
    s_stack[s_depth]->build();
    if (s_cursor[s_depth] >= s_nitems)
        s_cursor[s_depth] = s_nitems ? s_nitems - 1 : 0;
    if (s_scroll[s_depth] > s_cursor[s_depth])
        s_scroll[s_depth] = s_cursor[s_depth];
}

static bool item_selectable(const menu_item_t *m)
{
    return m->type != MI_INFO;
}

static void move_cursor(int dir)
{
    if (!s_nitems)
        return;
    int cur = s_cursor[s_depth];
    for (int step = 0; step < s_nitems; step++) {
        cur += dir;
        if (cur < 0) cur = s_nitems - 1;
        if (cur >= s_nitems) cur = 0;
        if (item_selectable(&s_items[cur]))
            break;
    }
    s_cursor[s_depth] = cur;
    /* keep in view */
    if (cur < s_scroll[s_depth])
        s_scroll[s_depth] = cur;
    if (cur >= s_scroll[s_depth] + ROWS_ITEMS)
        s_scroll[s_depth] = cur - ROWS_ITEMS + 1;
}

/* ---- settings save helper ------------------------------------------------ */
static void save_settings_status(void)
{
    set_status(settings_save() ? " SETTINGS SAVED" : " SAVE FAILED (RAM ONLY)");
}

/* ======================= SCREEN: SLOTS ==================================== */
/* IIgs-control-panel model: this screen edits a DRAFT copy of the slot
 * map. LEFT/RIGHT only step the draft; nothing is checked, saved or applied
 * until SAVE, so moving a card from one slot to another never clobbers the
 * other slots while you step through the choices. SAVE refuses a map that
 * resolves one card to two slots (the slotmaker decode answers in one slot
 * only) and names the pair; B (back) with unsaved edits warns once, then
 * drops the draft, like Esc in the IIgs control panel. */
static const char *card_name(uint8_t id)
{
    switch (id) {
    case 0:    return "EMPTY";
    case 1:    return "SUPERSPRITE";
    case 2:    return "MOCKINGBOARD";
    case 3:    return "SUPER SERIAL";
    case 4:    return "DISK II";
    case 5:    return "UTHERNET II";
    case 6:    return "PRODOS HDD";
    case CARD_VIDEX: return "VIDEX 80-COL";
    case CARD_MEDIA_MAILBOX: return "A2MEDIA";
    case 0xFF: return "DEFAULT";
    default:   return "?";
    }
}

/* M8: edit DEVSEL and IOSEL independently. Zero means no FPGA
 * response (native motherboard or physical card may use that range).
 * Expansion ROM ownership stays with its IOSEL card, not a third map. */
static uint8_t s_slot_draft[8];
static bool s_slot_back_warned;
static const uint8_t dev_choices[]={0,2,3,4,5,6,7,8};
static const uint8_t io_choices[]={0,2,3,4,6,7};

// EDU: Compare draft to saved effective packed map.
static bool slots_dirty(void)
{
    for(int i=0;i<8;i++)
        if(s_slot_draft[i]!=settings_slot_effective(i)) return true;
    return false;
}
// EDU: Read the actual FPGA slot register and convert legacy representation for display.
static uint8_t slot_live_card(int i)
{
    uint8_t c=fpga_spi_reg_read((uint8_t)(REG_SLOT_BASE+i));
    return settings_slot_split_supported()?c:settings_slot_resolve(c,i);
}
// EDU: Cycle allowed owner IDs independently per plane; keep edits in draft until explicit save.
static void slots_change(int id,int dir)
{
    int slot=id/2; bool io=(id&1)!=0;
    const uint8_t *choices=io?io_choices:dev_choices;
    int n=io?(int)sizeof(io_choices):(int)sizeof(dev_choices);
    uint8_t d=settings_slot_dev(s_slot_draft[slot]),o=settings_slot_io(s_slot_draft[slot]);
    uint8_t old=io?o:d;
    int idx=0;
    for(int j=0;j<n;j++) if(choices[j]==old) idx=j;
    do { idx=(idx+(dir<0?n-1:1))%n; }
    while(choices[idx]==CARD_VIDEX && (slot!=3 || settings_slot_is_gs()));
    if(io) o=choices[idx]; else d=choices[idx];
    s_slot_draft[slot]=settings_slot_pack(d,o);
    s_slot_back_warned=false;
    set_status(" UNSAVED - CHECK BOTH ADDRESS OWNERS");
    screen_refresh();
}
// EDU: Validate map against current audio and GS DIP, persist settings with rollback of RAM copy if save
// EDU: fails.
static int slots_commit(void)
{
    if(!settings_slot_split_supported()) {
        set_status(" INSTALL MATCHING M8 SPLIT FPGA FIRST");
        return -1;
    }
    if(!settings_slot_map_valid(s_slot_draft,settings()->audio_mode,settings_slot_is_gs())) {
        set_status(" CONFLICT: DUPLICATE / PAIR / DOC / VIDEX");
        return -1;
    }
    /* Preserve old settings if flash save fails. */
    uint8_t old_cards[8],old_split[8],old_tag[2];
    memcpy(old_cards,settings()->slot_cards,8);
    memcpy(old_split,settings()->split_cards,8);
    memcpy(old_tag,settings()->split_tag,2);
    settings_slot_set_map(s_slot_draft);
    if(!settings_save()) {
        memcpy(settings()->slot_cards,old_cards,8);
        memcpy(settings()->split_cards,old_split,8);
        memcpy(settings()->split_tag,old_tag,2);
        set_status(" SAVE FAILED - MAP NOT APPLIED");
        return -1;
    }
    s_slot_back_warned=false;
    set_status(" SAVED - APPLIES AT NEXT BOOT");
    return 1;
}
static void slots_save(int id)
{
    (void)id; slots_commit(); screen_refresh();
}
// EDU: Write/read back all packed slots with retries; assert reconfig only after all eight succeed.
static bool slots_program_hw(void)
{
    for(int i=0;i<8;i++) {
        uint8_t c=settings_slot_wire(i);
        bool ok=false;
        for(int attempt=0;attempt<5 && !ok;attempt++) {
            fpga_spi_reg_write((uint8_t)(REG_SLOT_BASE+i),c);
            ok=fpga_spi_reg_read((uint8_t)(REG_SLOT_BASE+i))==c;
        }
        if(!ok) return false;
    }
    fpga_spi_reg_write(REG_SLOT_RECONFIG,1);
    return true;
}
// EDU: Commit saved settings and publish to hardware; Apple reset/reboot is required for software to
// EDU: rediscover peripherals.
static void slots_apply_now(int id)
{
    (void)id;
    if(slots_commit()>0)
        set_status(slots_program_hw()?" SAVED + APPLIED - REBOOT APPLE II":
                                      " SAVED - MAP WRITE FAILED; REBOOT REQUIRED");
    screen_refresh();
}
static void slots_load_defaults(int id)
{
    (void)id;
    for(int i=0;i<8;i++)
        s_slot_draft[i]=settings_slot_resolve(0xFF,i);
    s_slot_back_warned=false;
    set_status(" BASELINE DEFAULTS LOADED - SAVE TO KEEP");
    screen_refresh();
}
/* Presets edit draft only; no changes to host control panel or flash. */
// EDU: Populate draft preset only; don't silently overwrite physical-card or native Control Panel choices.
static void slots_profile(int id)
{
    static const uint8_t plus[8]={0,0xF8,0x33,0x77,0x25,0x44,0x66,0};
    static const uint8_t iie [8]={0,0xF5,0x33,0xF8,0x22,0x44,0x66,0};
    static const uint8_t gs  [8]={0,0,0x25,0xF8,0,0,0,0};
    if(id==0 && settings_slot_is_gs()) {
        set_status(" VIDEX PRESET IS FOR APPLE ][+ ONLY");
        screen_refresh(); return;
    }
    memcpy(s_slot_draft,id==0?plus:id==1?iie:gs,8);
    s_slot_back_warned=false;
    set_status(" PRESET LOADED - CHECK PHYSICAL CARDS THEN SAVE");
    screen_refresh();
}
// EDU: Warn before discarding unsaved edits.
static bool slots_on_back(void)
{
    if(!slots_dirty() || s_slot_back_warned) return false;
    s_slot_back_warned=true;
    set_status(" UNSAVED EDITS - B AGAIN TO DISCARD");
    return true;
}
static void slots_build(void)
{
    for(int i=1;i<8;i++) {
        uint8_t live=slot_live_card(i);
        for(int io=0;io<2;io++) {
            char label[MENU_LABEL_LEN+1];
            uint8_t v=io?settings_slot_io(s_slot_draft[i]):settings_slot_dev(s_slot_draft[i]);
            uint8_t now=io?settings_slot_io(live):settings_slot_dev(live);
            snprintf(label,sizeof(label),"%cSLOT %d %s (NOW:%s)",v==now?' ':'*',i,
                     io?"IOSEL":"DEVSEL",card_name(now));
            menu_item_t *m=mi_add(MI_CHOICE,label,v?card_name(v):"NATIVE / EMPTY");
            m->on_change=slots_change; m->id=i*2+io;
        }
    }
    mi_add(MI_INFO,"","");
    menu_item_t *m=mi_add(MI_ACTION,"SAVE (APPLIES AT NEXT BOOT)","");
    m->action=slots_save;
    m=mi_add(MI_ACTION,"SAVE + APPLY NOW (RECONFIG)","");
    m->action=slots_apply_now;
    m=mi_add(MI_ACTION,"LOAD BASELINE DEFAULTS","");
    m->action=slots_load_defaults;
    m=mi_add(MI_ACTION,"PRESET: APPLE ][+ (VIDEX / MEDIA SLOT 1)","");
    m->action=slots_profile; m->id=0;
    m=mi_add(MI_ACTION,"PRESET: APPLE IIe (MEDIA SLOT 3)","");
    m->action=slots_profile; m->id=1;
    m=mi_add(MI_ACTION,"PRESET: IIgs (NATIVE TEXT + MOUSE)","");
    m->action=slots_profile; m->id=2;
    mi_add(MI_INFO,"NATIVE / EMPTY = NO FPGA RESPONSE IN THIS RANGE","");
    mi_add(MI_INFO,"VIDEX / SSC / DISK II / HDD NEED BOTH HALVES","");
    mi_add(MI_INFO,"CHECK PHYSICAL CARD I/O BEFORE SHARING","");
}
static const menu_screen_t SCR_SLOTS={"SLOT ASSIGNMENTS",slots_build,slots_on_back};
static void slots_enter(void)
{
    for(int i=0;i<8;i++) s_slot_draft[i]=settings_slot_effective(i);
    s_slot_back_warned=false;
    screen_push(&SCR_SLOTS);
}

/* ======================= SCREEN: FILE PICKER ============================== */
/* Generic list-of-files picker: fills a target settings name field. */
static disk_list_ent_t s_pick_ents[64]; /* one menu page only */
static int   s_pick_count;
static bool  s_pick_fw;                        /* firmware picker mode */
static bool  s_pick_fpga;                      /* FPGA bitstream picker mode */
/* Full 512-entry directory snapshot, shown in 48-entry MOD pages;
 * other pickers retain their preexisting 64-entry view. */
#define MOD_PICK_PAGE_SIZE 48
static int   s_pick_page, s_pick_total;
static int   s_pick_fs_error;  /* 0=none, 255=timeout, else FatFS FRESULT */
static bool  s_pick_inst;                      /* external instrument picker */
static bool  s_pick_mod;                       /* runtime .MOD music picker */
static bool  s_pick_juke_start;                /* choose playlist starting track */
static char  s_pick_path[SETTINGS_NAME_LEN];   /* current subdir ("" = root) */
static char *s_pick_target;            /* settings field to write */
static const char *const *s_pick_exts; /* NULL-terminated extension list */
static uint8_t s_pick_eject_bit;       /* eject_mask bit for this volume */

/* Load (or reload) the current picker directory via the disk thread. */
// EDU: Start asynchronous filesystem picker operation using broker rather than direct UI FatFS access.
static void picker_load(void)
{
    s_pick_count = 0;
    s_pick_total = 0;
    s_pick_fs_error = 255; /* overwritten when scan finishes */
    disk_list_begin(s_pick_path, s_pick_exts);
    /* SD/FatFS scans of 500 LFNs may exceed 2s (especially via FPGA SD
     * tunnel). Wait up to 15s for the full disk-thread snapshot; never
     * mislabel an unfinished scan as an empty folder. */
    for (int waited = 0; waited < 15000; waited += 20) {
        int n = disk_list_poll_page(s_pick_ents,
                s_pick_mod ? MOD_PICK_PAGE_SIZE : 64,
                s_pick_mod ? s_pick_page*MOD_PICK_PAGE_SIZE : 0,
                &s_pick_total);
        if (n >= 0) {
            s_pick_count = n;
            s_pick_fs_error=0;
            break;
        }
        if(n < -1) {
            s_pick_fs_error=-n-2;
            break;
        }
        usb_osal_msleep(20);
    }
    if(s_pick_fs_error==255)
        osd_log("PICK DIR TIMEOUT: /%s (15000ms)",s_pick_path);
}

/* The disk thread already holds the full, alphabetically sorted snapshot
 * in g_list_ents[0..g_list_count). Paging within the SAME folder must only
 * copy 48 entries at offset page*48. Do not call disk_list_begin() here:
 * doing so rereads and resorts all ~500 SD/FatFS entries on every keystroke.
 *
 * The only callers of disk_list_begin are picker_load() on initial entry,
 * folder change, or explicit reopening of the picker. Other FatFS clients
 * (MOD/jukebox/FTP/Apple M2 mailbox) have independent handles/catalogs. */
// EDU: Render a bounded page from stable directory snapshot.
static void picker_page_from_snapshot(void)
{
    int n = disk_list_poll_page(s_pick_ents, MOD_PICK_PAGE_SIZE,
                               s_pick_page*MOD_PICK_PAGE_SIZE,
                               &s_pick_total);
    if (n >= 0) {
        s_pick_count = n;
        s_pick_fs_error = 0;
        return;
    }
    if (n == -1) {
        /* Snapshot was invalidated by another scan; recover by refreshing. */
        picker_load();
        return;
    }
    s_pick_count = 0;
    s_pick_fs_error = -n-2;
    osd_log("PICK PAGE CACHE ERROR: /%s page=%d err=%d",
            s_pick_path,s_pick_page+1,s_pick_fs_error);
}

// EDU: Resolve selected file/directory and dispatch action to its consumer.
static void picker_choose(int id)
{
    /* J1: choose the currently displayed folder, with or without children.
     * The folder selection survives no global picker state mutations. */
    if (s_pick_mod && !s_pick_juke_start && (id == -4 || id == -5)) {
        /* screen_pop() clears s_status: publish the scan feedback AFTER
         * returning to the MOD player menu, not before it. */
        const bool accepted=mod_audio_jukebox_start(s_pick_path,id==-5);
        screen_pop();
        set_status(!accepted ? "INVALID JUKEBOX DIRECTORY" :
                   id==-5 ? "JUKEBOX TREE: QUEUED" :
                            "JUKEBOX FOLDER: QUEUED");
        return;
    }
    if(s_pick_mod && (id == -6 || id == -7)) {
        const int previous_page=s_pick_page;
        if(id==-6 && s_pick_page>0)--s_pick_page;
        if(id==-7 && (s_pick_page+1)*MOD_PICK_PAGE_SIZE<s_pick_total)
            ++s_pick_page;
        if(s_pick_page==previous_page)return;
        /* A valid directory snapshot is already in MCU RAM. Only copy the
         * requested slice; scanning 506 FAT entries again costs seconds. */
        if(s_pick_fs_error==0)
            picker_page_from_snapshot();
        else
            picker_load();
        s_cursor[s_depth]=0;
        s_scroll[s_depth]=0;
        screen_refresh();
        return;
    }
    if (id == -3) {                            /* UP: parent directory */
        char *slash = strrchr(s_pick_path, '/');
        if (slash)
            *slash = '\0';
        else
            s_pick_path[0] = '\0';
        s_pick_page=0;
        picker_load();
        s_cursor[s_depth] = 0;
        s_scroll[s_depth] = 0;
        screen_refresh();
        return;
    }
    if (id >= 0 && s_pick_ents[id].is_dir) {   /* descend into subdirectory */
        size_t plen = strlen(s_pick_path);
        size_t nlen = strlen(s_pick_ents[id].name);
        if (plen + (plen ? 1 : 0) + nlen >= sizeof(s_pick_path)) {
            set_status(" PATH TOO LONG");
            return;
        }
        if (plen)
            s_pick_path[plen++] = '/';
        memcpy(s_pick_path + plen, s_pick_ents[id].name, nlen + 1);
        s_pick_page=0;
        picker_load();
        s_cursor[s_depth] = 0;
        s_scroll[s_depth] = 0;
        screen_refresh();
        return;
    }

    if (s_pick_fw || s_pick_fpga || s_pick_mod || s_pick_inst) { /* runtime file */
        char full[SETTINGS_NAME_LEN];
        int n;
        if (s_pick_path[0])
            n = snprintf(full, sizeof(full), "%s/%s",
                         s_pick_path, s_pick_ents[id].name);
        else
            n = snprintf(full, sizeof(full), "%s", s_pick_ents[id].name);
        if (n >= (int)sizeof(full)) {
            set_status(" PATH TOO LONG");
            return;
        }
        if (s_pick_inst) {
            bool ok = instrument_bank_load(full);
            screen_pop();
            set_status(ok ? "INSTRUMENT LOAD QUEUED" : "BUSY OR INVALID INSTRUMENT PATH");
            return;
        }
        if (s_pick_mod) {
            if (s_pick_juke_start) {
                const bool accepted=mod_audio_jukebox_start_from_file(full);
                screen_pop(); /* publish status after screen stack transition */
                set_status(accepted ? "JUKEBOX: SELECTED START QUEUED" :
                                       "INVALID JUKEBOX START FILE");
                return;
            }
            if (mod_audio_choose(full))
                set_status("SONG SELECTED - MCU LOADING");
            else
                set_status("INVALID .MOD FILE PATH");
        } else if (s_pick_fpga || s_pick_fw) {
            /* Return to the owning updater, never silently switch targets.
             * Publish feedback after screen_pop(), which clears the status. */
            bool ok = s_pick_fpga ? fpgaupdate_request(full) : fwupdate_request(full);
            bool fpga = s_pick_fpga;
            screen_pop();
            set_status(ok ? (fpga ? "FPGA IMAGE SELECTED" : "MCU IMAGE SELECTED")
                          : "UPDATE NOT ACCEPTED - CANCEL OTHER STAGED IMAGE FIRST");
            if (!ok) osd_log("%s: UPDATE REQUEST REJECTED", fpga ? "FPGA" : "MCU");
            return;
        }
        screen_pop();                          /* back to the parent screen */
        return;
    }

    if (id == -2) {                            /* EJECT: leave unmounted */
        settings()->eject_mask |= s_pick_eject_bit;
    } else if (id == -1) {                     /* AUTO: built-in names */
        s_pick_target[0] = '\0';
        settings()->eject_mask &= (uint8_t)~s_pick_eject_bit;
    } else {
        /* full path: subdir/name (must fit the settings field) */
        int n;
        if (s_pick_path[0])
            n = snprintf(s_pick_target, SETTINGS_NAME_LEN, "%s/%s",
                         s_pick_path, s_pick_ents[id].name);
        else
            n = snprintf(s_pick_target, SETTINGS_NAME_LEN, "%s",
                         s_pick_ents[id].name);
        if (n >= SETTINGS_NAME_LEN) {
            s_pick_target[0] = '\0';
            set_status(" PATH TOO LONG");
            return;
        }
        settings()->eject_mask &= (uint8_t)~s_pick_eject_bit;
    }
    save_settings_status();
    disk_request_remount();
    s_wait_remount = true;                     /* refresh when it lands */
    screen_pop();
}

static void picker_build(void)
{
    menu_item_t *m;
    if (s_pick_path[0]) {
        char cur[MENU_LABEL_LEN + 1];
        snprintf(cur, sizeof(cur), "DIR: /%s", s_pick_path);
        mi_add(MI_INFO, cur, "");
        m = mi_add(MI_ACTION, "(UP ONE DIRECTORY)", "");
        m->action = picker_choose;
        m->id = -3;
    } else if (!s_pick_fw && !s_pick_fpga && !s_pick_mod && !s_pick_inst) {
        m = mi_add(MI_ACTION, "(AUTO - BUILT-IN NAMES)", "");
        m->action = picker_choose;
        m->id = -1;
        m = mi_add(MI_ACTION, "(EJECT - NO IMAGE)", "");
        m->action = picker_choose;
        m->id = -2;
    }
    if (s_pick_mod) {
        char paging[MENU_COLS + 1];
        snprintf(paging,sizeof paging,"PAGE %d/%d - %d FILES",
                 s_pick_page+1,(s_pick_total+MOD_PICK_PAGE_SIZE-1)/
                                    MOD_PICK_PAGE_SIZE,s_pick_total);
        mi_add(MI_INFO,paging,"");
        if(s_pick_page>0) {
            m=mi_add(MI_ACTION,"(PREVIOUS 48 FILES)","");
            m->action=picker_choose;
            m->id=-6;
        }
        if (!s_pick_juke_start) {
            m = mi_add(MI_ACTION, "(JUKEBOX: THIS FOLDER)", "");
            m->action = picker_choose;
            m->id = -4;
            m = mi_add(MI_ACTION, "(JUKEBOX: WITH SUBFOLDERS)", "");
            m->action = picker_choose;
            m->id = -5;
        } else {
            mi_add(MI_INFO, "PICK THE FIRST MOD TO PLAY", "");
            mi_add(MI_INFO, "CONTINUES THROUGH FOLDER", "");
        }
    }
    for (int i = 0; i < s_pick_count; i++) {
        if (s_pick_ents[i].is_dir) {
            char label[MENU_LABEL_LEN + 1];
            snprintf(label, sizeof(label), "%s/", s_pick_ents[i].name);
            m = mi_add(MI_SUBMENU, label, "");
        } else {
            m = mi_add(MI_ACTION, s_pick_ents[i].name, "");
        }
        m->action = picker_choose;
        m->id = i;
    }
    if(s_pick_mod && (s_pick_page+1)*MOD_PICK_PAGE_SIZE<s_pick_total) {
        m=mi_add(MI_ACTION,"(NEXT 48 FILES)","");
        m->action=picker_choose;
        m->id=-7;
    }
    if (s_pick_fs_error) {
        char fs_error[22];
        snprintf(fs_error,sizeof fs_error,"ERROR %d",s_pick_fs_error);
        mi_add(MI_INFO,s_pick_fs_error==255 ?
               "DIRECTORY SCAN TIMEOUT" :
               s_pick_fs_error==100 ? "DIRECTORY LIMIT >512" :
               "FAT DIRECTORY READ FAILED",fs_error);
    } else if (!s_pick_count) {
        mi_add(MI_INFO, "NO MATCHING IMAGES OR FOLDERS", "");
    }
}

static const menu_screen_t SCR_PICKER = { "CHOOSE FILE", picker_build };

static void picker_open(char *target, const char *const *exts,
                        uint8_t eject_bit)
{
    s_pick_inst = false;
    s_pick_fw        = false;
    s_pick_fpga      = false;
    s_pick_mod       = false;
    s_pick_juke_start = false;
    s_pick_target    = target;
    s_pick_exts      = exts;
    s_pick_eject_bit = eject_bit;
    s_pick_path[0]   = '\0';   /* start at the volume root */
    s_pick_page=0;
    /* FatFS is not re-entrant: the scan runs in the disk thread (the pad is
     * idle for the few ms we block here). */
    picker_load();
    screen_push(&SCR_PICKER);
}

/* ======================= SCREEN: DISK IMAGES ============================== */
static const char *const k_floppy_exts[] = { "dsk", "do", "po", "2mg", "nib", NULL };
static const char *const k_hdd_exts[]    = { "hdv", "po", "2mg", NULL };

static void disks_pick(int id)
{
    if (id < 2)
        picker_open(settings()->disk_img[id], k_floppy_exts,
                    (uint8_t)(1u << id));
    else
        picker_open(settings()->hdd_img[id - 2], k_hdd_exts,
                    (uint8_t)(1u << (4 + id - 2)));
}

static void disks_rescan(int id)
{
    (void)id;
    disk_request_remount();
    s_wait_remount = true;
    set_status(" RESCANNING...");
}

static void disks_build(void)
{
    disk_info_t di;
    for (int v = 0; v < 2; v++) {
        disk_get_floppy_info(v, &di);
        char label[MENU_LABEL_LEN + 1];
        snprintf(label, sizeof(label), "D%d %s", v + 1,
                 di.mounted ? di.name :
                 (settings()->eject_mask & (1u << v)) ? "(EJECTED)"
                                                      : "(NO IMAGE FOUND)");
        menu_item_t *m = mi_add(MI_SUBMENU, label, di.mounted ? di.detail : "");
        m->action = disks_pick;
        m->id = v;
    }
    for (int u = 0; u < 2; u++) {
        disk_get_hdd_info(u, &di);
        char label[MENU_LABEL_LEN + 1];
        snprintf(label, sizeof(label), "HD%d %s", u + 1,
                 di.mounted ? di.name :
                 (settings()->eject_mask & (1u << (4 + u))) ? "(EJECTED)"
                                                            : "(NO IMAGE FOUND)");
        menu_item_t *m = mi_add(MI_SUBMENU, label, di.mounted ? di.detail : "");
        m->action = disks_pick;
        m->id = 2 + u;
    }
    mi_add(MI_INFO, "", "");
    menu_item_t *m = mi_add(MI_ACTION, "RESCAN / REMOUNT ALL", "");
    m->action = disks_rescan;
    mi_add(MI_INFO, "SELECT A DRIVE TO CHANGE ITS IMAGE", "");
}

static const menu_screen_t SCR_DISKS = { "DISK IMAGES", disks_build };

/* ======================= SCREEN: STORAGE ================================== */
static void storage_change(int id, int dir)
{
    (void)id;
    int p = settings()->boot_pref + dir;
    if (p < 0) p = 2;
    if (p > 2) p = 0;
    settings()->boot_pref = (uint8_t)p;
    save_settings_status();
    screen_refresh();
}

static const char *boot_pref_name(uint8_t p)
{
    switch (p) {
    case BOOT_PREF_USB: return "USB ONLY";
    case BOOT_PREF_SD:  return "SD ONLY";
    default:            return "AUTO";
    }
}

static void storage_build(void)
{
    menu_item_t *m = mi_add(MI_CHOICE, "STORAGE SOURCE",
                            boot_pref_name(settings()->boot_pref));
    m->on_change = storage_change;
    mi_add(MI_INFO, "ACTIVE BACKEND",
           disk_backend_is_usb() ? "USB" : "SD CARD");
    mi_add(MI_INFO, "", "");
    m = mi_add(MI_ACTION, "RESCAN / REMOUNT ALL", "");
    m->action = disks_rescan;
    mi_add(MI_INFO, "AUTO = USB IF PRESENT, ELSE SD CARD", "");
    mi_add(MI_INFO, "CHANGES APPLY ON RESCAN OR NEXT BOOT", "");
}

static const menu_screen_t SCR_STORAGE = { "STORAGE", storage_build };

/* ======================= SCREEN: IP OCTET EDITOR ========================== */
/* Edits one 4-octet address in the settings with LEFT/RIGHT (+/-1, hold to
 * repeat) and LB/RB (+/-16). No text input needed. */
static uint8_t    *s_octets;           /* points at settings field [4] */
static const char *s_octets_name;

static void octet_change(int id, int dir)
{
    s_octets[id] = (uint8_t)(s_octets[id] + dir);
    save_settings_status();
    screen_refresh();
}

static void octets_build(void)
{
    for (int i = 0; i < 4; i++) {
        char label[MENU_LABEL_LEN + 1], val[8];
        snprintf(label, sizeof(label), "%s OCTET %d", s_octets_name, i + 1);
        snprintf(val, sizeof(val), "%d", s_octets[i]);
        menu_item_t *m = mi_add(MI_CHOICE, label, val);
        m->on_change = octet_change;
        m->id = i;
    }
    mi_add(MI_INFO, "", "");
    mi_add(MI_INFO, "LEFT/RIGHT: +/-1   LB/RB: +/-16", "");
}

static const menu_screen_t SCR_OCTETS = { "EDIT ADDRESS", octets_build };

static void octets_open(uint8_t *field, const char *name)
{
    s_octets      = field;
    s_octets_name = name;
    screen_push(&SCR_OCTETS);
}

/* ======================= SCREEN: NETWORK ================================== */
static void net_change(int id, int dir)
{
    (void)id; (void)dir;
    settings()->dhcp_enable = !settings()->dhcp_enable;
    save_settings_status();
    screen_refresh();
}

static void net_edit(int id)
{
    switch (id) {
    case 0: octets_open(settings()->static_ip,   "IP");      break;
    case 1: octets_open(settings()->static_mask, "NETMASK"); break;
    case 2: octets_open(settings()->static_gw,   "GATEWAY"); break;
    }
}

static void net_apply(int id)
{
    (void)id;
    menu_hook_net_apply();
    set_status(" APPLIED TO ACTIVE INTERFACE");
    screen_refresh();
}

static void fmt_ip(char *out, int cap, const uint8_t ip[4])
{
    snprintf(out, cap, "%d.%d.%d.%d", ip[0], ip[1], ip[2], ip[3]);
}

static void net_build(void)
{
    a2_settings_t *st = settings();
    menu_item_t *m = mi_add(MI_TOGGLE, "DHCP", st->dhcp_enable ? "ON" : "OFF");
    m->on_change = net_change;

    if (!st->dhcp_enable) {
        char v[16];
        fmt_ip(v, sizeof(v), st->static_ip);
        m = mi_add(MI_SUBMENU, "STATIC IP", v);
        m->action = net_edit; m->id = 0;
        fmt_ip(v, sizeof(v), st->static_mask);
        m = mi_add(MI_SUBMENU, "NETMASK", v);
        m->action = net_edit; m->id = 1;
        fmt_ip(v, sizeof(v), st->static_gw);
        m = mi_add(MI_SUBMENU, "GATEWAY", v);
        m->action = net_edit; m->id = 2;
    }
    m = mi_add(MI_ACTION, "APPLY NOW", "");
    m->action = net_apply;
    mi_add(MI_INFO, "(ALSO APPLIES AT NEXT BOOT)", "");
    mi_add(MI_INFO, "", "");

    char lines[6][41];
    int n = menu_hook_net_lines(lines, 6);
    for (int i = 0; i < n; i++)
        mi_add(MI_INFO, lines[i], "");
}

static const menu_screen_t SCR_NETWORK = { "NETWORK", net_build };

/* ======================= SCREEN: USB DEVICES ============================== */
static void usb_tree_walk(struct usbh_hub *hub, int depth)
{
    if (!hub)
        return;
    for (int i = 0; i < CONFIG_USBHOST_MAX_EHPORTS; i++) {
        struct usbh_hubport *p = &hub->child[i];
        if (!p->connected)
            continue;
        char label[MENU_LABEL_LEN + 1];
        const char *drv = "?";
        if (p->config.intf[0].class_driver &&
            p->config.intf[0].class_driver->driver_name)
            drv = p->config.intf[0].class_driver->driver_name;
        snprintf(label, sizeof(label), "%*s%d-%d %04X:%04X %s",
                 depth * 2, "", hub->is_roothub ? 1 : hub->index,
                 p->port, p->device_desc.idVendor, p->device_desc.idProduct,
                 drv);
        char val[MENU_VALUE_LEN + 1];
        snprintf(val, sizeof(val), "%s",
                 p->speed == 2 ? "HS" : p->speed == 1 ? "FS" : "LS");
        mi_add(MI_INFO, label, val);
        if (p->iProduct && p->iProduct[0]) {
            char pl[MENU_LABEL_LEN + 1];
            snprintf(pl, sizeof(pl), "%*s%s", depth * 2 + 4, "", p->iProduct);
            mi_add(MI_INFO, pl, "");
        }
        if (p->self)
            usb_tree_walk(p->self, depth + 1);
    }
}

static void usb_refresh(int id)
{
    (void)id;
    screen_refresh();
}

static void usb_build(void)
{
    extern struct usbh_bus g_usbhost_bus[];
    mi_add(MI_INFO, "ROOT HUB (BL616 EHCI)", "");
    usb_tree_walk(&g_usbhost_bus[0].hcd.roothub, 1);
    mi_add(MI_INFO, "", "");
    menu_item_t *m = mi_add(MI_ACTION, "REFRESH", "");
    m->action = usb_refresh;
}

static const menu_screen_t SCR_USB = { "USB DEVICES", usb_build };

/* ======================= SCREEN: FIRMWARE UPDATE ========================== */
static const char *const k_fw_exts[] = { "bin", NULL };
static const char *const k_fpga_exts[] = { "binx", "fs", "bin", NULL };

static void fw_pick(int id)
{
    s_pick_inst = false;
    (void)id;
    s_pick_fw        = true;
    s_pick_fpga      = false;
    s_pick_mod       = false;
    s_pick_target    = NULL;
    s_pick_exts      = k_fw_exts;
    s_pick_eject_bit = 0;
    s_pick_path[0]   = '\0';
    picker_load();
    screen_push(&SCR_PICKER);
}

static bool s_fw_installing;   /* freeze the UI: the install page owns it */
static bool s_fw_boot_success;
static bool s_fw_success_pending;
static bool s_fpga_installing;
static int s_fpga_boot_result;
static bool s_fpga_result_pending;

// EDU: Commit a prepared MCU update; do not begin flash erase during selection.
static void fw_install(int id)
{
    (void)id;
    if (fwupdate_state() != FWU_STAGED || fpgaupdate_owns_stage()) {
        set_status("MCU IMAGE NOT READY - CANCEL FPGA UPDATE FIRST");
        screen_refresh();
        return;
    }
    /* Paint a dedicated page and freeze the UI on it: the commit stops the
     * MCU (interrupts off) for the ~minute of flash writing, then the new
     * firmware restarts itself, so this frame is the instruction sheet for
     * the frozen period. */
    s_fw_installing = true;
    fpga_screen_clear();
    put_row(0,  "INSTALLING MCU FIRMWARE (BL616 STAGE2)", true);
    put_row(4,  "THE MENU AND KEYBOARD ARE PAUSED DURING FLASH PROGRAMMING.", false);
    put_row(5,  "THE STATUS LINE BELOW WILL SHOW PROGRAMMING / VERIFYING / CRC OK.", false);
    put_row(6,  "USB DEVICES MAY TEMPORARILY DISCONNECT.", false);
    put_row(9,  "THE MCU WILL ATTEMPT TO RESTART INTO THE NEW FIRMWARE.", false);
    put_row(12, "IF CRC OK REMAINS ON SCREEN AND RESTART STALLS, POWER CYCLE.", false);
    put_row(13, "IF VERIFY FAILED OR CPU EXCEPTION APPEARS, RECOVER VIA PC STAGE2.", false);
    put_row(16, "AFTER RESTART, CHECK THE MCU BUILD TIME IN MCU UPDATE.", false);
    put_row(19, "PREPARING USB SHUTDOWN AND FLASH COMMIT...", false);
    put_row(23, "DO NOT POWER OFF DURING PROGRAMMING OR VERIFICATION", true);
    fpga_spi_reg_write(REG_TEXT_MODE, 1);
    fpga_spi_reg_write(REG_VIDEO_ENABLE, 1);
    fwupdate_commit();   /* the disk thread takes it from here */
}

static void fw_cancel(int id)
{
    (void)id;
    fwupdate_cancel();
    screen_refresh();
}

static void fw_build(void)
{
    menu_item_t *m;
    {
        char b[MENU_LABEL_LEN + 1];
        snprintf(b, sizeof(b), "INSTALLED: %s %s", __DATE__, __TIME__);
        mi_add(MI_INFO, b, "");
        snprintf(b, sizeof(b), "APP FLASH BASE: 0x%lX",
                 (unsigned long)fwupdate_app_base());
        mi_add(MI_INFO, b, "");
    }
    if (s_fw_boot_success)
        mi_add(MI_INFO, "MCU UPDATE SUCCESSFUL - NEW FIRMWARE BOOTED", "");
    mi_add(MI_INFO, "", "");

    if (fpgaupdate_owns_stage()) {
        mi_add(MI_INFO, "FPGA UPDATE OWNS THE SHARED OTA STAGING AREA", "");
        mi_add(MI_INFO, "RETURN TO FPGA UPDATE AND SELECT CANCEL WHEN READY", "");
        return;
    }
    switch (fwupdate_state()) {
    case FWU_IDLE:
        m = mi_add(MI_ACTION, "CHOOSE MCU FIRMWARE FILE (.BIN)", "");
        m->action = fw_pick;
        break;
    case FWU_STAGING:
    case FWU_VERIFYING:
        mi_add(MI_INFO, fwupdate_message(), "");
        mi_add(MI_INFO, "(DISKS KEEP SERVING MEANWHILE)", "");
        break;
    case FWU_STAGED:
        mi_add(MI_INFO, fwupdate_message(), "");
        mi_add(MI_INFO, "", "");
        m = mi_add(MI_ACTION, "INSTALL MCU FIRMWARE NOW", "");
        m->action = fw_install;
        m = mi_add(MI_ACTION, "CANCEL", "");
        m->action = fw_cancel;
        break;
    case FWU_ERROR:
        mi_add(MI_INFO, fwupdate_message(), "");
        m = mi_add(MI_ACTION, "CHOOSE MCU FIRMWARE FILE (.BIN)", "");
        m->action = fw_pick;
        break;
    default:
        mi_add(MI_INFO, "INSTALLING...", "");
        break;
    }
    mi_add(MI_INFO, "", "");
    mi_add(MI_INFO, "INSTALL FREEZES THIS SCREEN FOR ABOUT", "");
    mi_add(MI_INFO, "A MINUTE. DO NOT POWER OFF DURING IT.", "");
    mi_add(MI_INFO, "THE BOARD RESTARTS BY ITSELF WHEN THE", "");
    mi_add(MI_INFO, "INSTALL FINISHES. IF INTERRUPTED,", "");
    mi_add(MI_INFO, "RECOVER VIA PC FLASHING (UPDATE-BUTTON", "");
    mi_add(MI_INFO, "BOOT MODE).", "");
}

static const menu_screen_t SCR_FWUPDATE = { "MCU UPDATE", fw_build };

/* ======================= SCREEN: FPGA UPDATE ============================== */
static void fpga_pick(int id)
{
    s_pick_inst = false;
    (void)id;
    s_pick_fw        = false;
    s_pick_fpga      = true;
    s_pick_mod       = false;
    s_pick_target    = NULL;
    s_pick_exts      = k_fpga_exts;            /* Gowin .binx, .fs or raw .bin */
    s_pick_eject_bit = 0;
    s_pick_path[0]   = '\0';
    picker_load();
    screen_push(&SCR_PICKER);
}

static void fpga_cancel(int id)
{
    (void)id;
    fpgaupdate_cancel();
    screen_refresh();
}

/* Read the gateware build stamp via indexed reg 0x3F (write index, read
 * ASCII digit; 0x7F is the XFER opcode and must never be used as a reg).
 * Cores predating the register return zeros -> unknown. */
static bool fpga_core_version(char *out, size_t cap)
{
    char v[15];
    for (int i = 0; i < 14; i++) {
        fpga_spi_reg_write(0x3Fu, (uint8_t)i);
        v[i] = (char)fpga_spi_reg_read(0x3Fu);
        if (v[i] < '0' || v[i] > '9')
            return false;
    }
    v[14] = 0;
    /* Same shape as the MCU's __DATE__ __TIME__ ("Jul  4 2026 17:59:43"). */
    static const char mon[12][4] = { "Jan", "Feb", "Mar", "Apr", "May",
                                     "Jun", "Jul", "Aug", "Sep", "Oct",
                                     "Nov", "Dec" };
    int m = (v[4] - '0') * 10 + (v[5] - '0');
    if (m < 1 || m > 12)
        return false;
    int d = (v[6] - '0') * 10 + (v[7] - '0');
    snprintf(out, cap, "%s %2d %.4s %.2s:%.2s:%.2s",
             mon[m - 1], d, v, v + 8, v + 10, v + 12);
    return true;
}

// EDU: Commit the separately staged gateware update.
static void fpga_install(int id)
{
    (void)id;
    if (fpgaupdate_state()!=FPU_READY) {
        set_status("FPGA IMAGE NOT READY");
        return;
    }
    s_fpga_installing=true;
    s_fw_installing=true;
    fpga_screen_clear();
    put_row(0,  "INSTALLING FPGA FIRMWARE (GOWIN CORE)", true);
    put_row(3,  "STAGED IMAGE CRC WILL BE RECHECKED BEFORE ERASE.", false);
    put_row(5,  "HDMI WILL GO DARK WHILE THE FPGA CONFIG FLASH IS PROGRAMMED.", false);
    put_row(7,  "APPLE, STORAGE, AUDIO, USB AND NETWORK SERVICES WILL RESTART.", false);
    put_row(9,  "AFTER VERIFIED READBACK THE CORE RELOADS AND THE MCU RESTARTS.", false);
    put_row(12, "THE NEW FPGA UPDATE SCREEN WILL CONFIRM SUCCESS IF RELOAD WORKS.", false);
    put_row(15, "IF RECOVERY IS NEEDED, USE PC JTAG PROGRAMMING OF A KNOWN-GOOD .FS.", false);
    put_row(19, "PREPARING STORAGE AND FPGA FLASH COMMIT...", false);
    put_row(23, "DO NOT POWER OFF DURING FPGA PROGRAMMING OR VERIFICATION", true);
    fpga_spi_reg_write(REG_TEXT_MODE,1);
    fpga_spi_reg_write(REG_VIDEO_ENABLE,1);
    fpgaupdate_commit();
}

static void fpga_build(void)
{
    menu_item_t *m;
    {
        char ver[24];
        char line[MENU_LABEL_LEN + 1];
        if (fpga_core_version(ver, sizeof(ver)))
            snprintf(line, sizeof(line), "CORE: %s", ver);
        else
            snprintf(line, sizeof(line), "CORE: (NO VERSION REG)");
        mi_add(MI_INFO, line, "");
        mi_add(MI_INFO, "", "");
    }
    if (s_fpga_boot_result>0)
        mi_add(MI_INFO, "FPGA UPDATE SUCCESSFUL - CRC VERIFIED - CORE RELOADED", "");
    else if (s_fpga_boot_result<0)
        mi_add(MI_INFO, "FPGA UPDATE ABORTED - ORIGINAL FLASH NOT ERASED", "");
    fwu_state_t fw = fwupdate_state();
    if (fw != FWU_IDLE && fw != FWU_ERROR) {
        mi_add(MI_INFO, "MCU UPDATE OWNS THE SHARED OTA STAGING AREA", "");
        mi_add(MI_INFO, "RETURN TO MCU UPDATE AND SELECT CANCEL WHEN READY", "");
        return;
    }
    switch (fpgaupdate_state()) {
    case FPU_IDLE:
        m = mi_add(MI_ACTION, "CHOOSE CORE FILE (.BINX / .FS / .BIN)", "");
        m->action = fpga_pick;
        break;
    case FPU_CHECKING:
    case FPU_STAGING:
    case FPU_VERIFYING:
        mi_add(MI_INFO, fpgaupdate_message(), "");
        mi_add(MI_INFO, "RUNNING FPGA REMAINS ACTIVE", "");
        break;
    case FPU_READY:
        mi_add(MI_INFO, fpgaupdate_message(), "");
        mi_add(MI_INFO, "", "");
        mi_add(MI_INFO, "STOP APPLE DISK ACTIVITY, MOD PLAYBACK AND FTP FIRST.", "");
        mi_add(MI_INFO, "HDMI WILL GO DARK; FPGA AND MCU WILL RESTART.", "");
        m = mi_add(MI_ACTION, "INSTALL FPGA FIRMWARE NOW", "");
        m->action = fpga_install;
        m = mi_add(MI_ACTION, "CANCEL", "");
        m->action = fpga_cancel;
        break;
    case FPU_ERROR:
        mi_add(MI_INFO, fpgaupdate_message(), "");
        m = mi_add(MI_ACTION, "CHOOSE CORE FILE (.BINX / .FS / .BIN)", "");
        m->action = fpga_pick;
        break;
    default:
        mi_add(MI_INFO, "INSTALLING...", "");
        break;
    }
    mi_add(MI_INFO, "", "");
    mi_add(MI_INFO, "PREFERRED: GOWIN .BINX (FASTEST FROM SD)", "");
    mi_add(MI_INFO, "ALSO ACCEPTS GOWIN .FS OR RAW FPGA .BIN", "");
    mi_add(MI_INFO, "SD OR USB SOURCE - CRC VERIFIED IN MCU OTA FLASH", "");
    mi_add(MI_INFO, "CANCEL TO RELEASE THE SHARED OTA STAGING AREA", "");
}

static const menu_screen_t SCR_FPGAUPDATE = { "FPGA UPDATE", fpga_build };

/* Single update hub: MCU stage2 and FPGA configuration have independent
 * file pickers, validators and commit paths, but share the OTA scratch. */
static void update_enter(int id)
{
    if (id == 0) screen_push(&SCR_FWUPDATE);
    else if (id == 1) screen_push(&SCR_FPGAUPDATE);
}

static void update_build(void)
{
    menu_item_t *m = mi_add(MI_SUBMENU, "MCU UPDATE (BL616 STAGE2)", "");
    m->action = update_enter;
    m->id = 0;
    m = mi_add(MI_SUBMENU, "FPGA UPDATE (GOWIN CORE)", "");
    m->action = update_enter;
    m->id = 1;
    mi_add(MI_INFO, "", "");
    mi_add(MI_INFO, "MCU: BL616 FIRMWARE .BIN - STAGE, VERIFY, INSTALL", "");
    mi_add(MI_INFO, "FPGA: .BINX / .FS / RAW .BIN - STAGE, VERIFY, INSTALL", "");
    mi_add(MI_INFO, "ONLY ONE UPDATE MAY OWN THE SHARED STAGING AREA", "");
    mi_add(MI_INFO, "CANCEL A STAGED IMAGE BEFORE SWITCHING TARGETS", "");
    if (fpgaupdate_owns_stage())
        mi_add(MI_INFO, "STAGING AREA OWNER: FPGA", "");
    else if (fwupdate_state() != FWU_IDLE && fwupdate_state() != FWU_ERROR)
        mi_add(MI_INFO, "STAGING AREA OWNER: MCU", "");
    else
        mi_add(MI_INFO, "STAGING AREA: AVAILABLE", "");
}

static const menu_screen_t SCR_UPDATE_HUB = { "FIRMWARE UPDATE", update_build };

/* ======================= SCREEN: AUDIO CONFIG ============================== */
/* Persist the audio personality and apply it LIVE through A3 0x6F;
 * never reconfigure slots or reset the Apple II to change audio. */
#define REG_AUDIO_MODE 0x6Fu
#define REG_AUDIO_ROUTE_A3 0x6Bu /* D0-D3 from the active FPGA audio mux */
/* Cold boot diagnostics are snapshots of actual FPGA readback.
 * Saved mode is applied twice: in early main, and after a proven
 * storage mount immediately before the M641 Apple /RES release.
 * The menu's user-triggered live mode switch remains independent. */
typedef struct {
    uint8_t wanted;
    uint8_t request;
    uint8_t route;
    uint8_t attempts;
    bool attempted;
    bool verified;
} audio_boot_diag_t;

static audio_boot_diag_t s_audio_boot_early;
static audio_boot_diag_t s_audio_boot_before_release;

// EDU: Write and read back saved mode at the intended boot phase; old gateware may not be ready on early
// EDU: SPI contact.
static bool audio_apply_saved_boot(audio_boot_diag_t *diag, const char *phase)
{
    const uint8_t wanted = settings()->audio_mode;
    uint8_t request = 0u;
    uint8_t route = 0u;
    bool verified = false;
    int attempts = 0;

    /* A3 0x6F is always writable. Send it even if an early readback is
     * unavailable; each transaction is checked against BOTH accepted
     * mode and active mixer route. A late retry is essential because
     * early-main SPI writes occasionally get lost on real hardware. */
    for (int attempt = 0; attempt < 16 && !verified; ++attempt) {
        attempts++;
        fpga_spi_reg_write(REG_AUDIO_MODE, wanted);
        request = fpga_spi_reg_read(REG_AUDIO_MODE);
        route = fpga_spi_reg_read(REG_AUDIO_ROUTE_A3);
        verified = request == (uint8_t)(0xA0u | wanted) &&
                   route == (uint8_t)(0xD0u | wanted);
        if (!verified)
            bflb_mtimer_delay_us(50);
    }

    /* Mark attempted LAST: menu can never display an incomplete snapshot. */
    diag->wanted = wanted;
    diag->request = request;
    diag->route = route;
    diag->attempts = (uint8_t)attempts;
    diag->verified = verified;
    diag->attempted = true;

    osd_log("AUD %s S=%u F=%02X RT=%02X %s N=%d", phase,
            (unsigned)wanted, (unsigned)request, (unsigned)route,
            verified ? "OK" : "FAILED", attempts);
    return verified;
}

bool menu_audio_apply_saved_early(void)
{
    return audio_apply_saved_boot(&s_audio_boot_early, "EARLY");
}

bool menu_audio_apply_saved_before_release(void)
{
    return audio_apply_saved_boot(&s_audio_boot_before_release, "PRE-RES");
}

static void audio_boot_status(char out[13], const audio_boot_diag_t *diag)
{
    if (!diag->attempted) {
        snprintf(out, 13, "PENDING");
        return;
    }
    snprintf(out, 13, "S%u %02X/%02X %s", (unsigned)diag->wanted,
             (unsigned)diag->request, (unsigned)diag->route,
             diag->verified ? "OK" : "BAD");
}

static uint8_t s_audio_draft;
static const uint8_t k_audio_order[AUDIO_MODE_COUNT] = {
    AUDIO_MB_ORIGINAL, AUDIO_MB_ENHANCED, AUDIO_DOC_NATIVE, AUDIO_SHARED
};
static const char *audio_name(uint8_t mode)
{
    switch (mode) {
    case AUDIO_MB_ORIGINAL: return "ORIGINAL MB";
    case AUDIO_MB_ENHANCED: return "ENHANCED MB";
    case AUDIO_DOC_NATIVE:  return "NATIVE DOC";
    case AUDIO_SHARED:      return "SHARED";
    default:                return "INVALID";
    }
}
static void audio_change(int id, int dir)
{
    (void)id;
    int idx = 0;
    for (int i = 0; i < (int)AUDIO_MODE_COUNT; i++)
        if (k_audio_order[i] == s_audio_draft) { idx = i; break; }
    idx = (idx + (dir < 0 ? (int)AUDIO_MODE_COUNT - 1 : 1))
        % (int)AUDIO_MODE_COUNT;
    s_audio_draft = k_audio_order[idx];
    set_status(" NOT SAVED - DOWN THEN ENTER TO SAVE");
    screen_refresh();
}
// EDU: Validate current/saved slot mapping with requested mode, then persist and apply via the existing
// EDU: live mode register.
static void audio_save(int id)
{
    (void)id;
    if(settings_slot_split_supported()) {
        uint8_t saved[8],live[8];
        saved[0]=live[0]=0;
        for(int i=1;i<8;i++) {
            saved[i]=settings_slot_effective(i);
            live[i]=slot_live_card(i);
        }
        bool gs=settings_slot_is_gs();
        if(!settings_slot_map_valid(saved,s_audio_draft,gs) ||
           !settings_slot_map_valid(live,s_audio_draft,gs)) {
            set_status(" AUDIO MODE NEEDS COMPATIBLE SAVED + LIVE SLOT MAP");
            screen_refresh(); return;
        }
    }
    uint8_t previous = settings()->audio_mode;
    settings()->audio_mode = s_audio_draft;
    if (settings_save()) {
        /* A3 live: set the FPGA personality now. Do not touch slots,
         * Apple RESET, USB, or the F0 boot-rearm command. Software
         * already playing may need to reinitialize its AY/DOC voices. */
        uint8_t request = 0u;
        uint8_t route = 0u;
        bool applied = false;
        for (int attempt = 0; attempt < 8 && !applied; ++attempt) {
            fpga_spi_reg_write(REG_AUDIO_MODE, s_audio_draft);
            request = fpga_spi_reg_read(REG_AUDIO_MODE);
            route = fpga_spi_reg_read(REG_AUDIO_ROUTE_A3);
            applied = request == (uint8_t)(0xA0u | s_audio_draft) &&
                      route == (uint8_t)(0xD0u | s_audio_draft);
            if (!applied)
                bflb_mtimer_delay_us(50);
        }
        osd_log("AUD LIVE S=%u F=%02X RT=%02X %s",
                (unsigned)s_audio_draft, (unsigned)request, (unsigned)route,
                applied ? "OK" : "FAILED");
        set_status(applied ? " AUDIO SAVED + APPLIED LIVE" :
                             " AUDIO SAVED; FPGA DID NOT APPLY");
    } else {
        settings()->audio_mode = previous;
        set_status(" AUDIO SAVE FAILED - NOT CHANGED");
    }
    screen_refresh();
}
static const char *const k_inst_exts[] = {"a2i", NULL};
static void instrument_pick(int id)
{
    (void)id;
    if (instrument_bank_busy()) { set_status("INSTRUMENT LOAD IN PROGRESS"); return; }
    if (!instrument_bank_supported()) {
        set_status("NEW FPGA REQUIRED FOR INSTRUMENTS");
        screen_refresh();
        return;
    }
    s_pick_inst = true;
    s_pick_fw = s_pick_fpga = s_pick_mod = s_pick_juke_start = false;
    s_pick_target = NULL;
    s_pick_exts = k_inst_exts;
    s_pick_eject_bit = 0;
    s_pick_path[0] = '\0';
    s_pick_page = 0;
    picker_load();
    screen_push(&SCR_PICKER);
}
static void instrument_builtin(int id)
{
    (void)id;
    bool ok = instrument_bank_builtin();
    set_status(ok ? "BUILT-IN PIANO RESTORED" : "RESTORE FAILED - CHECK AUDIO MODE");
    screen_refresh();
}
static const char *instrument_profile_name(int p)
{
    switch(p) {
        case 0: return "AUTO";
        case 1: return "SUSTAIN ONLY";
        case 2: return "ATK+SUSTAIN";
        default: return "LEGACY";
    }
}
// EDU: Cycle only supported articulation policies for the active bank.
static void instrument_type_change(int id,int dir)
{
    (void)id;
    int p=instrument_bank_profile();
    if (p<0 || instrument_bank_busy()) return;
    for (unsigned i=0;i<3u;++i) {
        p=(p+(dir<0?2:1))%3;
        if (instrument_bank_profile_allowed((unsigned)p)) {
            bool ok=instrument_bank_set_profile((unsigned)p);
            set_status(ok ? "INSTRUMENT TYPE APPLIED" : "TYPE CHANGE FAILED");
            screen_refresh(); return;
        }
    }
}
static void instrument_build(void)
{
    if (instrument_bank_busy()) {
        mi_add(MI_INFO,"INSTRUMENT LOAD IN PROGRESS","");
        mi_add(MI_INFO,instrument_bank_status(),"");
        return;
    }
    mi_add(MI_INFO,"ACTIVE INSTRUMENT FILE","");
    mi_add(MI_INFO,instrument_bank_name(),"");
    unsigned bytes=instrument_bank_size();
    char size[16];
    if (bytes) snprintf(size,sizeof(size),"%lu B",(unsigned long)bytes);
    else snprintf(size,sizeof(size),"--");
    mi_add(MI_INFO,"WAVEFORM SIZE",size);
    mi_add(MI_INFO,"FILE CAPABILITY",instrument_bank_type());
    int p=instrument_bank_profile();
    menu_item_t *m=mi_add(p>=0?MI_CHOICE:MI_INFO,"INSTRUMENT TYPE",instrument_profile_name(p));
    if (p>=0) m->on_change=instrument_type_change;
    m=mi_add(MI_ACTION,"SELECT INSTRUMENT FILE (.A2I)","");
    m->action=instrument_pick;
    m=mi_add(MI_ACTION,"RESTORE BUILT-IN PIANO","");
    m->action=instrument_builtin;
    mi_add(MI_INFO,"AUTO USES FILE'S ZONE CAPABILITIES","");
    mi_add(MI_INFO,"STOP MUSIC BEFORE CHANGING TYPE","");
}
static const menu_screen_t SCR_INSTRUMENT = {"INSTRUMENT SELECT",instrument_build};
static void instrument_enter(int id)
{
    (void)id;
    screen_push(&SCR_INSTRUMENT);
}
/* Read only on explicit screen open/refresh, never in the audio polling loop.
 * Probe signature before issuing any writes so older FPGA local RAM is safe. */
#define RT_DIAG_ADDR 0x800400u
// EDU: Check capability before presenting retrigger telemetry; lean hardware returns zero.
static bool rt_diag_supported(void)
{
    uint8_t sig[4];
    fpga_spi_xfer_read(FPGA_SPACE_LOCAL, RT_DIAG_ADDR, sig, sizeof(sig));
    return memcmp(sig, "RTD1", 4) == 0;
}
static void rt_diag_refresh(int id)
{
    (void)id;
    screen_refresh();
}
static void rt_diag_clear(int id)
{
    (void)id;
    if (!instrument_bank_busy() && rt_diag_supported()) {
        uint8_t cmd = 0x5a;
        fpga_spi_xfer_write(FPGA_SPACE_LOCAL, RT_DIAG_ADDR+4u, &cmd, 1);
        set_status("RETRIGGER COUNTERS CLEARED");
    } else set_status("BUSY OR FPGA UNSUPPORTED");
    screen_refresh();
}
#define MB_TRACE_ADDR 0x800420u
static bool mb_trace_header(uint8_t h[8])
{
    fpga_spi_xfer_read(FPGA_SPACE_LOCAL,MB_TRACE_ADDR,h,8);
    return (memcmp(h,"MBT1",4)==0 || memcmp(h,"MBT2",4)==0) && h[7]==2;
}
static void mb_trace_arm_mode(uint8_t cmd)
{
    uint8_t h[8];
    if (!instrument_bank_busy() && mb_trace_header(h) &&
        (cmd==0xa5 || memcmp(h,"MBT2",4)==0)) {
        fpga_spi_xfer_write(FPGA_SPACE_LOCAL,MB_TRACE_ADDR+4u,&cmd,1);
        set_status("TRACE ARMED - TAB THEN PLAY MUSIC");
    } else set_status("BUSY OR TRACE FPGA REQUIRED");
    screen_refresh();
}
static void mb_trace_arm(int id) { (void)id; mb_trace_arm_mode(0xa5); }
static void mb_trace_arm_raw(int id) { (void)id; mb_trace_arm_mode(0xa6); }
static void mb_trace_arm_pub(int id) { (void)id; mb_trace_arm_mode(0xa7); }
static void mb_trace_freeze(int id)
{
    (void)id;
    uint8_t h[8], cmd=0x5a;
    if (mb_trace_header(h)) {
        fpga_spi_xfer_write(FPGA_SPACE_LOCAL,MB_TRACE_ADDR+4u,&cmd,1);
        set_status("TRACE FROZEN");
    } else set_status("TRACE FPGA REQUIRED");
    screen_refresh();
}
// EDU: Export development capture when supported; do not confuse trace data with functional waveform/PCM.
static void mb_trace_export(int id)
{
    (void)id;
    uint8_t h[8], cmd=0x5a, index[2], block[128];
    if (instrument_bank_busy() || disk_remount_pending() || !mb_trace_header(h)) {
        set_status("BUSY OR TRACE FPGA REQUIRED"); screen_refresh(); return;
    }
    // Export is explicitly requested after playback; freeze before reading.
    fpga_spi_xfer_write(FPGA_SPACE_LOCAL,MB_TRACE_ADDR+4u,&cmd,1);
    if (!mb_trace_header(h) || (h[4]&1u)) {
        set_status("TRACE FREEZE FAILED"); screen_refresh(); return;
    }
    unsigned count=(unsigned)h[5]|((unsigned)h[6]<<8);
    if (!count || count>1024u) {
        set_status("NO VALID TRACE RECORDS"); screen_refresh(); return;
    }
    fs_req_t req={.op=FSOP_TRACE_OPEN};
    if (disk_fs_request(&req)!=FR_OK) {
        set_status("TRACE FILE CREATE FAILED"); screen_refresh(); return;
    }
    char name[20];
    snprintf(name,sizeof(name),"%.19s",req.name);
    req.op=FSOP_TRACE_WRITE; req.buf=h; req.len=8;
    bool ok=disk_fs_request(&req)==FR_OK && req.out==8;
    for (unsigned i=0; ok && i<count;) {
        unsigned n=count-i;
        if(n>16u)n=16u;
        for (unsigned j=0;j<n;++j,++i) {
            index[0]=(uint8_t)i; index[1]=(uint8_t)(i>>8);
            fpga_spi_xfer_write(FPGA_SPACE_LOCAL,MB_TRACE_ADDR+8u,index,2);
            fpga_spi_xfer_read(FPGA_SPACE_LOCAL,MB_TRACE_ADDR+16u,block+8u*j,8);
        }
        req.op=FSOP_TRACE_WRITE; req.buf=block; req.len=n*8u;
        ok=disk_fs_request(&req)==FR_OK && req.out==req.len;
    }
    req.op=FSOP_TRACE_CLOSE;
    if (disk_fs_request(&req)!=FR_OK)ok=false;
    char status[40];
    snprintf(status,sizeof(status),ok?"SAVED %s":"PARTIAL %s",name);
    set_status(status);
    screen_refresh();
}
static void rt_diag_build(void)
{
    static const char *const labels[] = {
        "RAM 0->10", "HIDDEN CONFIRMED", "BRIDGE REQUESTS",
        "DOC HALT->RUN", "DEC LICK DELAYED"
    };
    if (instrument_bank_busy()) {
        mi_add(MI_INFO, "INSTRUMENT LOAD BUSY", "");
        return;
    }
    if (!rt_diag_supported()) {
        mi_add(MI_INFO, "TRANSPARENT A2 FPGA REQUIRED", "");
        return;
    }
    uint8_t cmd = 0xa5, data[28];
    fpga_spi_xfer_write(FPGA_SPACE_LOCAL, RT_DIAG_ADDR+4u, &cmd, 1);
    fpga_spi_xfer_read(FPGA_SPACE_LOCAL, RT_DIAG_ADDR, data, sizeof(data));
    if (memcmp(data, "RTD1", 4) != 0) {
        mi_add(MI_INFO, "DIAGNOSTIC READ FAILED", "");
        return;
    }
    mi_add(MI_INFO, "ENHANCED ACTIVE", (data[4]&2u) ? "YES" : "NO");
    mi_add(MI_INFO, "MCS IRQ MATCH", (data[4]&1u) ? "YES" : "NO");
    mi_add(MI_INFO, "COUNTER", "LEFT / RIGHT");
    for (unsigned i=0; i<5; ++i) {
        unsigned j=8u+2u*i;
        unsigned l=(unsigned)data[j] | ((unsigned)data[j+1]<<8);
        unsigned r=(unsigned)data[j+10] | ((unsigned)data[j+11]<<8);
        char value[24];
        snprintf(value, sizeof(value), "%u/%u", l, r);
        mi_add(MI_INFO, labels[i], value);
    }
    mi_add(MI_INFO, "16-BIT COUNTS WRAP AT 65536", "");
    menu_item_t *m=mi_add(MI_ACTION, "REFRESH SNAPSHOT", "");
    m->action=rt_diag_refresh;
    m=mi_add(MI_ACTION, "CLEAR ALL COUNTERS", "");
    m->action=rt_diag_clear;
    uint8_t h[8];
    if (mb_trace_header(h)) {
        char count[13];
        snprintf(count,sizeof(count),"%u/1024",(unsigned)h[5]|((unsigned)h[6]<<8));
        mi_add(MI_INFO,"TRACE RECORDS",count);
        mi_add(MI_INFO,"TRACE STATE",(h[4]&1u)?"ARMED":(h[4]&2u)?"FULL":(h[4]&8u)?"30S LIMIT":"FROZEN");
        mi_add(MI_INFO,"TRACE COLLISION",(h[4]&4u)?"YES":"NO");
        if (memcmp(h,"MBT2",4)==0) {
            unsigned mode=(h[4]>>5)&3u;
            mi_add(MI_INFO,"TRACE MODE",mode==1u?"RAW AY":mode==2u?"AY/PUB/ROUTE":"ARTICULATION");
        }
        m=mi_add(MI_ACTION,"ARM ARTICULATION TRACE",""); m->action=mb_trace_arm;
        if (memcmp(h,"MBT2",4)==0) {
            m=mi_add(MI_ACTION,"ARM RAW AY TRACE (BOTH MODES)",""); m->action=mb_trace_arm_raw;
            m=mi_add(MI_ACTION,"ARM AY/PUBLISH/ROUTE TRACE",""); m->action=mb_trace_arm_pub;
        }
        m=mi_add(MI_ACTION,"FREEZE TRACE",""); m->action=mb_trace_freeze;
        m=mi_add(MI_ACTION,"SAVE TRACE TO STORAGE",""); m->action=mb_trace_export;
    }
}
static const menu_screen_t SCR_RETRIGGER = { "NOTE RETRIGGER DIAG", rt_diag_build };
static void rt_diag_enter(int id)
{
    (void)id;
    screen_push(&SCR_RETRIGGER);
}
static void audio_build(void)
{
    menu_item_t *m = mi_add(MI_CHOICE, "BOOT AUDIO MODE",
                           audio_name(s_audio_draft));
    m->on_change = audio_change;
    m = mi_add(MI_ACTION, "SAVE + APPLY AUDIO (ENTER)", "");
    m->action = audio_save;
    mi_add(MI_INFO, "", "");
    mi_add(MI_INFO, "1. LEFT/RIGHT TO SELECT AUDIO MODE", "");
    mi_add(MI_INFO, "2. DOWN TO SAVE, THEN PRESS ENTER", "");
    mi_add(MI_INFO, "* = AN ACTION, NOT A SAVED MARK", "");
    mi_add(MI_INFO, "", "");
    mi_add(MI_INFO, "ORIGINAL: AY PSG AND SSI263 SPEECH", "");
    mi_add(MI_INFO, "ENHANCED: DOC MB AND SSI263 SPEECH", "");
    mi_add(MI_INFO, "NATIVE: SLOT 4 DOC (FUTURE)", "");
    mi_add(MI_INFO, "SHARED: MB + DOC (FUTURE)", "");
    mi_add(MI_INFO, "", "");
    mi_add(MI_INFO, "FLASH SAVED", audio_name(settings()->audio_mode));
    mi_add(MI_INFO, "BOOT CONFIG SOURCE",
           settings_loaded_from_flash() ? "FLASH" : "DEFAULTS");
    char audio_boot_early[13];
    char audio_boot_pre[13];
    audio_boot_status(audio_boot_early, &s_audio_boot_early);
    audio_boot_status(audio_boot_pre, &s_audio_boot_before_release);
    mi_add(MI_INFO, "BOOT EARLY SPI", audio_boot_early);
    mi_add(MI_INFO, "BOOT PRE-RESET", audio_boot_pre);
    uint8_t core = fpga_spi_reg_read(REG_AUDIO_MODE);
    if ((core & 0xFCu) == 0xA0u)
        mi_add(MI_INFO, "FPGA BOOT REQUEST", audio_name(core & 3u));
    else
        mi_add(MI_INFO, "FPGA AUDIOCFG", "UNAVAILABLE");
    uint8_t route = fpga_spi_reg_read(REG_AUDIO_ROUTE_A3);
    if ((route & 0xFCu) == 0xD0u) {
        mi_add(MI_INFO, "FPGA ACTIVE AUDIO", audio_name(route & 3u));
        if (core != (uint8_t)(0xA0u | (route & 3u)))
            mi_add(MI_INFO, "FPGA ROUTING", "FPGA MISMATCH");
        else if ((route & 3u) != settings()->audio_mode)
            mi_add(MI_INFO, "FPGA ROUTING", "SAVED != ACTIVE");
        else
            mi_add(MI_INFO, "FPGA ROUTING", "A3 VERIFIED");
    } else {
        mi_add(MI_INFO, "FPGA ACTIVE AUDIO", "NO A3 CORE");
        mi_add(MI_INFO, "REFLASH FPGA .BIN FOR AUDIO ROUTE", "");
    }
    mi_add(MI_INFO, "AFTER SAVE: MODE APPLIES IMMEDIATELY", "");
    m = mi_add(MI_SUBMENU, "INSTRUMENT TYPE + FILE", "");
    m->action = instrument_enter;
    m = mi_add(MI_ACTION, "NOTE RETRIGGER DIAGNOSTICS", "");
    m->action = rt_diag_enter;
    mi_add(MI_INFO, "STOP MUSIC BEFORE CHANGING INSTRUMENT", "");
}
static const menu_screen_t SCR_AUDIO = { "AUDIO CONFIG", audio_build };
static void audio_enter(int id)
{
    (void)id;
    s_audio_draft = settings()->audio_mode;
    screen_push(&SCR_AUDIO);
}

/* ======================= SCREEN: DIRECT MCU MOD PLAYER ===================== */
// HxCMOD renders standard ProTracker .MOD to stereo signed PCM in the BL616;
// the FPGA only clocks HDMI. No DOC register programming or tracker mailbox.
static const char *const k_mod_exts[] = {"mod",NULL};
static void mod_library_open_mode(bool start_at_file)
{
    s_pick_inst = false;
    s_pick_fw = false;
    s_pick_fpga = false;
    s_pick_mod = true;
    s_pick_juke_start = start_at_file;
    s_pick_target = NULL;
    s_pick_exts = k_mod_exts;
    s_pick_eject_bit = 0;
    s_pick_path[0] = '\0';
    s_pick_page=0;
    picker_load();
    screen_push(&SCR_PICKER);
}
static void mod_library_open(int id)
{
    (void)id;
    mod_library_open_mode(false);
}
static void mod_library_start_at_file(int id)
{
    (void)id;
    mod_library_open_mode(true);
}
static void mod_library_stop(int id)
{
    (void)id;
    mod_audio_request_stop();
    set_status("STOP DIRECT HDMI PCM REQUESTED");
}
static void mod_library_juke_folder(int id)
{
    (void)id;
    mod_audio_jukebox_from_last(false);
    set_status("JUKEBOX LAST FOLDER: SCANNING");
}
static void mod_library_juke_tree(int id)
{
    (void)id;
    mod_audio_jukebox_from_last(true);
    set_status("JUKEBOX LAST TREE: SCANNING");
}
static void mod_library_resume(int id)
{
    (void)id;
    set_status(mod_audio_jukebox_resume() ?
        "RESUME JUKEBOX TRACK REQUESTED" :
        "NO STOPPED JUKEBOX TO RESUME");
}
static void mod_library_next(int id)
{
    (void)id;
    set_status(mod_audio_next()?"NEXT MOD REQUESTED":"NO JUKEBOX PLAYLIST");
}
static void mod_library_previous(int id)
{
    (void)id;
    set_status(mod_audio_previous()?"PREVIOUS MOD REQUESTED":"NO JUKEBOX PLAYLIST");
}
static void mod_library_once(int id)
{
    (void)id;
    mod_audio_set_play_once(!mod_audio_play_once());
    set_status(mod_audio_play_once()?"SINGLE MOD: PLAY ONCE":
                                     "SINGLE MOD: REPEAT");
}
static void mod_library_gain_change(int id,int dir)
{
    (void)id;
    int gain=(int)mod_gain_get_db()+dir;
    if(gain<0)gain=0;
    if(gain>(int)MOD_GAIN_MAX_DB)gain=(int)MOD_GAIN_MAX_DB;
    mod_gain_set_db((unsigned)gain);
    screen_refresh();
}
// EDU: Build the MOD control UI from actual now-playing, catalog and gain state.
static void mod_library_build(void)
{
    const char *status="IDLE";
    switch(mod_audio_status()) {
    case MOD_PCM_SELECTED: status="SELECTED";break;
    case MOD_PCM_LOADING: status="LOADING";break;
    case MOD_PCM_PLAYING: status="PLAYING";break;
    case MOD_PCM_STOPPED: status="STOPPED";break;
    case MOD_PCM_ERROR: status="ERROR";break;
    default:break;
    }
    mi_add(MI_INFO,"MCU HxCMOD -> HDMI STEREO", "");
    mi_add(MI_INFO,"INDEPENDENT OF ENSONIQ DOC", "");
    mi_add(MI_INFO,"44100 HZ, 16-BIT STEREO", "");
    mi_add(MI_INFO,"MOD PLAYBACK",status);
    {
        char value[12];
        snprintf(value,sizeof value,"+%u DB",mod_gain_get_db());
        menu_item_t *gain_item=mi_add(MI_CHOICE,"PCM GAIN - LEFT/RIGHT",value);
        gain_item->on_change=mod_library_gain_change;
        mi_add(MI_INFO,"PCM PEAK LIMIT","-2 DBFS");
    }
    /* Fixed number of NOW PLAYING rows: live updates cannot shift menu
     * action indices while the user is navigating with the gamepad. */
    {
        mod_now_playing_t now={0};
        char position[MENU_VALUE_LEN + 1],first[MENU_LABEL_LEN + 1],second[MENU_LABEL_LEN + 1];
        const char *name="";
        if(mod_now_playing_snapshot(&now) && now.active) {
            const char *slash=strrchr(now.path,'/');
            name=slash?slash+1:now.path;
            if(now.total)
                snprintf(position,sizeof position,"%u/%u",now.track,now.total);
            else
                snprintf(position,sizeof position,"SINGLE");
        }else{
            snprintf(position,sizeof position,"NONE");
        }
        snprintf(first,sizeof first,"%.*s",MENU_LABEL_LEN,name);
        snprintf(second,sizeof second,"%.*s",MENU_LABEL_LEN,
                 strlen(name)>MENU_LABEL_LEN ? name+MENU_LABEL_LEN : "");
        mi_add(MI_INFO,"NOW PLAYING",position);
        mi_add(MI_INFO,first,"");
        mi_add(MI_INFO,second,"");
    }
    {
        char value[12];
        snprintf(value,sizeof value,"%u",mod_audio_jukebox_count());
        mi_add(MI_INFO,"JUKEBOX TRACKS",value);
        const unsigned last=mod_audio_jukebox_last_track();
        if(last && mod_audio_jukebox_count())
            snprintf(value,sizeof value,"%u/%u",last,mod_audio_jukebox_count());
        else
            snprintf(value,sizeof value,"NONE");
        mi_add(MI_INFO,"LAST JUKE TRACK",value);
        const char *scan="IDLE";
        switch(mod_audio_jukebox_scan_state()) {
        case MOD_JUKE_QUEUED: scan="QUEUED";break;
        case MOD_JUKE_SCANNING: scan="SCANNING";break;
        case MOD_JUKE_READY: scan="READY";break;
        case MOD_JUKE_EMPTY: scan="NO MODS";break;
        case MOD_JUKE_START_MISSING: scan="START MISSING";break;
        case MOD_JUKE_SCAN_ERROR: scan="READ/HEAP ERROR";break;
        default:break;
        }
        mi_add(MI_INFO,"JUKEBOX SCAN",scan);
    }
    menu_item_t *m=mi_add(MI_SUBMENU,"BROWSE .MOD FILES","");
    m->action=mod_library_open;
    m=mi_add(MI_SUBMENU,"JUKEBOX START AT .MOD","");
    m->action=mod_library_start_at_file;
    m=mi_add(MI_ACTION,"RESUME LAST JUKEBOX TRACK","");
    m->action=mod_library_resume;
    m=mi_add(MI_ACTION,"JUKEBOX LAST FOLDER","");
    m->action=mod_library_juke_folder;
    m=mi_add(MI_ACTION,"JUKEBOX LAST FOLDER+SUBDIRS","");
    m->action=mod_library_juke_tree;
    m=mi_add(MI_ACTION,"NEXT MOD","");
    m->action=mod_library_next;
    m=mi_add(MI_ACTION,"PREVIOUS MOD","");
    m->action=mod_library_previous;
    m=mi_add(MI_ACTION,"SINGLE MOD PLAY ONCE",mod_audio_play_once()?"ON":"OFF");
    m->action=mod_library_once;
    m=mi_add(MI_ACTION,"STOP PLAYBACK","");
    m->action=mod_library_stop;
    mi_add(MI_INFO,"", "");
    mi_add(MI_INFO,"NATIVE IIGS DOC PRESERVED", "");
    mi_add(MI_INFO,"MOCKINGBOARD+SSI PRESERVED", "");
}
static const menu_screen_t SCR_MOD_LIBRARY={"MCU MOD PLAYER",mod_library_build};

/* ====================== SCREEN: SLOT 3 MEDIA MAILBOX ====================== */
static void media_probe_action(int id)
{
    (void)id;
    media_mailbox_request_probe();
    set_status("M1 STATUS SENT TO CONSOLE LOG");
}
static void media_selftest_action(int id)
{
    (void)id;
    media_mailbox_request_selftest();
    set_status("M1 LOOPBACK SENT TO CONSOLE LOG");
}
static void media_mailbox_build(void)
{
    media_mailbox_info_t st;
    char val[24];
    media_mailbox_get_info(&st);
    mi_add(MI_INFO,"ROMLESS SLOT3 $C0B0-$C0BF","");
    mi_add(MI_INFO,"IIE + IIGS, NO SLOT ROM","");
    mi_add(MI_INFO,"SPI XFER7, PCM REMAINS XFER6","");
    mi_add(MI_INFO,"M1 PROTOCOL",st.online?"ONLINE V1":"NOT DETECTED");
    snprintf(val,sizeof(val),"%u / %u",
             (unsigned)st.apple_reads,(unsigned)st.apple_writes);
    mi_add(MI_INFO,"APPLE READS / WRITES",val);
    snprintf(val,sizeof(val),"%u / %u",
             (unsigned)st.queued,(unsigned)st.free_bytes);
    mi_add(MI_INFO,"FIFO QUEUED / FREE",val);
    snprintf(val,sizeof(val),"%02X / %02X / %02X",
             (unsigned)st.sequence,(unsigned)st.acknowledged,
             (unsigned)st.result);
    mi_add(MI_INFO,"SEQ / ACK / RESULT",val);
    snprintf(val,sizeof(val),"%lu XOR %02X",
             (unsigned long)st.received,(unsigned)st.xor8);
    mi_add(MI_INFO,"DIAG TRANSFER",val);
    menu_item_t *m=mi_add(MI_ACTION,"DUMP M1 STATUS TO CONSOLE","");
    m->action=media_probe_action;
    m=mi_add(MI_ACTION,"RUN MCU/FPGA FIFO LOOPBACK","");
    m->action=media_selftest_action;
}
static const menu_screen_t SCR_MEDIA_MAILBOX = {
    "SLOT 3 MEDIA MAILBOX",media_mailbox_build
};

/* ======================= SCREEN: ROOT ===================================== */
static void root_enter(int id)
{
    switch (id) {
    case 0: slots_enter();      break;
    case 1: audio_enter(id);               break;
    case 2: screen_push(&SCR_DISKS);      break;
    case 3: screen_push(&SCR_STORAGE);    break;
    case 4: screen_push(&SCR_NETWORK);    break;
    case 5: screen_push(&SCR_USB);        break;
    case 6: screen_push(&SCR_UPDATE_HUB); break;
    case 7: screen_push(&SCR_MOD_LIBRARY); break;
    case 8: screen_push(&SCR_MEDIA_MAILBOX); break;
    }
}

static void root_restart_mcu(int id)
{
    (void)id;
    fpga_screen_clear();
    put_row(0,  "              RESTART MCU               ", true);
    put_row(8,  "            RESTARTING...               ", false);
    fpga_spi_reg_write(REG_TEXT_MODE, 1);
    fpga_spi_reg_write(REG_VIDEO_ENABLE, 1);
    /* Restore the verified M641 menu behavior. A warm Apple /RESET does
     * NOT repeat the IIe power-on Disk II autoboot (it drops into BASIC).
     * Never rearm the A3 FPGA during an ordinary MCU application restart.
     * Apply changed audio personalities only on full FPGA power-on. */
    fwupdate_request_restart();   /* disk thread quiesces USB and jumps */
}

static void root_reset_defaults(int id)
{
    (void)id;
    settings_reset_defaults();
    save_settings_status();
    screen_refresh();
}

static void root_build(void)
{
    static const char *const entries[] = {
        "SLOT ASSIGNMENTS", "AUDIO CONFIG", "DISK IMAGES", "STORAGE",
        "NETWORK", "USB DEVICES", "FIRMWARE UPDATE",
        "MCU MOD PLAYER", "MEDIA MAILBOX"
    };
    for (int i = 0; i < (int)(sizeof(entries)/sizeof(entries[0])); i++) {
        menu_item_t *m = mi_add(MI_SUBMENU, entries[i], "");
        m->action = root_enter;
        m->id = i;
    }
    mi_add(MI_INFO, "", "");
    menu_item_t *m = mi_add(MI_ACTION, "RESTART MCU", "");
    m->action = root_restart_mcu;
    m = mi_add(MI_ACTION, "RESET SETTINGS TO DEFAULTS", "");
    m->action = root_reset_defaults;
    mi_add(MI_INFO, "", "");
    mi_add(MI_INFO, "SETTINGS",
           settings_loaded_from_flash() ? "FLASH" : "DEFAULTS");
    {
        char dbg[41];
        settings_debug_line(dbg, sizeof(dbg));
        mi_add(MI_INFO, dbg, "");
    }
    {
        char b[MENU_LABEL_LEN + 1];
        snprintf(b, sizeof(b), "MCU  %s %s", __DATE__, __TIME__);
        mi_add(MI_INFO, b, "");
        char ver[24];
        if (fpga_core_version(ver, sizeof(ver)))
            snprintf(b, sizeof(b), "CORE %s", ver);
        else
            snprintf(b, sizeof(b), "CORE (NO VERSION REG)");
        mi_add(MI_INFO, b, "");
    }
}

static const menu_screen_t SCR_ROOT = { "MAIN MENU", root_build };

/* ---- view switching ------------------------------------------------------ */
static void enter_view(view_t v)
{
    s_view = v;
    if (v != VIEW_APPLE)
        s_last_mcu_input_us = (uint32_t)bflb_mtimer_get_time_us();
    switch (v) {
    case VIEW_APPLE:
        osd_console_set_lockout(false);
        osd_console_hide();
        break;
    case VIEW_CONSOLE:
        s_mcu_view = VIEW_CONSOLE;
        osd_console_set_lockout(false);
        osd_console_show();
        break;
    case VIEW_MENU:
        s_mcu_view = VIEW_MENU;
        /* All MCU-owned screens use the proven packed 80-column renderer.
         * Native Apple video remains independent of the OSD takeover. */
        osd_console_set_lockout(true);
        fpga_screen_set_columns(MENU_COLS);
        fpga_spi_reg_write(REG_COL80, 1);
        screen_refresh();
        paint();
        break;
    }
}

bool menu_mcu_view_active(void)
{
    return s_view != VIEW_APPLE;
}

/* ---- input: edges + hold repeat ------------------------------------------ */
#define REPEAT_DELAY_US  400000u
#define REPEAT_RATE_US   120000u

static uint16_t s_prev_buttons;
static uint16_t s_held_dir;            /* dpad button currently repeating */
static uint32_t s_next_repeat_us;

static void handle_button(uint16_t btn)
{
    /* global: SELECT toggles Apple II <-> MCU */
    if (btn == XINPUT_BACK) {
        if (s_view == VIEW_APPLE)
            enter_view(s_mcu_view);
        else
            enter_view(VIEW_APPLE);
        return;
    }
    if (s_view == VIEW_APPLE)
        return;                        /* pad belongs to the Apple II side */

    /* MCU view: "Y" (label) switches console <-> menu */
    if (btn == BTN_VIEW) {
        enter_view(s_view == VIEW_MENU ? VIEW_CONSOLE : VIEW_MENU);
        return;
    }
    if (s_view != VIEW_MENU)
        return;                        /* console view: only Y/SELECT act */

    menu_item_t *m = s_nitems ? &s_items[s_cursor[s_depth]] : NULL;
    bool chg = m && (m->type == MI_CHOICE || m->type == MI_TOGGLE) &&
               m->on_change;

    switch (btn) {
    case XINPUT_DPAD_UP:    move_cursor(-1); break;
    case XINPUT_DPAD_DOWN:  move_cursor(1);  break;
    case XINPUT_DPAD_LEFT:  if (chg) m->on_change(m->id, -1);  break;
    case XINPUT_DPAD_RIGHT: if (chg) m->on_change(m->id, 1);   break;
    case BTN_BIGDOWN:       if (chg) m->on_change(m->id, -16); break;
    case BTN_BIGUP:         if (chg) m->on_change(m->id, 16);  break;
    case BTN_OK:
        // Avoid a second menu action (including restart/remount/audio
        // changes) during an instrument transaction. Navigation still works.
        if (instrument_bank_busy()) {
            set_status(instrument_bank_status());
            break;
        }
        if (!m)
            break;
        if (chg)
            m->on_change(m->id, 1);
        else if ((m->type == MI_ACTION || m->type == MI_SUBMENU) && m->action)
            m->action(m->id);
        break;
    case BTN_BACK:
        if (s_stack[s_depth]->on_back && s_stack[s_depth]->on_back())
            break;                     /* the screen kept itself open */
        if (s_stack[s_depth] == &SCR_PICKER && s_pick_path[0]) {
            picker_choose(-3);         /* in a subdirectory: go up first */
        } else if (s_depth > 0) {
            screen_pop();
        } else {
            enter_view(VIEW_APPLE);
        }
        break;
    default:
        return;                        /* nothing menu-relevant changed */
    }
    paint();
}

/* Remote input (telnetd): one-tick button pulses OR'd into the next
 * menu_input() call, so remote keys ride the same edge detection as the
 * pad. Safe from any thread (single word, consumed once). */
static volatile uint16_t s_inject;
static volatile bool     s_req_menu_view;

void menu_inject(uint16_t buttons)
{
    s_inject |= buttons;
}

void menu_request_menu_view(void)
{
    s_req_menu_view = true;
}

void menu_request_update_success(void)
{
    s_fw_boot_success = true;
    s_fw_success_pending = true;
}

void menu_request_fpga_update_result(bool success)
{
    s_fpga_boot_result=success?1:-1;
    s_fpga_result_pending=true;
}

void menu_input(uint16_t buttons)
{
    if (s_fpga_installing && fpgaupdate_state()==FPU_ERROR) {
        s_fpga_installing=false;
        s_fw_installing=false;
        screen_refresh();
        set_status(fpgaupdate_message());
        paint();
    }
    if (s_fw_installing)
        return;   /* install page owns the screen until the MCU stops */

    // Bounded instrument work in the existing 50Hz menu tick; no new task.
    instrument_bank_poll();
    if (s_view == VIEW_MENU && (s_stack[s_depth] == &SCR_AUDIO ||
                                s_stack[s_depth] == &SCR_INSTRUMENT)) {
        static char last_inst_status[MENU_COLS + 1];
        const char *now = instrument_bank_status();
        if (strcmp(last_inst_status, now)) {
            snprintf(last_inst_status, sizeof(last_inst_status), "%s", now);
            set_status(now);
            if (s_stack[s_depth] == &SCR_INSTRUMENT) screen_refresh();
            paint();
        }
    }

    /* J2R10: run OSD refresh only from menu/HID service, never from
     * audio/SSI/network logging producers. Buffered logs remain available. */
    osd_console_service();

    uint16_t inj = s_inject;
    s_inject = 0;
    buttons |= inj;

    /* The FPGA may retain the old install screen across an MCU jump.
     * Restore both the logical view and the actual HDMI owner together,
     * on the first normal menu tick, after all startup tasks are created. */
    if (s_fw_success_pending) {
        s_fw_success_pending = false;
        screen_push(&SCR_UPDATE_HUB);
        screen_push(&SCR_FWUPDATE);
        enter_view(VIEW_MENU);
        set_status("UPDATE SUCCESSFUL - TAB: APPLE VIDEO  Y: CONSOLE");
        paint();
    }

    if (s_fpga_result_pending) {
        s_fpga_result_pending=false;
        screen_push(&SCR_UPDATE_HUB);
        screen_push(&SCR_FPGAUPDATE);
        enter_view(VIEW_MENU);
        set_status(s_fpga_boot_result>0 ? "FPGA UPDATE SUCCESSFUL - TAB: APPLE VIDEO  Y: CONSOLE" :
                                         "FPGA UPDATE ABORTED BEFORE ERASE - ORIGINAL CORE RELOADED");
        paint();
    }

    if (s_req_menu_view) {
        s_req_menu_view = false;
        if (s_view != VIEW_MENU)
            enter_view(VIEW_MENU);
    }

    uint16_t pressed = buttons & (uint16_t)~s_prev_buttons;
    s_prev_buttons = buttons;

    /* Auto-return to Apple video after 180 s idle. The startup console can
     * appear with s_view == VIEW_APPLE after a failed USB mount, so it has a
     * separate log-idle timer. Firmware/FPGA installation is exempt because
     * the s_fw_installing guard above returns before we reach this code. */
    uint32_t now_us = (uint32_t)bflb_mtimer_get_time_us();
    if (s_view == VIEW_APPLE) {
        osd_console_hide_if_idle(MCU_SCREEN_TIMEOUT_US);
    } else if (buttons != 0u) {
        s_last_mcu_input_us = now_us;
    } else if ((uint32_t)(now_us - s_last_mcu_input_us) >= MCU_SCREEN_TIMEOUT_US) {
        enter_view(VIEW_APPLE);
        s_held_dir = 0;
    }

    /* one event per rising edge, in a stable priority order */
    static const uint16_t order[] = {
        XINPUT_BACK, BTN_VIEW, BTN_BACK, BTN_OK, BTN_BIGDOWN, BTN_BIGUP,
        XINPUT_DPAD_UP, XINPUT_DPAD_DOWN, XINPUT_DPAD_LEFT, XINPUT_DPAD_RIGHT,
    };
    for (unsigned i = 0; i < sizeof(order) / sizeof(order[0]); i++) {
        if (pressed & order[i]) {
            handle_button(order[i]);
            if (order[i] & (XINPUT_DPAD_UP | XINPUT_DPAD_DOWN |
                            XINPUT_DPAD_LEFT | XINPUT_DPAD_RIGHT)) {
                s_held_dir = order[i];
                s_next_repeat_us =
                    (uint32_t)bflb_mtimer_get_time_us() + REPEAT_DELAY_US;
            }
        }
    }

    /* firmware update progress: keep the update screen live */
    if (s_view == VIEW_MENU && s_stack[s_depth] == &SCR_FPGAUPDATE &&
        fpgaupdate_dirty() && !s_fw_installing) {
        screen_refresh();
        paint();
    }
    if (s_view == VIEW_MENU && s_stack[s_depth] == &SCR_FWUPDATE &&
        fwupdate_dirty()) {
        screen_refresh();
        paint();
    }

    /* a requested rescan finished: refresh the visible screen */
    if (s_wait_remount && !disk_remount_pending()) {
        s_wait_remount = false;
        if (s_view == VIEW_MENU) {
            set_status(" REMOUNT COMPLETE");
            screen_refresh();
            paint();
        }
    }

    /* MOD playback runs in its own task. The visible count/status values
     * are snapshots, so re-render when the background scan publishes an
     * event rather than requiring ESC and re-enter to get the new count.
     * Only the MOD screen is repainted (never the file picker). */
    if (s_view == VIEW_MENU && s_stack[s_depth] == &SCR_MOD_LIBRARY) {
        static uint32_t last_juke_generation = 0xffffffffu;
        static uint32_t last_play_generation = 0xffffffffu;
        const uint32_t generation=mod_audio_jukebox_generation();
        const uint32_t playing_generation=mod_now_playing_generation();
        if(generation!=last_juke_generation ||
           playing_generation!=last_play_generation) {
            const bool scan_changed = generation!=last_juke_generation;
            last_juke_generation=generation;
            last_play_generation=playing_generation;
            if(scan_changed) switch(mod_audio_jukebox_scan_state()) {
            case MOD_JUKE_QUEUED:
                set_status("JUKEBOX SCAN QUEUED");break;
            case MOD_JUKE_SCANNING:
                set_status("JUKEBOX SCANNING...");break;
            case MOD_JUKE_READY:
                set_status("JUKEBOX SCAN COMPLETE");break;
            case MOD_JUKE_EMPTY:
                set_status("JUKEBOX SCAN: NO MODS");break;
            case MOD_JUKE_START_MISSING:
                set_status("START FILE NOT FOUND IN FOLDER");break;
            case MOD_JUKE_SCAN_ERROR:
                set_status("JUKEBOX SCAN FAILED: CHECK CONSOLE LOG");break;
            default: break;
            }
            screen_refresh();
            paint();
        }
    }

    /* hold-repeat for the d-pad while in the menu view */
    if (s_view == VIEW_MENU && s_held_dir && (buttons & s_held_dir)) {
        uint32_t now = (uint32_t)bflb_mtimer_get_time_us();
        if ((int32_t)(now - s_next_repeat_us) >= 0) {
            handle_button(s_held_dir);
            s_next_repeat_us = now + REPEAT_RATE_US;
        }
    } else if (!(buttons & s_held_dir)) {
        s_held_dir = 0;
    }
}

void menu_init(void)
{
    s_depth = 0;
    s_stack[0]  = &SCR_ROOT;
    s_cursor[0] = 0;
    s_scroll[0] = 0;
    s_nitems = 0;
    SCR_ROOT.build();
}
