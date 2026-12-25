/* The scheduler of one CPU, F-063 to F-065: build the idle thread, put threads
 * on the queue of the CPU they belong to, and choose what runs next.
 *
 * Nothing here switches. scheduler_pick_next hands back a thread and the switch
 * itself arrives with F-068, for the reason PC-13 gives: the five writes that
 * make a switch correct have to happen in one place, and that place is not a
 * function that also decides policy. Keeping the two apart is also what lets this
 * unit be tested on the boot CPU without a timer. */

#include "scheduler.h"

#include <stdint.h>

#include "kernel/assert.h"
#include "cpu_local.h"
#include "heap.h"
#include "kernel/kernel_main.h"
#include "runqueue.h"
#include "thread.h"

/* section 7: owned by the scheduler, one per CPU, indexed by cpu_id_t */
runqueue_t g_runqueues[MAX_CPUS];

/* one thread, all of it, so that no field is left holding whatever the arena had
 * in it: a switch into a context with a stale rip is the kind of fault that
 * arrives three units later */
static void thread_zero(thread_t *thread)
{
    uint8_t *bytes = (uint8_t *)thread;

    for (uint64_t i = 0; i < sizeof(thread_t); i++) {
        bytes[i] = 0;
    }
}

geos_status_t scheduler_init(cpu_id_t cpu)
{
    GEOS_ASSERT(cpu < MAX_CPUS);

    cpu_local_t *me = &g_cpu_locals[cpu];

    runqueue_init(&g_runqueues[cpu]);
    me->preempt_count = 0;

    thread_t *idle = (thread_t *)kmalloc(sizeof(thread_t));

    if (idle == 0) {
        return GEO_E_NOMEM;
    }

    uint8_t *stack = (uint8_t *)kmalloc(THREAD_KSTACK_SIZE);

    if (stack == 0) {
        /* give the thread back rather than leak it: this unit is the first real
         * caller of F-059, and a failure path that leaks is a failure path that
         * hides the second failure */
        kfree(idle);
        return GEO_E_NOMEM;
    }

    thread_zero(idle);

    idle->tid = 0;
    idle->state = THREAD_READY;
    idle->priority = PRIO_IDLE;
    idle->quantum = QUANTUM_TICKS;
    idle->cpu = cpu;
    idle->kernel_stack_base = (uint64_t)(uintptr_t)stack;
    /* the stack grows down, so the first RSP is one past its last byte, and the
     * same expression has to give the TSS value in F-068 */
    idle->kernel_rsp_saved = idle->kernel_stack_base + THREAD_KSTACK_SIZE;

    me->idle_thread = (uint64_t)(uintptr_t)idle;
    me->current = (uint64_t)(uintptr_t)idle;
    me->kernel_rsp = idle->kernel_rsp_saved;

    return GEO_OK;
}

void scheduler_enqueue(thread_t *thread)
{
    GEOS_ASSERT(thread != 0);

    uint32_t cpu = thread->cpu;

    /* two ways for an affinity to be unusable: past the table, and inside it but
     * never brought up. Both mean the thread would sit on a queue nothing drains,
     * so it goes on the caller's instead, and its own field is corrected so the
     * next enqueue needs no second guess. */
    if (cpu >= MAX_CPUS || (g_cpus_online & (1U << cpu)) == 0U) {
        cpu = cpu_current()->cpu_index;
        thread->cpu = (cpu_id_t)cpu;
    }

    runqueue_push(&g_runqueues[cpu], thread);
}

thread_t *scheduler_pick_next(void)
{
    cpu_local_t *me = cpu_current();

    thread_t *next = runqueue_pop_highest(&g_runqueues[me->cpu_index]);

    if (next == 0) {
        /* nothing runnable: the idle thread of this CPU is the answer, which is
         * why it is created at init and never destroyed */
        next = (thread_t *)(uintptr_t)me->idle_thread;
    }

    return next;
}
