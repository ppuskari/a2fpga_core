// EDU: EDUCATIONAL READING COPY - NOT A BUILD TARGET
// EDU: Baseline: 83b407a5c2a4d93fc513930e039e699ea4886719
// EDU: Original path: boards/a2n20v2-Enhanced/src/a2n20_bl616/firmware_host/lwip_alloc_guard.c
// EDU: Original blob: b2b914f2c1dd49a32e630138f5ca2cfdde294fe3
// EDU: Remove only EDU-marked lines to recover the original fetched source.
// EDU: The SDK fatal malloc hook normally treats allocation failure as unrecoverable. lwIP
// EDU: mailbox/semaphore allocation is a specific exception: its callers already know how to unwind
// EDU: ERR_MEM. A linker --wrap intercepts exactly those calls, marks the current task in a six-entry
// EDU: static guard table, and preserves fatal behavior in all other tasks. Nesting depth handles reentrant
// EDU: wrapped calls. Short critical sections protect the shared table; no dynamic allocation or logging in
// EDU: the malloc-failure path. Do not replace this with a global flag, because another task could fail
// EDU: during the window and continue in an invalid state. sys_assert remains fatal with OSD evidence.
// EDU: Original code and notices follow.
// EDU: err_t __wrap_sys_mbox_new(sys_mbox_t *mbox,int size): Mark the task around the real lwIP mailbox
// EDU: allocation, then unmark before returning its error result.
// EDU: err_t __wrap_sys_sem_new(sys_sem_t *sem,u8_t count): Same guarded pattern for the lwIP semaphore
// EDU: allocation.
/* lwIP's FreeRTOS port checks mailbox/semaphore creation for NULL and
 * unwinds netconn_alloc/listen on ERR_MEM. The global fatal malloc hook
 * must not intercept these specifically recoverable allocations.
 * Scope the exception by current task, not a global on/off flag: other
 * tasks still halt on allocation failure. No allocations/logging here.
 */
#include <stdbool.h>
#include "FreeRTOS.h"
#include "task.h"
#include "lwip/sys.h"
#include "lwip_alloc_guard.h"
#include "fpga_spi.h"
#include "ftpd.h"

#define GUARD_SLOTS 6
static struct {
    TaskHandle_t owner;
    unsigned depth;
} s_guards[GUARD_SLOTS];
static volatile unsigned s_failures;

// EDU: Look up current task; reuse its entry or claim a free entry, increment nesting under critical
// EDU: section.
static int enter_guard(void)
{
    TaskHandle_t self=xTaskGetCurrentTaskHandle();
    if(!self || xTaskGetSchedulerState()!=taskSCHEDULER_RUNNING) return -1;
    int slot=-1;
    taskENTER_CRITICAL();
    for(int i=0;i<GUARD_SLOTS;++i)
        if(s_guards[i].owner==self) { slot=i; break; }
    if(slot<0)
        for(int i=0;i<GUARD_SLOTS;++i)
            if(!s_guards[i].owner) { slot=i; s_guards[i].owner=self; break; }
    if(slot>=0) ++s_guards[slot].depth;
    taskEXIT_CRITICAL();
    return slot;
}

// EDU: Decrement nesting and clear owner only at zero; restore default failure semantics.
static void leave_guard(int slot)
{
    if(slot<0) return;
    taskENTER_CRITICAL();
    if(--s_guards[slot].depth==0) s_guards[slot].owner=NULL;
    taskEXIT_CRITICAL();
}

// EDU: Return true only for a marked current task and count the recoverable allocation failure.
bool lwip_alloc_failure_recoverable(void)
{
    TaskHandle_t self=xTaskGetCurrentTaskHandle();
    if(!self) return false;
    bool ok=false;
    taskENTER_CRITICAL();
    for(int i=0;i<GUARD_SLOTS;++i)
        if(s_guards[i].owner==self && s_guards[i].depth) {
            ++s_failures;
            ok=true; break;
        }
    taskEXIT_CRITICAL();
    return ok;
}

// EDU: Atomically read the diagnostic counter.
unsigned lwip_alloc_failure_count(void)
{
    return __atomic_load_n(&s_failures,__ATOMIC_RELAXED);
}

err_t __real_sys_mbox_new(sys_mbox_t *mbox,int size);
err_t __real_sys_sem_new(sys_sem_t *sem,u8_t count);

err_t __wrap_sys_mbox_new(sys_mbox_t *mbox,int size)
{
    int slot=enter_guard();
    err_t result=__real_sys_mbox_new(mbox,size);
    leave_guard(slot);
    return result;
}

err_t __wrap_sys_sem_new(sys_sem_t *sem,u8_t count)
{
    int slot=enter_guard();
    err_t result=__real_sys_sem_new(sem,count);
    leave_guard(slot);
    return result;
}

/* Preserve the SDK's fatal assert semantics, but leave evidence on HDMI. */
// EDU: Retain fatal assertion semantics, disable interrupts and paint reason/FTP phase without allocating.
void __wrap_sys_assert(const char *msg)
{
    taskDISABLE_INTERRUPTS();
    fpga_spi_fatal_row(0,"MCU FATAL: LWIP ASSERT");
    fpga_spi_fatal_row(1,msg);
    fpga_spi_fatal_row(2,ftpd_diag_phase());
    for(;;) { }
}
