/* M8 A2R3: lifecycle-only MCU memory diagnostics. Never call from ISR/render. */
#ifndef A2_HEAP_DIAG_H
#define A2_HEAP_DIAG_H
#include <stdbool.h>
#include <stddef.h>
typedef enum { HEAP_DIAG_JUKE=0, HEAP_DIAG_M2=1 } heap_diag_catalog_t;
/* Requested payload bytes, not allocator overhead; sole producer per catalog. */
void heap_diag_catalog(heap_diag_catalog_t which,unsigned bytes);
/* CPU-only catalog storage; matched allocator/free, recoverable failure.
 * Never pass these pointers to USB DMA. */
void *heap_diag_catalog_alloc(heap_diag_catalog_t which,size_t bytes);
void heap_diag_catalog_free(heap_diag_catalog_t which,void *ptr);
void heap_diag_ftp(bool active);
void heap_diag_snapshot(const char *where);
void heap_diag_stack_report(void);
#endif
