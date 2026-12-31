/* The demo of F-155 and F-156: a process that is freed, and a scheduler that is started.
 *
 * The two units are the two ends of the same question -- what a thread is allowed to point
 * at, and who owns the boot stack -- so they share one image and one run, and neither half
 * needs the other's keys.
 *
 * Half A (F-155) never switches. It builds a live process and a dead one, asks
 * process_destroy to refuse three things it must refuse (null, alive, pinned), then frees
 * the dead one and reads back the four things that should have followed: the registry lost
 * an entry, the address space went with it, and the two threads that outlived it no longer
 * point at the descriptor. The threads are taken off the runqueue first: a detached thread
 * left on a queue would be picked later, which is harmless but would put its keys in the
 * wrong run.
 *
 * Half B (F-156) is the last thing the demo does, because the unit never returns. Two
 * threads of a live process are created and taken off the queue, the second goes back on,
 * and the first is named to scheduler_start_first. What follows is the whole point: the
 * first thread runs in its own process's space, yields, the second runs and exits, the
 * first resumes and sees a zombie, and then the CPU ends in the idle loop instead of in
 * the caller. `clean` is printed by the first thread at its second turn, so it can only be
 * there if every earlier step happened. */

#ifdef LIFECYCLE_DEMO

#include <stdint.h>

#include "cpu.h"
#include "cpu_local.h"
#include "gdt_tss.h"
#include "heap.h"
#include "idt.h"
#include "kernel/kernel_main.h"
#include "kernel/port.h"
#include "pmm.h"
#include "process.h"
#include "runqueue.h"
#include "scheduler.h"
#include "serial.h"
#include "thread.h"
#include "vmm.h"

#define LIFECYCLE_ENTRY 0x400000ULL

/* the second thread, so that the first can read its state at its second turn */
static thread_t *g_lc_two;

/* the root of the process the two threads run in, for the space check inside the thread */
static uint64_t g_lc_root;

static void lc_key(const char *key, uint64_t value)
{
    serial_write(key);
    serial_write(" ");
    serial_write_hex(value);
    serial_write("\n");
}

/* ---- half B: the two threads ------------------------------------------------ */

static void lc_two(void)
{
    lc_key("s2", 1U);

    /* nothing to release: this thread owns its stack, and F-079 hands the CPU on to
     * whatever the scheduler picks rather than back to a queue it is not on */
    thread_exit();
}

static void lc_one(void)
{
    lc_key("s1", 1U);

    /* the space F-156 loaded before the first instruction. Read out of CR3 rather than
     * out of the descriptor, because the claim is about the register: the thread is
     * already translated by its own tables, or it would have faulted on the fetch of
     * this very code */
    lc_key("sspace", (read_cr3() & PG_ADDR_MASK) == g_lc_root ? 1U : 0U);

    /* the only way to let the second thread run from here: a yield puts this one back on
     * its queue and switches away, and the scheduler picks the second because it is the
     * only other entry */
    scheduler_yield();

    lc_key("s1b", 1U);

    /* the second is gone by now, and its zombie state is what "gone" means here: a thread
     * that exited is not freed, because v1 never reaps, but it is not runnable either */
    lc_key("z2", g_lc_two == 0 ? 0U : (uint64_t)g_lc_two->state);

    lc_key("clean", (g_lc_two != 0 && g_lc_two->state == THREAD_ZOMBIE) ? 1U : 0U);

    thread_exit();
}

void demo_lifecycle_run(void)
{
    serial_init(0x3F8);
    cpu_local_init(0);
    gdt_init();
    tss_init(0);
    idt_init();

    pmm_init(kernel_boot_info);
    vmm_init();
    scheduler_init(0);

    cpu_local_t *me = cpu_current();

    const uint32_t base_count = g_process_count;
    const uint32_t base_asid = g_asid_live;

    /* ---- F-155 ---- */

    lc_key("pnull", process_destroy(0) == GEO_E_INVAL ? 1U : 0U);

    process_t *live = process_create(LIFECYCLE_ENTRY);
    process_t *dead = process_create(LIFECYCLE_ENTRY);

    if (live == 0 || dead == 0) {
        lc_key("proc", 0U);
        lc_key("clean", 0U);
        return;
    }

    thread_t *t_a = thread_create(dead, (uint64_t)(uintptr_t)lc_two, 0, PRIO_NORMAL);
    thread_t *t_b = thread_create(dead, (uint64_t)(uintptr_t)lc_two, 0, PRIO_NORMAL);

    if (t_a == 0 || t_b == 0) {
        lc_key("threads", 0U);
        lc_key("clean", 0U);
        return;
    }

    /* the queue belongs to half B: two threads that are about to have no process must not
     * be waiting there, or they would be picked by name and run the wrong program */
    (void)runqueue_pop_highest(&g_runqueues[me->cpu_index]);
    (void)runqueue_pop_highest(&g_runqueues[me->cpu_index]);

    /* a process that is still meant to run is refused, and the refusal has to leave it
     * exactly where it was: in the table, with its threads and its space */
    lc_key("pbusy", process_destroy(live) == GEO_E_BUSY ? 1U : 0U);
    lc_key("pkeep", g_process_count == base_count + 2U ? 1U : 0U);

    /* a second holder is a holder the kernel cannot see; freeing under it is the bug */
    dead->refcount = 2U;
    lc_key("prefc", process_destroy(dead) == GEO_E_BUSY ? 1U : 0U);
    dead->refcount = 1U;

    /* only a process that has ended may go, and until it has it has no business being
     * freed: the state is the permission */
    dead->state = PROCESS_EXITED;

    lc_key("pok", process_destroy(dead) == GEO_OK ? 1U : 0U);
    lc_key("pclear", g_process_count == base_count + 1U ? 1U : 0U);

    /* both threads outlived the process, and both must now run on the kernel's tables
     * rather than dereference a descriptor that is back in the heap */
    lc_key("pdetach", (t_a->process == 0 && t_b->process == 0) ? 1U : 0U);

    /* the space went with it: one tag fewer, or the process leaked an address space */
    lc_key("pspace", (g_asid_live == base_asid + 1U && live->space != 0) ? 1U : 0U);

    /* ---- F-156 ---- */

    thread_t *first = thread_create(live, (uint64_t)(uintptr_t)lc_one, 0, PRIO_NORMAL);
    thread_t *second = thread_create(live, (uint64_t)(uintptr_t)lc_two, 0, PRIO_NORMAL);

    if (first == 0 || second == 0) {
        lc_key("start", 0U);
        lc_key("clean", 0U);
        return;
    }

    g_lc_two = second;
    g_lc_root = live->space->root_phys & PG_ADDR_MASK;

    /* both were queued by thread_create, in the order they were created: the first is
     * named to start_first, so it comes off the queue; the second goes back on, because a
     * READY thread on no queue is a thread nobody will ever run */
    thread_t *q1 = runqueue_pop_highest(&g_runqueues[me->cpu_index]);
    thread_t *q2 = runqueue_pop_highest(&g_runqueues[me->cpu_index]);

    lc_key("fifo", (q1 == first && q2 == second) ? 1U : 0U);

    runqueue_push(&g_runqueues[me->cpu_index], second);

    lc_key("sready", (first->state == THREAD_READY && second->state == THREAD_READY &&
                      me->current == me->idle_thread)
                         ? 1U
                         : 0U);

    /* from here the demo is no longer the running thread, and never will be again: the
     * boot frame becomes the idle thread's, so the CPU ends in a halt loop inside F-156
     * once the two threads have gone */
    scheduler_start_first(first);
}

#else

typedef int lifecycle_demo_not_built_t;

#endif /* LIFECYCLE_DEMO */
