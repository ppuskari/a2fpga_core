# Apply to GSplus 1.38 source tree (private ROM and disk stay outside git).
from pathlib import Path
import sys
p=Path(sys.argv[1])/"gsplus/src/moremem.c"
s=p.read_text()
helper=r'''/* A2FPGA raster trace: raw 16.16 slow-cycle timestamps. */
static void raster_trace(char op, word32 loc, word32 val, dword64 tick)
{
    static FILE *fp;
    static int initialized;
    static char buffer[65536];
    unsigned reg = loc & 0xfff;
    if (reg != 0x022 && reg != 0x023 && reg != 0x029 &&
        reg != 0x02e && reg != 0x02f && reg != 0x034 &&
        reg != 0x035 && reg != 0x036) return;
    if (!initialized) {
        const char *path = getenv("A2_RASTER_TRACE");
        initialized = 1;
        if (path && *path) {
            fp = fopen(path, "w");
            if (!fp) perror(path);
            else {
                setvbuf(fp, buffer, _IOLBF, sizeof(buffer));
                fputs("tick,vbl_tick,op,address,value\n", fp);
            }
        }
    }
    if (fp) fprintf(fp, "%llu,%llu,%c,%06x,%02x\n",
        (unsigned long long)tick, (unsigned long long)g_last_vbl_dfcyc,
        op, (unsigned)loc, (unsigned)(val & 255));
}

'''
def replace(s,a,b):
    if s.count(a)!=1: raise ValueError("Unexpected source: "+a)
    return s.replace(a,b,1)
if "static void raster_trace(" in s: raise SystemExit("Already instrumented")
mark="word32\nio_read(word32 loc, dword64 *cyc_ptr)"
s=replace(s,mark,helper+mark)
s=replace(s,"return read_vid_counters(loc, dfcyc);","val = read_vid_counters(loc, dfcyc);\n\t\t\traster_trace('R', loc, val, dfcyc);\n\t\t\treturn val;")
s=replace(s,"val = val & 0xff;\n\tswitch((loc >> 8) & 0xf)","val = val & 0xff;\n\traster_trace('W', loc, val, dfcyc);\n\tswitch((loc >> 8) & 0xf)")
p.write_text(s)
