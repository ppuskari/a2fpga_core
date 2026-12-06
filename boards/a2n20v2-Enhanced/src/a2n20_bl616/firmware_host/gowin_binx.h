/* Gowin BINX container, confirmed against a matching GW2AR-18 .fs.
 * Two-byte big-endian annotation length, ASCII annotations, then the
 * exact MSB-first raw configuration bytes. Never flash the annotations.
 * The 4 KiB metadata ceiling is a deliberate conservative bound.
 */
#ifndef GOWIN_BINX_H
#define GOWIN_BINX_H
#include <stdbool.h>
#include <stdint.h>
#define GOWIN_BINX_META_MAX 4096u

static inline bool gowin_binx_layout(const uint8_t prefix[2],
                                    uint64_t file_size,
                                    uint32_t min_payload,
                                    uint32_t max_payload,
                                    uint32_t *metadata,
                                    uint32_t *payload)
{
    uint32_t n=((uint32_t)prefix[0]<<8)|prefix[1];
    uint32_t off=2u+n;
    if(n<2u || n>GOWIN_BINX_META_MAX || file_size<off) return false;
    uint64_t bytes=file_size-off;
    if(bytes<min_payload || bytes>max_payload) return false;
    *metadata=n;
    *payload=(uint32_t)bytes;
    return true;
}

static inline bool gowin_binx_metadata_valid(const uint8_t *p,uint32_t n)
{
    if(n<2u || n>GOWIN_BINX_META_MAX || p[0]!='/' || p[1]!='/')
        return false;
    for(uint32_t i=0;i<n;++i) {
        uint8_t c=p[i];
        if((c<32u || c>126u) && c!='\r' && c!='\n' && c!='\t')
            return false;
    }
    return true;
}
#endif
