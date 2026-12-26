/* GS1 portable Stage2. One immutable gateway for probe, radio, control and PCM. */
#ifndef GS_GATEWAY_H
#define GS_GATEWAY_H
#include <stdbool.h>
#include <stddef.h>
#include <string.h>

const char *gs_gateway(void);

/* Strict dotted decimal, RFC 1918 only. No octal, suffixes or embedded NUL. */
static inline bool gs_parse_gateway(const char *s, size_t n, char out[16])
{
    if (n && s[n-1]=='\n') --n;
    if (n && s[n-1]=='\r') --n;
    if (n<7 || n>15) return false;
    unsigned octet[4]={0};
    size_t i=0;
    for (unsigned k=0;k<4;++k) {
        size_t start=i;
        while (i<n && s[i]>='0' && s[i]<='9') {
            if (i-start>=3 || (i>start && s[start]=='0')) return false;
            octet[k]=octet[k]*10u+(unsigned)(s[i++]-'0');
        }
        if (start==i || octet[k]>255) return false;
        if (k<3 && (i==n || s[i++]!='.')) return false;
    }
    if (i!=n || !(octet[0]==10 ||
        (octet[0]==172 && octet[1]>=16 && octet[1]<=31) ||
        (octet[0]==192 && octet[1]==168))) return false;
    memcpy(out,s,n);
    out[n]=0;
    return true;
}
#endif
