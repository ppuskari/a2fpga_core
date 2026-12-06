/* Streaming decoder for Gowin ASCII .fs external-flash bitstreams.
 * Each data line contains complete MSB-first bytes; // annotation lines
 * are omitted. Preserve every configuration byte, including padding and
 * compressed payload. Unlike SRAM JTAG, external flash needs no bit reversal.
 * No heap, no line-size limit, no dependence on input-buffer boundaries.
 */
#ifndef GOWIN_FS_DECODE_H
#define GOWIN_FS_DECODE_H
#include <stdint.h>

typedef enum {
    GFS_START=0, GFS_SLASH, GFS_COMMENT, GFS_DATA, GFS_TRAILING
} gowin_fs_line_t;

typedef struct {
    gowin_fs_line_t line;
    uint8_t byte;
    unsigned bits;
} gowin_fs_decoder_t;

/* Return 1 for a byte, 0 for no byte, -1 for malformed ASCII. */
static inline int gowin_fs_feed(gowin_fs_decoder_t *d, uint8_t c,
                                uint8_t *out)
{
    if(c=='\r' || c=='\n') {
        if(d->line==GFS_SLASH || d->bits) return -1;
        d->line=GFS_START;
        return 0;
    }
    if(d->line==GFS_COMMENT) return 0;
    if(d->line==GFS_SLASH) {
        if(c!='/') return -1;
        d->line=GFS_COMMENT;
        return 0;
    }
    if(c==' ' || c=='\t') {
        if(d->line==GFS_DATA) {
            if(d->bits) return -1;
            d->line=GFS_TRAILING;
        }
        return 0;
    }
    if(d->line==GFS_START && c=='/') {
        d->line=GFS_SLASH;
        return 0;
    }
    if(d->line==GFS_TRAILING || (c!='0' && c!='1')) return -1;
    d->line=GFS_DATA;
    d->byte=(uint8_t)((d->byte<<1)|(c=='1'));
    if(++d->bits!=8u) return 0;
    *out=d->byte;
    d->byte=0;
    d->bits=0;
    return 1;
}

static inline int gowin_fs_finish(const gowin_fs_decoder_t *d)
{
    return d->bits==0u && d->line!=GFS_SLASH ? 0 : -1;
}
#endif
