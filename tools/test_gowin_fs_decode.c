/* Host test: cc -std=c99 -Wall -Wextra -Werror tools/test_gowin_fs_decode.c -o test_gowin_fs_decode && ./test_gowin_fs_decode */
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "../boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/gowin_fs_decode.h"

static int decode(const char *s,uint8_t *out)
{
    gowin_fs_decoder_t d={0};
    int n=0;
    for(;*s;++s) {
        int rc=gowin_fs_feed(&d,(uint8_t)*s,out+n);
        if(rc<0) return -1;
        n+=rc;
    }
    return gowin_fs_finish(&d)<0 ? -1 : n;
}

int main(void)
{
    uint8_t got[256],expected[]={0xff,0xa5,0xc3,0x06,0x00,0x00,0x00,0x00,0x00,0x08,0x1b};
    const char *sample="// Gowin annotation 10101010\r\n"
        "11111111\n1010010111000011\r\n"
        "0000011000000000000000000000000000000000000000000000100000011011";
    assert(decode(sample,got)==(int)sizeof(expected));
    assert(!memcmp(got,expected,sizeof(expected)));
    assert(decode(" \t// comments\n\n00000001  \r\n10000000",got)==2);
    assert(got[0]==1 && got[1]==128);
    assert(decode("1111111\n10000000",got)==-1);
    assert(decode("1010101",got)==-1);
    assert(decode("1010101x",got)==-1);
    assert(decode("10101010//not a header line",got)==-1);
    assert(decode("/\n",got)==-1);
    assert(decode("/",got)==-1);
    assert(decode("00000000 11111111",got)==-1);
    /* Every possible byte, with line breaks only at byte boundaries. */
    gowin_fs_decoder_t d={0};
    for(unsigned i=0;i<256u;++i) {
        for(int b=7;b>=0;--b) {
            int rc=gowin_fs_feed(&d,(uint8_t)('0'+((i>>b)&1u)),&got[i]);
            assert(rc==(b==0?1:0));
        }
        assert(got[i]==i);
        if(i%7u==0) assert(!gowin_fs_feed(&d,'\n',&got[i]));
    }
    assert(!gowin_fs_finish(&d));
    puts("Gowin FS decoder: PASS");
    return 0;
}
