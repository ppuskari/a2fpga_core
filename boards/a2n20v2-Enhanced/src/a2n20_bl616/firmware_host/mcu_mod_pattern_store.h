/* J2R7/M8R2: independent FPGA SDRAM bank and variable-size MCU LRU cache.
 * FPGA has 8 MiB byte-addressed via SPI SPACE1. Samples occupy 0x400000-
 * 0x5fffff. This 256-KiB bank occupies 0x600000-0x63ffff; no overlap.
 * Max pattern payload: 128 patterns * 64 rows * 8 channels * 4B = 256 KiB.
 */
#ifndef MCU_MOD_PATTERN_STORE_H
#define MCU_MOD_PATTERN_STORE_H
#include <stdbool.h>
#include <stdint.h>
#include "third_party/hxcmod/hxcmod.h"

#define MOD_PATTERN_SDRAM_BASE     0x600000u
#define MOD_PATTERN_SDRAM_CAPACITY 0x040000u
/* M8 A2R2: default eight 1 KiB pages (eight 4CH / four 6-8CH patterns).
 * Reduce BSS by 8 KiB while preserving the 64 KiB sample cache and all
 * channel counts. 16 pages remains an explicit compile-time A/B option.
 * Miss size and SDRAM backing layout are unchanged. */
#define MOD_PATTERN_CACHE_PAGE_BYTES 1024u
#ifndef MOD_PATTERN_CACHE_PAGES
#define MOD_PATTERN_CACHE_PAGES 8u
#endif
#if MOD_PATTERN_CACHE_PAGES != 8u && MOD_PATTERN_CACHE_PAGES != 16u
#error "MOD_PATTERN_CACHE_PAGES must be 8 or 16"
#endif
#define MOD_PATTERN_CACHE_BYTES (MOD_PATTERN_CACHE_PAGES * MOD_PATTERN_CACHE_PAGE_BYTES)

bool mod_patterns_begin(unsigned channels, unsigned pattern_count);
bool mod_patterns_stage(uint32_t offset, const uint8_t *data, uint16_t length);
bool mod_patterns_verify(uint32_t offset, const uint8_t *expected, uint16_t length);
/* HxCMOD callback returns pointer to 64 cached rows. Pointer remains
 * valid until eviction; HxCMOD consumes the note events synchronously. */
note *mod_patterns_get(void *opaque, unsigned pattern, unsigned channels);
uint32_t mod_patterns_bytes(void);
uint32_t mod_patterns_fetch_count(void);
uint32_t mod_patterns_cache_hits(void);
uint32_t mod_patterns_evictions(void);
uint32_t mod_patterns_read_bytes(void);
uint32_t mod_patterns_faults(void);
void mod_patterns_invalidate(void);
void mod_patterns_release(void);
#endif
