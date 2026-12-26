"""Run with python3. Host tests for both variants of the real settings.c."""
from pathlib import Path
import subprocess
import tempfile

board = Path(__file__).resolve().parents[1]
src = board / "src/a2n20_bl616"
test = r'''
#include <assert.h>
#include "settings.h"
#include "gs_gateway.h"
static unsigned cap=0xb1;
uint8_t fpga_spi_reg_read(uint8_t reg) { assert(reg==0x77); return cap; }
int main(void) {
    char out[16];
    const char *good[]={"10.1.1.1","172.16.0.1","172.31.4.5","192.168.255.254"};
    const char *bad[]={"","0.0.0.0","192.168.1.256","10.01.1.1","10.1.1","10.0.0.1x",
        "10.1.1.1.1","172.32.1.1","172.15.1.1","192.169.1.1","1.2.3.4","10.2.3.4\n10.2.3.5"};
    for(unsigned i=0;i<sizeof good/sizeof *good;++i) {
        assert(gs_parse_gateway(good[i],strlen(good[i]),out));
        assert(!strcmp(good[i],out));
    }
    assert(gs_parse_gateway("192.168.255.254\r\n",17,out));
    assert(!strcmp(out,"192.168.255.254"));
    for(unsigned i=0;i<sizeof bad/sizeof *bad;++i)
        assert(!gs_parse_gateway(bad[i],strlen(bad[i]),out));
    assert(!gs_parse_gateway("10.1.1.1\0X",10,out));
    settings_reset_defaults();
    assert(settings_slot_wire(4)==0x22);
    assert(settings_slot_wire(3)==0xf8);
    uint8_t old[8]={0,0xf8,0x33,0x77,0x25,0x44,0x66,0};
    uint8_t live[8]={0,0xf5,0xf8,0,0x22,0x44,0x66,0};
    assert(settings_slot_map_valid(live,AUDIO_SHARED,true));
    settings_slot_set_map(old);
#ifdef A2FPGA_GS_PROFILE
    assert(!settings_slot_map_valid(old,AUDIO_MB_ENHANCED,false));
    assert(!settings_slot_wire(2) && !settings_slot_wire(3));
    assert(!settings_slot_resolve(0xff,2));
#else
    assert(settings_slot_map_valid(old,AUDIO_MB_ENHANCED,false));
    assert(settings_slot_wire(2)==0x33 && settings_slot_wire(3)==0x77);
#endif
    assert(settings_slot_wire(4)==0x25);
    assert(!memcmp(settings()->split_cards,old,8));
    settings_slot_set_map(live);
    for(int i=0;i<8;++i) assert(settings_slot_wire(i)==live[i]);
    cap=0;
    assert(settings_slot_wire(4)==2);
    return 0;
}
'''
with tempfile.TemporaryDirectory() as d:
    work = Path(d)
    (work / "bflb_flash.h").write_text('''#include <stdint.h>
uint32_t bflb_flash_get_size(void);
int bflb_flash_read(uint32_t,void *,uint32_t);
int bflb_flash_write(uint32_t,void *,uint32_t);
int bflb_flash_erase(uint32_t,uint32_t);
''')
    (work / "test.c").write_text(test)
    for flags in ([], ["-DA2FPGA_GS_PROFILE"]):
        subprocess.run(["cc", "-std=c11", "-O2", "-ffunction-sections", "-Wl,--gc-sections",
                        "-Wall", "-Wextra", "-Werror", "-I.", "-I"+str(src/"firmware_host"),
                        "-I"+str(src/"firmware"), *flags, "test.c", src/"firmware_host/settings.c",
                        "-o", "test"], cwd=d, check=True)
        subprocess.run(["./test"], cwd=d, check=True)
        print("PASS", "GS1" if flags else "Universal", "gateway parsing, slot mapping and saved-state preservation")
