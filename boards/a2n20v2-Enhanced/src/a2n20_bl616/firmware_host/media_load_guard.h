#ifndef MEDIA_LOAD_GUARD_H
#define MEDIA_LOAD_GUARD_H
#include <stdint.h>
#include <stdbool.h>
#define R4_ISOLATE 1u
#define R4_NTP     2u
#define R4_FTP     4u
#define R6_PENDING 8u
#define R6_FTP_READ 16u
#define R7_MOD 32u
#define R7_MOD_PENDING 64u
/* Automatic guard is independent of the legacy manual diagnostic flag. */
static inline bool r7_ftp_blocked(uint32_t a)
{
    return (a&(R4_FTP|R4_NTP|R6_PENDING|R7_MOD|R7_MOD_PENDING))!=0u;
}
static inline bool r7_mod_blocked(uint32_t a)
{
    return (a&(R4_FTP|R4_NTP|R6_PENDING|R7_MOD))!=0u;
}
static inline bool r7_ntp_blocked(uint32_t a)
{
    return (a&(R4_NTP|R7_MOD))!=0u;
}
#endif
