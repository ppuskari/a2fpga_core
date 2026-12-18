/* Shared immutable browser filename chunks; indices stay task-private.
 * Call snapshot only while browser publication is excluded from mutation.
 * Release may run from either task; last owner frees the original allocation. */
#ifndef A2_CATALOG_SHARED_H
#define A2_CATALOG_SHARED_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
typedef struct { uint16_t offset; uint8_t chunk_id,is_dir; } catalog_browser_ref_t;
typedef struct { uint16_t offset; uint8_t chunk_id,dir_id; } catalog_track_ref_t;
typedef struct { unsigned refs; char data[]; } catalog_chunk_t;
static inline char *catalog_chunk_init(void *raw)
{
    if(!raw)return NULL;
    catalog_chunk_t *c=raw;
    c->refs=1u;
    return c->data;
}
static inline catalog_chunk_t *catalog_chunk_header(char *data)
{
    return (catalog_chunk_t *)(void *)(data - offsetof(catalog_chunk_t,data));
}
static inline void catalog_chunk_retain(char *data)
{
    __atomic_add_fetch(&catalog_chunk_header(data)->refs,1u,__ATOMIC_RELAXED);
}
static inline void *catalog_chunk_release(char *data)
{
    if(!data)return NULL;
    catalog_chunk_t *c=catalog_chunk_header(data);
    return __atomic_sub_fetch(&c->refs,1u,__ATOMIC_ACQ_REL)==0u ? c:NULL;
}
static inline bool catalog_share_mod(const catalog_browser_ref_t *browser,
    unsigned count,char *const *chunks,unsigned chunk_count,
    catalog_track_ref_t *tracks,unsigned track_cap,
    char **out_chunks,unsigned chunk_cap,unsigned *out_count)
{
    unsigned n=0u;
    if(chunk_count>chunk_cap)return false;
    /* Validate completely before taking references or publishing indices. */
    for(unsigned i=0;i<count;i++){
        if(browser[i].is_dir)continue;
        if(browser[i].chunk_id>=chunk_count || ++n>track_cap)return false;
    }
    if(!n)return false;
    for(unsigned i=0;i<chunk_count;i++)if(!chunks[i])return false;
    n=0u;
    for(unsigned i=0;i<count;i++){
        if(browser[i].is_dir)continue;
        tracks[n++]=(catalog_track_ref_t){browser[i].offset,browser[i].chunk_id,0u};
    }
    for(unsigned i=0;i<chunk_count;i++){
        out_chunks[i]=chunks[i];
        catalog_chunk_retain(chunks[i]);
    }
    *out_count=n;
    return true;
}
#endif
