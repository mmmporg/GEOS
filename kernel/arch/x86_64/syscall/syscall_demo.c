/* The demo of F-082 to F-087: the gate armed, the table filled, a call dispatched
 * through it, and the one handler that never returns proved to never return.
 *
 * What each key is the evidence of:
 *
 *   - star, lstar, fmask, efer, kgs: the five MSRs read back are the five values
 *     syscall_init wrote. Reading them back is the only way to know that the gate is
 *     armed rather than that the code ran.
 *   - regnull, regdup: a number is claimed once, and the second claim is GEO_E_BUSY.
 *   - call/value: a dispatched SYS_NULL answers GEO_OK and leaves a non-zero word in
 *     `out`; the word is the counter, which is never zero in a running machine.
 *   - nosys/range: an unclaimed slot and a number past the table both answer
 *     GEO_E_NOSYS, and `zeroed` says the out slot was cleared before the refusal.
 *   - nframe/nout: a null frame and a null out are GEO_E_FAULT.
 *   - yield: SYS_YIELD through the dispatch answers GEO_OK.
 *   - before/back/zombie/waited: the round trip. `back` is printed after thread_block
 *     returns, which nothing but a real wake-and-switch can make happen, and the
 *     thread that woke it left through sys_exit and is a ZOMBIE.
 *
 * The demo runs on the boot stack with no timer, exactly like the exec demo, and for
 * the same reason: this file is the only code that runs another thread. */

#ifdef SYSCALL_UNIT_DEMO

#include <stdint.h>

#include "cpu.h"
#include "cpu_local.h"
#include "gdt_tss.h"
#include "idt.h"
#include "kernel/kernel_main.h"
#include "kernel/port.h"
#include "pmm.h"
#include "process.h"
#include "runqueue.h"
#include "scheduler.h"
#include "serial.h"
#include "syscall_gateway.h"
#include "thread.h"
#include "vmm.h"

/* the entry F-010 wrote; LSTAR must hold its address and nothing else */
extern void syscall_entry_asm(void);

static wait_queue_t g_demo_wait;
static thread_t *g_demo_blocked;

static void demo_key(const char *key, uint64_t value)
{
    serial_write(key);
    serial_write(" ");
    serial_write_hex(value);
    serial_write("\n");
}

static uint64_t demo_status(geos_status_t status)
{
    return (uint64_t)(int64_t)status;
}

static void demo_zero_frame(syscall_frame_t *frame)
{
    uint8_t *bytes = (uint8_t *)frame;

    for (uint64_t i = 0; i < sizeof(*frame); i++) {
        bytes[i] = 0U;
    }
}

/* Never started from its own context: the demo's own frame is saved into this thread,
 * so its entry would only run if the round trip failed. */
static void demo_first_thread(void)
{
    demo_key("wrong", 1U);
    thread_exit();
}

/* The thrower. It wakes the blocked thread, says so, and then leaves through the gate
 * rather than through thread_exit directly: that is the whole point of F-087, a thread
 * that ends by making a system call. */
static void demo_second_thread(void)
{
    thread_wake(g_demo_blocked);

    demo_key("woken", g_demo_blocked->state);

    syscall_frame_t frame;
    uint64_t out = 0;

    demo_zero_frame(&frame);
    frame.number = SYS_EXIT;

    /* does not return: sys_exit reaches thread_exit, which switches to the thread just
     * woken and never comes back here */
    syscall_dispatch(&frame, &out);

    /* reached only if the gate returned, which it must not */
    demo_key("returned", 1U);
    thread_exit();
}

void demo_syscall_run(void)
{
    /* the same prefix every demo uses, in the same order */
    serial_init(0x3F8);
    cpu_local_init(0);
    gdt_init();
    tss_init(0);
    idt_init();

    pmm_init(kernel_boot_info);
    vmm_init();
    scheduler_init(0);

    /* ---- F-082: the gate is armed ---- */
    syscall_init();

    demo_key("star", msr_read(MSR_STAR));
    demo_key("lstar", msr_read(MSR_LSTAR) == (uint64_t)(uintptr_t)syscall_entry_asm ? 1U : 0U);
    demo_key("fmask", msr_read(MSR_FMASK));
    demo_key("efer", msr_read(MSR_EFER) & EFER_SCE);
    demo_key("kgs", msr_read(MSR_KERNEL_GS_BASE) == (uint64_t)(uintptr_t)cpu_current() ? 1U : 0U);

    /* ---- F-083: three numbers claimed, the fourth claim refused ---- */
    demo_key("regnull", demo_status(syscall_register(SYS_NULL, sys_null)));
    demo_key("regyield", demo_status(syscall_register(SYS_YIELD, sys_yield)));
    demo_key("regexit", demo_status(syscall_register(SYS_EXIT, sys_exit)));

    /* the same number twice: the second is the refusal a boot-time mistake would get */
    demo_key("regdup", demo_status(syscall_register(SYS_NULL, sys_null)));
    demo_key("table", g_syscall_table[SYS_NULL] == sys_null ? 1U : 0U);

    /* ---- F-084: the dispatch, and its four refusals ---- */
    syscall_frame_t frame;
    uint64_t out = 0;

    demo_zero_frame(&frame);
    frame.number = SYS_NULL;

    demo_key("call", demo_status(syscall_dispatch(&frame, &out)));
    demo_key("value", out != 0U ? 1U : 0U);

    /* a slot nobody claimed: NOSYS, and the out slot cleared before the answer, since
     * the assembly loads RAX from it whatever the status */
    out = 0xDEADBEEFULL;
    frame.number = 10U;
    demo_key("nosys", demo_status(syscall_dispatch(&frame, &out)));
    demo_key("zeroed", out == 0U ? 1U : 0U);

    /* a number past the table is refused before the table is indexed at all */
    frame.number = MAX_SYSCALL;
    demo_key("range", demo_status(syscall_dispatch(&frame, &out)));

    demo_key("nframe", demo_status(syscall_dispatch(0, &out)));

    frame.number = SYS_NULL;
    demo_key("nout", demo_status(syscall_dispatch(&frame, 0)));

    /* ---- F-086: a yield that has nothing to give up costs nothing ---- */
    frame.number = SYS_YIELD;
    demo_key("yield", demo_status(syscall_dispatch(&frame, &out)));

    /* ---- F-087: a thread that ends through the gate ---- */
    /* a real Ring 3 address, because process_create refuses 0: the entry is where the
     * first thread of the process would run and nobody is loaded here, but the registry
     * has one rule about it and the demo obeys the rule rather than working around it */
    process_t *process = process_create(0x400000ULL);

    if (process == 0) {
        demo_key("clean", 0U);
        return;
    }

    thread_t *first = thread_create(process, (uint64_t)(uintptr_t)demo_first_thread, 0,
                                    PRIO_NORMAL);
    thread_t *second = thread_create(process, (uint64_t)(uintptr_t)demo_second_thread, 0,
                                     PRIO_NORMAL);

    if (first == 0 || second == 0) {
        demo_key("clean", 0U);
        return;
    }

    cpu_local_t *me = cpu_current();
    uint64_t boot_current = me->current;

    /* the thread about to block must not be on a queue while it waits: FIFO within one
     * priority, so the first created is the one to take off */
    thread_t *popped = runqueue_pop_highest(&g_runqueues[me->cpu_index]);
    demo_key("dequeue", popped == first ? 1U : 0U);

    g_demo_blocked = first;
    me->current = (uint64_t)(uintptr_t)first;
    first->state = THREAD_READY;

    preempt_disable();

    demo_key("before", first->state);

    /* from here the demo is no longer the running thread */
    thread_block(&g_demo_wait);

    /* the proof: reached only through a wake, a pick and a switch back, after the
     * thrower went through SYS_EXIT */
    demo_key("back", first->state);
    demo_key("zombie", second->state);
    demo_key("waited", g_demo_wait.count);

    preempt_enable();

    process_exit(0);
    me->current = boot_current;

    demo_key("ptable", g_process_count);
    demo_key("clean", 1U);
}

#else

typedef int syscall_demo_not_built_t;

#endif /* SYSCALL_UNIT_DEMO */
