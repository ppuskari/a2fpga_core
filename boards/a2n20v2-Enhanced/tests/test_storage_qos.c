#include "storage_qos.h"
#include <assert.h>
#include <stdio.h>
int main(void)
{
    unsigned streak=0,fg=0,bg=0;
    for(unsigned i=0;i<900;i++){
        bool f=fs_qos_allowed(true,1,1,streak);
        bool b=fs_qos_allowed(false,1,1,streak);
        assert(f!=b);
        if(f)fg++;else bg++;
        streak=fs_qos_next_streak(f,1,streak);
    }
    assert(fg==800 && bg==100);
    assert(fs_qos_allowed(true,1,0,FS_QOS_FG_BURST));
    assert(fs_qos_allowed(false,0,1,0));
    assert(fs_qos_next_streak(true,0,FS_QOS_FG_BURST)==0);
    assert(fs_qos_lease_live(4u,UINT32_MAX-4u,10u));
    assert(!fs_qos_lease_live(5u,UINT32_MAX-4u,10u));
    assert(!fs_qos_lease_live(50000,0,50000));
    puts("PASS R6 bounded foreground burst, background service, idle progress, lease wrap");
    return 0;
}
