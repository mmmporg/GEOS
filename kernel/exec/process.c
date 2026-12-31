/* F-076 and F-077, the lifetime of a process.
 *
 * Both units are short and both are about what is left behind: a process that is
 * created owns a space, and a process that exits has to give every one of its holders
 * a reason to stop waiting before it takes that space away. */

#include "process.h"

#include "cpu_local.h"
#include "heap.h"
#include "thread.h"
#include "scheduler.h"

process_t *g_process_table[MAX_PROCESSES];
uint32_t g_process_count;
uint32_t g_next_pid = 1U;
process_t *g_engine_process;

process_t *process_current(void)
{
    cpu_local_t *me = cpu_current();

    if (me == 0) {
        return 0;
    }

    thread_t *current = (thread_t *)(uintptr_t)me->current;

    if (current == 0) {
        return 0;
    }

    return current->process;
}

process_t *process_create(uint64_t entry)
{
    /* the entry has to be addressable from Ring 3 or the first thread of this process
     * will fault on its first instruction, and that is worth refusing here where the
     * caller still knows what it asked for */
    if (entry == 0 || entry > USER_ADDR_MAX) {
        return 0;
    }

    /* full is a refusal and not a new slot: the table is the registry, and a process
     * that cannot be found by process_exit is a leak with a pid */
    if (g_process_count >= MAX_PROCESSES) {
        return 0;
    }

    address_space_t *space = vmm_new_space();

    if (space == 0) {
        return 0;
    }

    process_t *process = (process_t *)kmalloc(sizeof(process_t));

    if (process == 0) {
        vmm_destroy_space(space);
        return 0;
    }

    /* volatile for the same reason as in thread.c: the heap gives blocks that are not
     * 16 byte aligned, and a vectorised loop would fault on movaps */
    volatile uint8_t *bytes = (volatile uint8_t *)process;

    for (uint64_t i = 0; i < sizeof(process_t); i++) {
        bytes[i] = 0U;
    }

    process->pid = __atomic_fetch_add(&g_next_pid, 1U, __ATOMIC_RELAXED);
    process->state = PROCESS_READY;
    process->space = space;
    process->threads = 0;
    process->thread_count = 0U;
    process->exit_code = 0;
    process->refcount = 1U;
    process->lock = 0U;
    process->entry = entry;

    for (uint32_t i = 0; i < MAX_PROCESSES; i++) {
        if (g_process_table[i] == 0) {
            g_process_table[i] = process;
            __atomic_fetch_add(&g_process_count, 1U, __ATOMIC_RELEASE);
            return process;
        }
    }

    /* unreachable: the count was checked above, and the two are written together. Kept
     * as a real undo rather than an assertion, so that a future second writer of the
     * table cannot turn this into a leak */
    kfree(process);
    vmm_destroy_space(space);
    return 0;
}

geos_status_t process_destroy(process_t *process)
{
    if (process == 0) {
        return GEO_E_INVAL;
    }

    /* a process that is still meant to run is not a process to free: this call is the
     * teardown of something that has already ended, not an abort */
    if (process->state != PROCESS_EXITED && process->state != PROCESS_ZOMBIE) {
        return GEO_E_BUSY;
    }

    /* v1 hands every process exactly one reference, at creation, and nothing else takes
     * one; a count above one is a holder the kernel cannot see, and freeing under it is
     * the bug this whole file exists to avoid */
    if (process->refcount != 1U) {
        return GEO_E_BUSY;
    }

    /* detach first, and for a reason that was only visible once the scheduler loaded a
     * space per thread: scheduler_activate reads next->process->space, so a thread left
     * pointing at a freed descriptor would read freed memory on its next switch. Detached,
     * it runs on the kernel's tables, and a thread that then touches its own pages faults
     * on a page that is gone -- which is the truth about it */
    thread_t *thread = process->threads;

    while (thread != 0) {
        thread_t *next = thread->process_next;

        thread->process = 0;
        thread->process_next = 0;
        thread = next;
    }

    process->threads = 0;
    process->thread_count = 0U;

    for (uint32_t i = 0; i < MAX_PROCESSES; i++) {
        if (g_process_table[i] == process) {
            g_process_table[i] = 0;
            __atomic_fetch_sub(&g_process_count, 1U, __ATOMIC_RELEASE);
            break;
        }
    }

    if (g_engine_process == process) {
        g_engine_process = 0;
    }

    /* the space is read out before the descriptor goes, because it is reached through it */
    address_space_t *space = process->space;

    process->space = 0;

    kfree(process);

    /* last: the destroy drops this process's reference, and only tears the tables down
     * when no other holder is left (F-047) */
    vmm_destroy_space(space);

    return GEO_OK;
}

void process_exit(int32_t code)
{
    process_t *process = process_current();

    if (process == 0) {
        return;
    }

    process->state = PROCESS_EXITED;
    process->exit_code = code;

    /* every blocked thread of this process is woken before the space goes, so that
     * each one gets to run once more and reach its own exit. A thread is woken outside
     * the walk, because thread_wake links it into a runqueue and that is the list we
     * are walking. */
    for (;;) {
        thread_t *blocked = 0;

        for (thread_t *t = process->threads; t != 0; t = t->process_next) {
            if (t->state == THREAD_BLOCKED) {
                blocked = t;
                break;
            }
        }

        if (blocked == 0) {
            break;
        }

        thread_wake(blocked);
    }

    /* F-155 owns the teardown now: the state above says EXITED, which is its first
     * precondition. A refusal would mean a second holder, and then this process stays in
     * the table as a zombie for that holder to free -- not a leak this function can fix
     * without knowing who the holder is. */
    (void)process_destroy(process);
}
