/* F-078 to F-081, the four operations a thread has besides existing.
 *
 * One thing these four share, and it is the reason they are one file: every one of
 * them changes both the bookkeeping of the thread and the state of the CPU it runs on,
 * and the two changes have to agree. A thread marked READY but absent from a runqueue
 * is lost; a thread on a queue while blocked runs twice. So the two writes are always
 * adjacent, and each unit says which of them may be interrupted. */

#include "thread.h"

#include "cpu_local.h"
#include "heap.h"
#include "kernel/assert.h"
#include "kernel/port.h"
#include "process.h"
#include "scheduler.h"
#include "vmm.h"

uint32_t g_next_tid = 1U;

/* the machine wide registry, so that a thread can be found without walking every
 * runqueue: F-076 iterates its own list, but a debugger and the end of a module want
 * "every thread that exists", and the runqueues only hold the runnable ones */
thread_t *g_threads[MAX_THREADS];
uint32_t g_thread_count;

static void thread_zero(void *block, uint64_t size)
{
    /* volatile, and not for the compiler's sake: kmalloc hands back blocks that are
     * eight bytes past a sixteen byte boundary (HEAP_SEED_OFFSET), so a thread_t is not
     * 64 byte aligned no matter what its type says. A vectorised zeroing would then use
     * movaps on an address that is not aligned and take a #GP before the thread exists.
     * Byte at a time through a volatile pointer cannot be widened. */
    volatile uint8_t *bytes = (volatile uint8_t *)block;

    for (uint64_t i = 0; i < size; i++) {
        bytes[i] = 0U;
    }
}

thread_t *thread_create(struct process *process, uint64_t entry, uint64_t stack_top, uint8_t priority)
{
    if (process == 0 || entry == 0) {
        return 0;
    }

    /* a thread is born runnable, so it is born into a queue: the priority has to be one
     * the bitmap can hold. The kernel stack is allocated below rather than accepted from
     * the caller, because a thread that owns its stack is the only way kfree can be sure
     * the block it frees is the block this thread ran on. stack_top is therefore the
     * *user* stack, and which values of it are legal is decided with the entry point. */
    if (priority >= MAX_PRIORITIES) {
        return 0;
    }

    /* F-153. A thread whose entry point lives in the user half is started through the
     * trampoline: thread_enter_ring3 takes the entry and the user stack off the kernel
     * stack and hands them to enter_ring3_iretq, so the first instruction this thread
     * executes is already at CPL 3. Two consequences, and both are refusals here rather
     * than faults later: a user thread needs a user stack the caller names (v1 has no
     * image loader that would give it one), and a kernel thread must not name one,
     * because nothing would ever read it. */
    const geo_bool_t user_entry = (entry < KERNEL_BASE) ? GEO_TRUE : GEO_FALSE;

    if (user_entry == GEO_TRUE) {
        if (stack_top == 0U || stack_top > USER_ADDR_MAX || (stack_top & 0xFULL) != 0U) {
            return 0;
        }
    } else if (stack_top != 0U) {
        return 0;
    }

    /* The descriptor is 64 byte aligned by type (ET-08: one thread per cache line, so
     * that two CPUs switching two threads never share a line), and kmalloc cannot
     * promise that -- its payloads sit eight bytes past a sixteen byte boundary. The
     * block is therefore taken with slack and the aligned address used, with the raw
     * pointer stored in the eight bytes just below it: the only place a reader cannot
     * confuse with a field, and where a future reaper finds what to give back.
     *
     * This is not bookkeeping for its own sake. With the type lying about its alignment,
     * gcc merges two adjacent zero stores into a movaps on a 16 byte boundary the
     * address does not have, and the demo took a #GP inside thread_create before a
     * single thread existed. */
    uint8_t *thread_raw = (uint8_t *)kmalloc(sizeof(thread_t) + 64U);

    if (thread_raw == 0) {
        return 0;
    }

    uint64_t thread_align = GEOS_ALIGN_UP((uint64_t)(uintptr_t)thread_raw, 64U);

    /* The word just below the descriptor is where the raw block is kept, and it is only
     * free when the alignment actually moved the pointer. A payload that is already 64
     * byte aligned would put that word at payload - 8, which is the heap block's own
     * `next` field: the descriptor would land on its header and the free list would be
     * overwritten with a pointer into the heap. The descriptor is therefore moved one
     * cache line up in that case -- the slack is 64 bytes and one line is what it costs. */
    if (thread_align == (uint64_t)(uintptr_t)thread_raw) {
        thread_align += 64U;
    }

    ((uint64_t *)(uintptr_t)thread_align)[-1] = (uint64_t)(uintptr_t)thread_raw;

    thread_t *thread = (thread_t *)(uintptr_t)thread_align;

    thread_zero(thread, sizeof(thread_t));

    uint64_t stack = (uint64_t)(uintptr_t)kmalloc(THREAD_KSTACK_SIZE);

    if (stack == 0) {
        kfree((void *)(uintptr_t)thread_raw);
        return 0;
    }

    /* the FPU area is 512 bytes and must be 64 byte aligned (ET-08), which a 16 byte
     * heap does not promise: the block is taken with room to spare and the aligned
     * address is kept, the raw block being recoverable because it is what kmalloc
     * returned and what kfree will be given back */
    uint8_t *fpu_raw = (uint8_t *)kmalloc(512U + 64U);

    if (fpu_raw == 0) {
        kfree((void *)(uintptr_t)stack);
        kfree((void *)(uintptr_t)thread_raw);
        return 0;
    }

    uint64_t fpu = GEOS_ALIGN_UP((uint64_t)(uintptr_t)fpu_raw, 64U);

    thread_zero((void *)(uintptr_t)fpu, 512U);

    thread->tid = __atomic_fetch_add(&g_next_tid, 1U, __ATOMIC_RELAXED);
    thread->state = THREAD_READY;
    thread->priority = priority;
    thread->quantum = QUANTUM_TICKS;
    thread->cpu = cpu_current()->cpu_index;
    thread->process = process;
    thread->kernel_stack_base = stack;
    thread->kernel_rsp_saved = stack + THREAD_KSTACK_SIZE;
    thread->user_rsp = (user_entry == GEO_TRUE) ? stack_top : 0U;
    thread->fpu_area = fpu;
    thread->next = 0;
    thread->wait_queue = 0;
    thread->process_next = 0;

    for (uint64_t i = 0; i < sizeof(context_t) / sizeof(uint64_t); i++) {
        ((uint64_t *)&thread->context)[i] = 0U;
    }

    /* The two fields that make a fresh context a context, and the one number the sheet
     * cannot answer: switch_to writes the return address at [rsp] and then pops it, so
     * the initial RSP has to sit one slot below the top, and one slot below *that* for
     * a C entry point, which is entered as if through a call and therefore expects RSP
     * to be 8 mod 16. stack top - 16 gives exactly that: the ret leaves RSP at
     * top - 8, where a function body expects to find itself.
     *
     * The sheet says the top itself. F-068's demo used top - 8, which works for a hand
     * written trampoline that never touches the stack; the first C thread to run would
     * have faulted on its first aligned move. */
    uint64_t top = stack + THREAD_KSTACK_SIZE;

    if (user_entry == GEO_TRUE) {
        /* two words at the top of the kernel stack, and one empty slot under them for the
         * switch's ret: switch_to writes RIP into [RSP] and then pops it, so a context
         * whose RSP points three slots below the top wakes up with RSP on the entry point
         * and the two words still in memory for thread_enter_ring3 to pop. No alignment
         * is owed here because the trampoline is hand written; anything else would be,
         * and that is why a kernel entry keeps the two slot margin below. */
        uint64_t *start = (uint64_t *)(uintptr_t)(top - 16U);

        start[0] = entry;
        start[1] = stack_top;

        thread->context.rsp = top - 24U;
        thread->context.rip = (uint64_t)(uintptr_t)thread_enter_ring3;
    } else {
        thread->context.rsp = top - 16U;
        thread->context.rip = entry;
    }

    /* the registry first, then the process list, then the runqueue: a failure after
     * this point is impossible, so the order only has to be the one that leaves a
     * reader of either list with a consistent answer */
    for (uint32_t i = 0; i < MAX_THREADS; i++) {
        if (g_threads[i] == 0) {
            g_threads[i] = thread;
            __atomic_fetch_add(&g_thread_count, 1U, __ATOMIC_RELEASE);
            break;
        }
    }

    thread->process_next = process->threads;
    process->threads = thread;
    __atomic_fetch_add(&process->thread_count, 1U, __ATOMIC_RELAXED);

    scheduler_enqueue(thread);

    return thread;
}

void thread_exit(void)
{
    cpu_local_t *me = cpu_current();
    thread_t *current = (thread_t *)(uintptr_t)me->current;

    if (current == 0) {
        return;
    }

    if (current == (thread_t *)(uintptr_t)me->idle_thread) {
        /* the idle thread has no life to end: it is the CPU's own fallback and the
         * kernel would have nothing to run on that core if it went away */
        return;
    }

    current->state = THREAD_ZOMBIE;

    /* not scheduler_yield: a yield puts the caller back on its queue, and the whole
     * point of exiting is not to be put back. The switch chooses the next thread
     * directly, and this one is never named by a pick again. F-154 first, because the
     * thread that is leaving may own the space being left. */
    thread_t *next = scheduler_pick_next();

    scheduler_activate(next);
    scheduler_switch(next);

    /* unreachable unless something on another CPU woken this thread by mistake, which
     * would be a scheduler bug rather than a thread bug: stop with a name instead of
     * returning into a stack that is about to be reused */
    for (;;) {
        __asm__ volatile("cli; hlt");
    }
}

static void wait_queue_push(wait_queue_t *queue, thread_t *thread)
{
    /* the queue is LIFO through thread->next, which is free here: a blocked thread is
     * on no runqueue, so the two links cannot both be live */
    thread->next = queue->head;
    queue->head = thread;
    __atomic_fetch_add(&queue->count, 1U, __ATOMIC_RELEASE);
}

static void wait_queue_remove(wait_queue_t *queue, thread_t *thread)
{
    thread_t **link = &queue->head;

    while (*link != 0) {
        if (*link == thread) {
            *link = thread->next;
            thread->next = 0;
            __atomic_fetch_sub(&queue->count, 1U, __ATOMIC_RELEASE);
            return;
        }

        link = &(*link)->next;
    }
}

void thread_block(wait_queue_t *queue)
{
    if (queue == 0) {
        return;
    }

    cpu_local_t *me = cpu_current();
    thread_t *current = (thread_t *)(uintptr_t)me->current;

    if (current == 0 || current == (thread_t *)(uintptr_t)me->idle_thread) {
        return;
    }

    /* PRE-*: preemption is already off, the sheet says so, because the state and the
     * queue have to be consistent before anyone else may look at either */
    GEOS_ASSERT(me->preempt_count > 0U);

    current->state = THREAD_BLOCKED;
    current->wait_queue = queue;
    wait_queue_push(queue, current);

    /* F-154 before the switch: the thread being resumed may belong to another process,
     * and its first instruction may touch a page this CPU has no business translating */
    thread_t *next = scheduler_pick_next();

    scheduler_activate(next);
    scheduler_switch(next);

    /* here when some thread_wake has put this one back on a runqueue and the scheduler
     * has chosen it again; the wake already cleared the fields */
}

void thread_wake(thread_t *thread)
{
    if (thread == 0) {
        return;
    }

    /* waking a thread that is not blocked would put a running or a dead thread back on
     * a queue: the first double-runs, the second resurrects. A caller bug, and one that
     * is not survivable here. */
    GEOS_ASSERT(thread->state == THREAD_BLOCKED);

    wait_queue_t *queue = thread->wait_queue;

    if (queue != 0) {
        wait_queue_remove(queue, thread);
    }

    thread->wait_queue = 0;
    thread->state = THREAD_READY;

    scheduler_enqueue(thread);
}
