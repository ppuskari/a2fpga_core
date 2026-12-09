#ifndef A2_SDRAM_MANAGER_H
#define A2_SDRAM_MANAGER_H
#include <stdint.h>
#include <stdbool.h>
/* Exclusive upper bound; do not include framebuffer or disk windows.
 * Firmware ABI: addresses are physical byte offsets, never CPU pointers. */
#define SMM_BASE UINT32_C(0x240000)
#define SMM_END  UINT32_C(0x700000)
#define SMM_CAPACITY (SMM_END-SMM_BASE)
#define SMM_SLOTS 16u
typedef uint32_t smm_handle_t;
enum { SMM_MOD_SAMPLE=1,SMM_MOD_PATTERN=2,SMM_NTP=3,SMM_RAMDISK=4,SMM_MEDIA=5 };
typedef struct { uint32_t base,size; smm_handle_t handle; uint8_t owner; } smm_region_t;
typedef struct { uint32_t total,used,free_bytes,largest,peak,failures; unsigned count; } smm_stats_t;
/* Task context only. Fixed storage, no heap, no SPI inside lock.
 * Owner must quiesce all hardware/software readers before releasing.
 * No eviction or relocation of active regions. */
void smm_block_allocations(void);
bool smm_alloc(uint8_t owner,uint32_t bytes,uint32_t align,smm_region_t *out);
bool smm_free(uint8_t owner,smm_handle_t handle);
/* Reference-counted hardware/consumer leases. Free fails while pinned. */
bool smm_pin(uint8_t owner,smm_handle_t handle);
bool smm_unpin(uint8_t owner,smm_handle_t handle);
bool smm_get(uint8_t owner,smm_handle_t handle,smm_region_t *out);
void smm_snapshot(smm_stats_t *out,smm_region_t regions[SMM_SLOTS]);
#endif
