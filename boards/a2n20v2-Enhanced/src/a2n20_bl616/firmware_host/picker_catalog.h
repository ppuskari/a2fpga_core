/* M8 A2R2: heap-independent compact console directory snapshot.
 * Single disk-task writer. Menu reads only a published, completed snapshot.
 * Unlike M2 mailbox and MOD playlist this catalog never allocates filenames.
 */
#ifndef A2_PICKER_CATALOG_H
#define A2_PICKER_CATALOG_H
#include <stdbool.h>
#include <stdint.h>
#include "disk.h"

#define PICKER_NAME_BYTES (24u * 1024u)
#define PICKER_DIR_BIT 0x8000u
#define PICKER_OFFSET_MASK 0x7fffu

void picker_catalog_reset(void);
int picker_catalog_append(const char *name, bool is_dir);
void picker_catalog_sort(void);
int picker_catalog_page(disk_list_ent_t *out, int max, int offset);
unsigned picker_catalog_count(void);
unsigned picker_catalog_used(void);
#endif
