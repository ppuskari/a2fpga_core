#ifndef A2XBUS_WIRE_H
#define A2XBUS_WIRE_H
#include <stdint.h>
#include <stddef.h>
#define AXB_HEADER 20u
#define AXB_MAX 1024u
#define AXB_HELLO 1u
#define AXB_ECHO 2u
#define AXB_RESPONSE 1u
#define AXB_ERROR 2u
static inline uint32_t axb_get32(const uint8_t *p) {
    return ((uint32_t)p[0]<<24)|((uint32_t)p[1]<<16)|
           ((uint32_t)p[2]<<8)|p[3];
}
static inline void axb_put32(uint8_t *p, uint32_t x) {
    p[0]=(uint8_t)(x>>24); p[1]=(uint8_t)(x>>16);
    p[2]=(uint8_t)(x>>8); p[3]=(uint8_t)x;
}
static inline uint32_t axb_crc(const uint8_t *p, size_t n) {
    uint32_t crc=0xffffffffu;
    while(n--) {
        crc ^= *p++;
        for(unsigned i=0;i<8;i++)
            crc=(crc>>1) ^ (0xedb88320u & (0u-(crc&1u)));
    }
    return ~crc;
}
static inline void axb_header(uint8_t *h, uint8_t op, uint32_t seq,
                              const uint8_t *p, uint32_t n) {
    h[0]='A'; h[1]='X'; h[2]='B'; h[3]='1';
    h[4]=1; h[5]=op; h[6]=0; h[7]=0;
    axb_put32(h+8,seq); axb_put32(h+12,n); axb_put32(h+16,axb_crc(p,n));
}
#endif
