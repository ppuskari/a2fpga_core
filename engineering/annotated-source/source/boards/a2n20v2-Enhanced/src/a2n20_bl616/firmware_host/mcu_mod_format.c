// EDU: EDUCATIONAL READING COPY - NOT A BUILD TARGET
// EDU: Baseline: 83b407a5c2a4d93fc513930e039e699ea4886719
// EDU: Original path: boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/mcu_mod_format.c
// EDU: Original blob: 941225afb3aa9618f8a99f23e74eb5a7c3493f3f
// EDU: Remove only EDU-marked lines to recover the original fetched source.
// EDU: A strict pre-parser bounds resource requirements before a hostile or malformed file reaches the
// EDU: replayer. MOD headers use big-endian 16-bit lengths measured in words; multiply by two for bytes.
// EDU: Recognize actual HxCMOD signatures, cap channels at eight and reject XM, IT and S3M signatures
// EDU: explicitly. Older 15-instrument SoundTracker files lack the 31-instrument magic and need
// EDU: plausibility checks. Compute maximum referenced pattern from active order entries, calculate prefix
// EDU: length, and require all sample data to fit the file and configured backing capacity. This avoids
// EDU: trusting the filename extension and prevents arithmetic/offset errors in later staging. A recognized
// EDU: format does not guarantee every effect combination plays perfectly.
// EDU: Original code and notices follow.
/* J2R3: strict, bounded parser for the actual MOD signatures HxCMOD knows.
 * HxCMOD accepts multichannel signatures; no XM/S3M/IT support exists. */
#include "mcu_mod_format.h"
#include <string.h>

// EDU: Read two bytes in big-endian order independent of RV32 native endianness.
static uint16_t be16(const uint8_t *p)
{
    return (uint16_t)(((uint16_t)p[0]<<8)|p[1]);
}
/* Return 0 for unknown/unsupported signatures, 1..8 for supported MODs. */
// EDU: Match literal and digit-wildcard signatures supported by HxCMOD; return only a bounded supported
// EDU: channel count.
static unsigned hxcmod_channels(const uint8_t *sig)
{
    static const char *const four[]={
        "M.K.","M!K!","M&K!","PATT","NSMS","LARD","FEST",
        "FIST","N.T.",NULL
    };
    for(unsigned i=0;four[i];i++)
        if(!memcmp(sig,four[i],4))return 4u;
    if(!memcmp(sig,"OKTA",4) || !memcmp(sig,"OCTA",4))
        return 8u;

    /* HxCMOD's modlist[] recognizes digit wildcards for these families:
     * $CHN, $$CH, $$CN, $$$C, FLT$, EXO$, CD$1, TDZ$, FA0$.
     * Only counts 1..8 are enabled here; larger formats stay rejected. */
    static const char *const masks[]={
        "$CHN","$$CH","$$CN","$$$C","FLT$","EXO$","CD$1",
        "TDZ$","FA0$",NULL
    };
    for(unsigned m=0;masks[m];m++) {
        unsigned channels=0u;
        bool match=true;
        for(unsigned i=0;i<4u;i++) {
            if(masks[m][i]=='$') {
                if(sig[i]<'0' || sig[i]>'9'){match=false;break;}
                channels=channels*10u+(unsigned)(sig[i]-'0');
            }else if(sig[i]!=(uint8_t)masks[m][i]) {
                match=false;break;
            }
        }
        if(match && channels>=1u && channels<=8u)return channels;
    }
    return 0u;
}
// EDU: Validate song length/order list, calculate pattern size, check sample lengths/loop offset and
// EDU: aggregate capacity before returning layout.
static bool parse_layout(const uint8_t *h,uint32_t size,
                         unsigned sample_count,unsigned header_bytes,
                         unsigned channels,mod_format_t *f)
{
    const unsigned songlen_offset=20u+30u*sample_count;
    const unsigned order_offset=songlen_offset+2u;
    const unsigned length=h[songlen_offset];
    uint32_t maxpat=0u,total=0u;
    if(channels<1u || channels>8u || !length || length>128u)return false;
    for(unsigned i=0;i<length;i++){
        if(h[order_offset+i]>127u)return false;
        if(h[order_offset+i]>maxpat)maxpat=h[order_offset+i];
    }
    f->header_bytes=header_bytes;
    f->song_length=(uint8_t)length;
    f->pattern_count=(uint8_t)(maxpat+1u);
    f->sample_count=(uint8_t)sample_count;
    f->channels=(uint8_t)channels;
    f->pattern_bytes=(maxpat+1u)*(256u*channels);
    f->prefix_bytes=header_bytes+f->pattern_bytes;
    if(f->prefix_bytes>size)return false;
    for(unsigned i=0;i<sample_count;i++){
        const unsigned off=20u+i*30u+22u;
        const uint32_t n=(uint32_t)be16(h+off)*2u;
        const uint32_t rep=(uint32_t)be16(h+off+4u)*2u;
        if(rep>n)return false;
        f->lengths[i]=n;
        if(n>0x200000u-total)return false;
        total+=n;
    }
    f->sample_bytes=total;
    return total<=size-f->prefix_bytes;
}
// EDU: Reject incompatible tracker formats first, then choose the validated 31-instrument or plausible
// EDU: 15-instrument layout.
bool mod_format_probe(const uint8_t header[MOD_HEADER_PROBE],
                      uint32_t file_bytes,mod_format_t *out)
{
    if(!header || !out || file_bytes<MOD_HEADER_PROBE ||
       file_bytes>MOD_TOTAL_FILE_MAX)return false;
    memset(out,0,sizeof(*out));

    /* Important: absent a valid MOD signature, HxCMOD falls back to the
     * 15-instrument SoundTracker layout. Never interpret known incompatible
     * tracker formats as SoundTracker simply because extension is ".MOD". */
    if(!memcmp(header,"IMPM",4) ||
       !memcmp(header,"Extended Module:",16) ||
       !memcmp(header+44u,"SCRM",4))return false;

    const unsigned channels=hxcmod_channels(header+1080u);
    if(channels)
        return parse_layout(header,file_bytes,31u,1084u,channels,out);

    /* Genuine early SoundTracker MOD: 15 instruments, no magic at 1080,
     * fixed four-channel pattern events. Preserve J2 legacy acceptance.
     * Require plausible instrument volumes and finetune nibble. */
    for(unsigned i=0;i<15u;i++){
        const uint8_t *p=header+20u+i*30u;
        if(p[25]>64u || (p[24]&0xf0u)!=0u)return false;
    }
    return parse_layout(header,file_bytes,15u,600u,4u,out);
}
