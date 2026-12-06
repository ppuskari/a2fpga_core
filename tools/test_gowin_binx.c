/* cc -std=c99 -Wall -Wextra -Werror tools/test_gowin_binx.c -o test_gowin_binx
 * ./test_gowin_binx [matching.binx matching.fs]
 */
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "../boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/gowin_binx.h"
#include "../boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/gowin_fs_decode.h"

#define MIN_BYTES (256u*1024u)
#define MAX_BYTES 2093056u

static uint32_t crc_byte(uint32_t c,uint8_t b)
{
    c^=b;
    for(unsigned i=0;i<8u;++i)
        c=(c>>1)^(0xedb88320u & (0u-(c&1u)));
    return c;
}

int main(int argc,char **argv)
{
    uint8_t prefix[2]={1,242},meta[GOWIN_BINX_META_MAX];
    uint32_t m,n;
    assert(gowin_binx_layout(prefix,907918u,MIN_BYTES,MAX_BYTES,&m,&n));
    assert(m==498u && n==907418u);
    assert(!gowin_binx_layout(prefix,499u,MIN_BYTES,MAX_BYTES,&m,&n));
    assert(!gowin_binx_layout(prefix,500u+MIN_BYTES-1u,MIN_BYTES,MAX_BYTES,&m,&n));
    assert(!gowin_binx_layout(prefix,500u+MAX_BYTES+1u,MIN_BYTES,MAX_BYTES,&m,&n));
    assert(gowin_binx_layout(prefix,500u+MAX_BYTES,MIN_BYTES,MAX_BYTES,&m,&n));
    prefix[0]=0xff;
    assert(!gowin_binx_layout(prefix,907918u,MIN_BYTES,MAX_BYTES,&m,&n));
    prefix[0]=prefix[1]=0;
    assert(!gowin_binx_layout(prefix,907918u,MIN_BYTES,MAX_BYTES,&m,&n));
    assert(gowin_binx_metadata_valid((const uint8_t*)"//Gowin\r\n",9u));
    assert(!gowin_binx_metadata_valid((const uint8_t*)"BFNP",4u));
    assert(!gowin_binx_metadata_valid((const uint8_t*)"//\x01",3u));
    if(argc==3) {
        FILE *b=fopen(argv[1],"rb"),*f=fopen(argv[2],"rb");
        assert(b && f);
        assert(!fseek(b,0,SEEK_END));
        long size=ftell(b);
        assert(size>=2 && !fseek(b,0,SEEK_SET));
        assert(fread(prefix,1,2,b)==2u);
        assert(gowin_binx_layout(prefix,(uint64_t)size,MIN_BYTES,MAX_BYTES,&m,&n));
        assert(fread(meta,1,m,b)==m && gowin_binx_metadata_valid(meta,m));
        gowin_fs_decoder_t d={0};
        uint32_t count=0,crc=0xffffffffu;
        int ch;
        while((ch=fgetc(f))!=EOF) {
            uint8_t out;
            int rc=gowin_fs_feed(&d,(uint8_t)ch,&out);
            assert(rc>=0);
            if(rc==1) {
                assert(count<n && fgetc(b)==out);
                crc=crc_byte(crc,out);
                ++count;
            }
        }
        assert(!ferror(f) && !gowin_fs_finish(&d));
        assert(count==n && fgetc(b)==EOF && !ferror(b));
        printf("BINX/FS equal: header=%lu payload=%lu CRC=%08lX\n",
               (unsigned long)(m+2u),(unsigned long)n,(unsigned long)~crc);
        fclose(b); fclose(f);
    }
    puts("Gowin BINX tests: PASS");
    return 0;
}
