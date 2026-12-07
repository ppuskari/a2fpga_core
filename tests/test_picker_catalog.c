/* Native C regression for the actual packed catalog implementation.
 * cc -std=c11 -Wall -Wextra -Werror -I <firmware_host> test_picker_catalog.c <firmware_host>/picker_catalog.c -o test_picker
 */
#include "picker_catalog.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

int main(void)
{
    disk_list_ent_t page[48];
    char name[DISK_LIST_NAME_CAP];
    picker_catalog_reset();
    /* 499 files plus one folder, reverse order, exercise real 48-entry pages. */
    for(int i=498;i>=0;--i) {
        snprintf(name,sizeof name,"track%03d.mod",i);
        assert(picker_catalog_append(name,false)==0);
    }
    assert(picker_catalog_append("ZZ_FOLDER",true)==0);
    assert(picker_catalog_count()==500);
    assert(picker_catalog_used()==499u*13u+10u);
    picker_catalog_sort();
    assert(picker_catalog_page(page,48,0)==48);
    assert(page[0].is_dir&&!strcmp(page[0].name,"ZZ_FOLDER"));
    assert(!page[1].is_dir&&!strcmp(page[1].name,"track000.mod"));
    for(int offset=1;offset<500;offset+=48) {
        int n=picker_catalog_page(page,48,offset);
        assert(n==(500-offset<48?500-offset:48));
        for(int i=0;i<n;i++) {
            snprintf(name,sizeof name,"track%03d.mod",offset+i-1);
            assert(!page[i].is_dir&&!strcmp(page[i].name,name));
        }
    }
    assert(picker_catalog_page(page,48,500)==0);
    assert(picker_catalog_page(page,48,-1)==0);
    assert(picker_catalog_page(page,48,501)==0);
    /* Full index capacity, no false success on the 513th. */
    picker_catalog_reset();
    for(int i=0;i<512;i++) assert(picker_catalog_append("x.mod",false)==0);
    assert(picker_catalog_append("y.mod",false)==DISK_LIST_ERR_COUNT);
    /* Test byte exhaustion before count cap; exact existing entries intact. */
    picker_catalog_reset();
    memset(name,'a',sizeof name-1);name[sizeof name-1]=0;
    unsigned count=PICKER_NAME_BYTES/sizeof name;
    for(unsigned i=0;i<count;i++) assert(picker_catalog_append(name,false)==0);
    assert(picker_catalog_append(name,true)==DISK_LIST_ERR_BYTES);
    assert(picker_catalog_count()==count);
    assert(picker_catalog_used()==count*sizeof name);
    assert(picker_catalog_page(page,1,0)==1&&!strcmp(page[0].name,name));
    /* Last 16 bytes fit exactly, then reject another byte. */
    unsigned left=PICKER_NAME_BYTES-picker_catalog_used();
    assert(left>1 && left<sizeof name);
    name[left-1]=0;
    assert(picker_catalog_append(name,true)==0);
    assert(picker_catalog_used()==PICKER_NAME_BYTES);
    assert(picker_catalog_append("x",false)==DISK_LIST_ERR_BYTES);
    picker_catalog_reset();
    assert(picker_catalog_count()==0&&picker_catalog_used()==0);
    assert(picker_catalog_append("a.mod",false)==0);
    assert(picker_catalog_append("B.mod",false)==0);
    picker_catalog_sort();
    assert(picker_catalog_page(page,2,0)==2&&!strcmp(page[0].name,"a.mod"));
    puts("PASS: 500-entry paging, sorting, 512 limit, exact arena limit, reset");
    return 0;
}
