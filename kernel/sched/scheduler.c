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
#include "kernel/port.h"
#include "cpu_local.h"
#include "heap.h"
#include "kernel/kernel_main.h"
#include "runqueue.h"
#include "gdt_tss.h"
#include "process.h"
#include "thread.h"
#include "vmm.h"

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

void scheduler_tick(void)
{
    /* the clock first and unconditionally: a tick is a unit of time whether or not
     * anything is allowed to be preempted for it */
    __atomic_fetch_add(&g_ticks, 1ULL, __ATOMIC_RELAXED);

    cpu_local_t *me = cpu_current();
    thread_t *current = (thread_t *)(uintptr_t)me->current;

    if (current == 0) {
        return;
    }

    /* the engine is never preempted (ADR-04): its frame is the deadline everything
     * else is measured against, so a tick that cut it short would be the one
     * measurement the kernel cannot afford to distort */
    if (current->priority >= PRIO_ENGINE) {
        return;
    }

    if (current->quantum > 0U) {
        current->quantum--;
    }

    if (current->quantum == 0U) {
        /* and nothing else: the switch happens on the way out of whatever disabled
         * preemption, never here, where the interrupt frame owns the stack */
        me->flags |= CPU_FLAG_NEED_RESCHED;
    }
}

void scheduler_yield(void)
{
    cpu_local_t *me = cpu_current();
    thread_t *current = (thread_t *)(uintptr_t)me->current;

    if (current == 0) {
        return;
    }

    /* the idle thread is not a queue entry: it is what the queue answers when it
     * has nothing, and putting it back would make it compete with real work */
    if (current != (thread_t *)(uintptr_t)me->idle_thread) {
        current->state = THREAD_READY;
        current->quantum = QUANTUM_TICKS;
        scheduler_enqueue(current);
    }

    me->flags &= ~CPU_FLAG_NEED_RESCHED;

    thread_t *next = scheduler_pick_next();

    scheduler_activate(next);
    scheduler_switch(next);
}

/* F-154, added during development. Which address space a thread runs in, decided at the
 * moment it is about to run.
 *
 * Not a seventh write inside F-068, and the reason is PC-13: the sheet counts five writes
 * there and calls them inseparable, so the space is loaded just before the switch rather
 * than in the middle of it. The three call sites -- scheduler_yield, thread_exit and
 * thread_block -- are the only three places in the kernel that hand the CPU over, which is
 * what keeps the rule checkable: a fourth one would be a scheduler bug whatever it did
 * with CR3.
 *
 * A thread with no process, or a process with no space, runs on the kernel's own tables --
 * the idle thread is exactly that case, and giving it a space of its own would be a lie
 * about what it can touch. vmm_switch (F-054) already answers "nothing to do" when the
 * space asked for is the one in CR3, tags included, so calling this on every switch costs
 * a CR3 read and no write. */
void scheduler_activate(thread_t *next)
{
    address_space_t *space = g_kernel_space;

    if (next != 0 && next->process != 0 && next->process->space != 0) {
        space = next->process->space;
    }

    if (space != 0) {
        vmm_switch(space);
    }
}

void scheduler_switch(thread_t *next)
{
    GEOS_ASSERT(next != 0);

    cpu_local_t *me = cpu_current();
    thread_t *prev = (thread_t *)(uintptr_t)me->current;

    if (next == prev) {
        /* the common case, and the reason a yield on an idle CPU costs nothing: the
         * queue was empty, the answer is the thread already running, and no stack
         * moves */
        next->state = THREAD_RUNNING;
        return;
    }

    /* the stack top the thread starts at, derived the same way scheduler_init does:
     * one expression, so the two cannot drift */
    const uint64_t top = next->kernel_stack_base + THREAD_KSTACK_SIZE;

    next->state = THREAD_RUNNING;

    /* the five writes of PC-13, in the order the sheet gives them, and interrupted
     * by nothing: current first so that anything reading cpu_local already knows
     * who owns the CPU, then the two hardware copies of the kernel stack -- the TSS
     * one for a Ring 3 entry, the cpu_local one for a syscall -- and only then the
     * switch, whose own two writes (RSP and RIP) complete the handover. */
    me->current = (uint64_t)(uintptr_t)next;
    tss_set_rsp0((cpu_id_t)me->cpu_index, top);
    me->kernel_rsp = top;

    switch_to(&prev->context, &next->context);

    /* reaching here means some later switch came back to this thread, and by then
     * every write above has already been redone on its behalf */
}

/* F-156, added during development. Handing the CPU over for the first, and only the
 * first, time.
 *
 * Every other handover in the kernel leaves a thread and arrives somewhere that already
 * has a context: scheduler_switch saves the caller into the thread it is leaving and
 * restores another thread's. The boot thread has no descriptor, so until this unit
 * existed the only way to start scheduling was for a caller to lend its own frame to a
 * thread descriptor by hand -- which is exactly what the demos did, and exactly what the
 * kernel must not do, because a frame parked in a thread is a thread that can resume
 * into code that has since returned.
 *
 * So this call decides that the boot frame belongs to the idle thread, and lets
 * scheduler_switch do the five writes of PC-13 rather than repeating them here: F-068
 * stays the only place a switch is made correct. Consequences, all intended:
 *
 *   - the idle thread's context becomes the boot stack, so when the scheduler finds
 *     nothing to run it resumes here and the CPU parks in the loop below -- which is what
 *     the sheet says the idle thread is for, and it costs no second stack;
 *   - it therefore never returns to its caller, and GEOS_NORETURN says so;
 *   - preemption is off from the first instruction, because the five writes are only
 *     atomic under that condition (PC-13) and the thread that starts does not inherit the
 *     boot's counter by accident, it inherits zero and is disabled here;
 *   - the space is loaded by F-154 before the switch, so the first instruction the first
 *     thread fetches is already translated by its own tables.
 *
 * Call it once, from the boot thread, after scheduler_init and after the thread is
 * enqueued or dequeued deliberately: a READY thread that is on no queue is not lost here
 * because this function names it. In v1 nothing calls it yet -- the engine process the
 * sheet starts arrives with F-134 -- and that gap is recorded rather than papered over. */
GEOS_NORETURN void scheduler_start_first(thread_t *first)
{
    cpu_local_t *me = cpu_current();

    GEOS_ASSERT(first != 0);
    GEOS_ASSERT(first != (thread_t *)(uintptr_t)me->idle_thread);
    GEOS_ASSERT(me->current == me->idle_thread);

    /* a thread that is not ready is a thread something else still owns; starting it here
     * would run it twice */
    GEOS_ASSERT(first->state == THREAD_READY);

    preempt_disable();

    scheduler_activate(first);
    scheduler_switch(first);

    /* reached only when the scheduler hands the CPU back to the idle thread, whose
     * context now holds this very frame. Nothing to run means stop, and stopping with
     * interrupts off is the only thing an idle CPU owes the machine. */
    for (;;) {
        __asm__ volatile("cli; hlt");
    }
}

void preempt_disable(void)
{
    cpu_local_t *me = cpu_current();

    if (me->preempt_count != UINT32_MAX) {
        me->preempt_count++;
    }
}

void preempt_enable(void)
{
    cpu_local_t *me = cpu_current();

    /* an enable without a matching disable would wrap the counter to four billion
     * and leave the CPU unpreemptible for the life of the machine: ignoring it
     * costs one branch and keeps a mistake local */
    if (me->preempt_count == 0U) {
        return;
    }

    me->preempt_count--;

    if (me->preempt_count == 0U && (me->flags & CPU_FLAG_NEED_RESCHED) != 0U) {
        me->flags &= ~CPU_FLAG_NEED_RESCHED;
        scheduler_yield();
    }
}
