#include <assert.h>
#include "media_load_guard.h"
int main(void)
{
    for(unsigned manual=0;manual<=1;manual++){
        uint32_t a=manual?R4_ISOLATE:0;
        assert(!r7_ftp_blocked(a)&&!r7_mod_blocked(a)&&!r7_ntp_blocked(a));
        assert(r7_ftp_blocked(a|R4_NTP));
        assert(r7_ftp_blocked(a|R6_PENDING));
        assert(r7_ftp_blocked(a|R7_MOD));
        assert(r7_ftp_blocked(a|R7_MOD_PENDING));
        assert(r7_mod_blocked(a|R4_FTP));
        assert(r7_mod_blocked(a|R6_PENDING));
        assert(r7_mod_blocked(a|R4_NTP));
        assert(r7_ntp_blocked(a|R7_MOD));
        assert(!r7_ntp_blocked(a|R7_MOD_PENDING)); /* NTP priority */
        assert(!r7_mod_blocked(a|R7_MOD_PENDING)); /* acquire after FTP */
        assert(!r7_ftp_blocked(a)); /* released, playback or idle */
    }
    return 0;
}
