/* Failure-only diagnostic for SDK heap_3/libc malloc. This is NOT total free
 * memory or an exact largest free block; it reports the largest successful
 * allocation from a fixed set of sizes, immediately freed. No fatal hook.
 * Do not use during normal audio render or USB completion callbacks. */
#ifndef A2FPGA_CATALOG_HEAP_PROBE_H
#define A2FPGA_CATALOG_HEAP_PROBE_H
#include <stdlib.h>
#include "FreeRTOS.h"
#include "task.h"
#include "osd_console.h"
static inline void catalog_heap_probe_log(const char *where)
{
    unsigned best=0;
    for(unsigned n=16384u;n>=256u;n>>=1){
        vTaskSuspendAll();
        void *p=malloc(n);
        if(p){best=n;free(p);}
        (void)xTaskResumeAll();
        if(best)break;
    }
    osd_log("HEAP %s PROBE=%uB",where,best);
}
#endif
