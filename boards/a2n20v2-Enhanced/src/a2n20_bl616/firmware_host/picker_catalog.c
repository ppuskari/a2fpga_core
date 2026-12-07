/* M8 A2R2 console picker. Preserve exact names and folder-first sorting.
 * The old 512 x 81-byte array occupied 41,472 bytes for all filenames,
 * regardless of actual length. A 24 KiB byte arena + 1 KiB packed indexes
 * holds 512 ordinary filenames with no per-entry heap overhead.
 * The high bit is the directory flag; the low 15 bits index the arena.
 * Sort indexes only; names stay stable. Copy out only the requested page.
 * EDU: this is a bounded SRAM representation, not compression or an SD
 * rescan. A long-name folder that exceeds the aggregate budget is an
 * explicit error (no silently partial listing).
 */
#include "picker_catalog.h"
#include <stdlib.h>
#include <string.h>

_Static_assert(PICKER_NAME_BYTES <= PICKER_DIR_BIT, "offset must fit");
_Static_assert(sizeof(uint16_t)==2, "packed index must be two bytes");
static char s_names[PICKER_NAME_BYTES];
static uint16_t s_index[DISK_LIST_MAX];
static uint16_t s_used, s_count;

void picker_catalog_reset(void)
{
    s_used=0;
    s_count=0;
}
unsigned picker_catalog_count(void) { return s_count; }
unsigned picker_catalog_used(void) { return s_used; }

int picker_catalog_append(const char *name, bool is_dir)
{
    size_t n=strlen(name)+1u;
    if(n>DISK_LIST_NAME_CAP || n<2u) return DISK_LIST_ERR_NAME;
    if(s_count>=DISK_LIST_MAX) return DISK_LIST_ERR_COUNT;
    if(n>PICKER_NAME_BYTES-s_used) return DISK_LIST_ERR_BYTES;
    memcpy(s_names+s_used,name,n);
    s_index[s_count++]=(uint16_t)(s_used | (is_dir?PICKER_DIR_BIT:0u));
    s_used+=(uint16_t)n;
    return 0;
}
static int compare_names(const char *a,const char *b)
{
    /* Preserve M8 A2R1's existing comparator exactly. */
    while(*a && *b) {
        int ca=*a | 0x20, cb=*b | 0x20;
        if(ca!=cb) return ca-cb;
        ++a; ++b;
    }
    return (*a & 0xff)-(*b & 0xff);
}
static int compare_index(const void *lhs,const void *rhs)
{
    uint16_t a=*(const uint16_t *)lhs,b=*(const uint16_t *)rhs;
    if((a^b)&PICKER_DIR_BIT) return (a&PICKER_DIR_BIT)?-1:1;
    return compare_names(s_names+(a&PICKER_OFFSET_MASK),
                         s_names+(b&PICKER_OFFSET_MASK));
}
void picker_catalog_sort(void)
{
    if(s_count>1u) qsort(s_index,s_count,sizeof(s_index[0]),compare_index);
}
int picker_catalog_page(disk_list_ent_t *out,int max,int offset)
{
    if(!out || offset<0 || max<0 || (unsigned)offset>s_count) return 0;
    int avail=(int)s_count-offset;
    int n=avail<max?avail:max;
    for(int i=0;i<n;++i) {
        uint16_t v=s_index[offset+i];
        const char *name=s_names+(v&PICKER_OFFSET_MASK);
        memset(&out[i],0,sizeof(out[i]));
        memcpy(out[i].name,name,strlen(name)+1u);
        out[i].is_dir=(v&PICKER_DIR_BIT)!=0;
    }
    return n;
}
