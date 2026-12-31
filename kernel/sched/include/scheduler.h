/* The scheduler: priorities, the runqueue it feeds, and what a switch means.
 *
 * This header holds the pieces F-060 to F-069 need in common -- the context a
 * switch saves, the queue threads block on, and the priority scale -- plus the
 * prototypes of the scheduling units written so far. The context and switch_to
 * come from F-011 and are frozen: nothing below moves them.
 *
 * The scale of the reference sheet (section 3.8) is 128 levels, with
 * PRIO_IDLE 0, PRIO_NORMAL 96, PRIO_ENGINE 127; the same row then says that v1
 * uses a single u64 bitmap with PRIO_ENGINE at 63. Both cannot hold, since 96
 * and 127 do not fit in 64 bits. The structure settles it: runqueue_t is one
 * u64 and sixty four heads, so v1 has sixty four levels. The two non-zero levels
 * follow the proportion the sheet's own note implies, halved: PRIO_NORMAL
 * 96/128 becomes 48/64, and PRIO_ENGINE follows the note to 63. The names are
 * the sheet's, only the numbers are reduced to what the bitmap can address. */

#ifndef GEOS_SCHEDULER_H
#define GEOS_SCHEDULER_H

#include <stddef.h>
#include <stdint.h>

#include "status.h"
#include "types.h"

/* GEOS_NORETURN, for F-156's declaration: the header states that the call does not
 * return, and a caller that ignores it would be a caller with dead code after it */
#include "kernel/port.h"

/* the frozen save area of switch_to: the six callee-saved registers, then the
 * stack pointer, then the return address. 64 bytes, 16 byte aligned so it can
 * sit in a cache line pair without straddling a page. */
typedef struct context {
    uint64_t r15;
    uint64_t r14;
    uint64_t r13;
    uint64_t r12;
    uint64_t rbp;
    uint64_t rbx;
    uint64_t rsp;
    uint64_t rip;
} context_t;

_Static_assert(sizeof(context_t) == 64, "context_t must stay 64 bytes");
_Static_assert(__builtin_offsetof(context_t, rsp) == 48, "context_t rsp must sit at 48");
_Static_assert(__builtin_offsetof(context_t, rip) == 56, "context_t rip must sit at 56");

/* one thread_t exists per thread; a queue only ever holds the pointer, so the
 * tag is enough here and thread.h does not have to be included first */
typedef struct thread thread_t;

/* A set of threads waiting for one event. Linked through thread_t.next, so a
 * thread waits on one queue at a time, which is what lets F-080 and F-081 stay
 * two functions instead of a graph. The sheet says 32 bytes; a pointer, a count
 * and a lock are 16, and nothing in the sheet asks for a field this unit does
 * not need, so the smaller number is the true one. */
typedef struct wait_queue {
    thread_t *head;
    uint32_t count;
    uint32_t lock;
} wait_queue_t;

_Static_assert(sizeof(wait_queue_t) == 16, "wait_queue_t is a pointer, a count and a lock");

/* section 3.8, reduced to the 64 levels a single u64 can address */
#define MAX_PRIORITIES 64U
#define PRIO_IDLE      0U
#define PRIO_NORMAL    48U
#define PRIO_ENGINE    63U

_Static_assert(PRIO_ENGINE < MAX_PRIORITIES, "PRIO_ENGINE has to be addressable");
_Static_assert(PRIO_IDLE < PRIO_NORMAL && PRIO_NORMAL < PRIO_ENGINE, "priority order");

/* a normal thread gets four ticks before the flag is raised; an engine thread
 * gets none, because it is never preempted, it yields (ADR-04) */
#define QUANTUM_TICKS 4U

/* four pages: deep enough for the worst path a syscall can take, and one number
 * that the TSS write and thread_create both derive the stack top from */
#define THREAD_KSTACK_SIZE 16384U

#define MAX_THREADS 64U

/* F-011, RDI is prev and RSI is next, System V. Never inline, never reordered:
 * the compiler must not assume anything about the stack across the call. */
void switch_to(context_t *prev, context_t *next);

/* F-063. Builds the idle thread of one CPU, initialises its runqueue, and leaves
 * preempt_count at zero. Called once per CPU, from the boot path. GEO_E_NOMEM
 * when the thread or its stack cannot be had -- the two allocations this unit
 * makes are the only ones that can fail. */
geos_status_t scheduler_init(cpu_id_t cpu);

/* F-064. Puts the thread on the runqueue of the CPU it is pinned to. A thread
 * whose cpu is not a real CPU goes on the caller's queue: the alternative is
 * dropping it silently, and a thread that exists but never runs is a deadlock
 * nobody can see. */
void scheduler_enqueue(thread_t *thread);

/* F-065. The most urgent runnable thread of this CPU, taken out of its queue, or
 * the idle thread of this CPU when there is nothing to run. Never null once
 * scheduler_init has returned for this CPU. */
thread_t *scheduler_pick_next(void);

/* F-066. One timer tick on the running thread. It decrements the quantum, and when
 * that reaches zero it does nothing but raise CPU_FLAG_NEED_RESCHED: a handler
 * that switched stacks would save a context on a stack the interrupt frame is
 * already using (EP-08). The flag is honoured by preempt_enable, or by the next
 * yield, which is the earliest moment the CPU is not holding a handler's frame.
 * An engine thread is never preempted (ADR-04), so it is not even counted. */
void scheduler_tick(void);

/* F-067. Puts the running thread back at the end of its priority with a fresh
 * quantum and switches immediately. The idle thread is not put back: it is the
 * answer to an empty queue, never an entry in it. */
void scheduler_yield(void);

/* F-068. The one place a CPU changes thread. The five writes -- current, the TSS
 * RSP0, cpu_local.kernel_rsp, and the two the switch itself makes, RSP and RIP --
 * are indissociable (PC-13): between the first and the last, the stack saved is
 * one thread's and the current pointer names another, so nothing may interrupt
 * this. That is also why the TSS is written before the switch and not after: a
 * Ring 3 entry arriving in the window would push its frame onto the stack of the
 * thread that is leaving. */
void scheduler_switch(thread_t *next);

/* F-154, added during development. Loads the address space of the thread that is about to
 * run, so that F-068 keeps exactly the five writes PC-13 counts and no sixth. Call it
 * immediately before scheduler_switch and nowhere else: the three sites that call this
 * pair are the only three that hand over a CPU.
 *
 * A thread with no process runs on the kernel's tables, which is what the idle thread is.
 * F-054 already returns without writing CR3 when the space asked for is the loaded one,
 * so the call is a CR3 read on the common path. */
void scheduler_activate(thread_t *next);

/* F-156, added during development. The first handover of the machine, out of the boot
 * thread and into a thread that has a descriptor.
 *
 * Every other switch leaves a thread and arrives in one; the boot thread is neither, so
 * its frame is given to the idle thread's context and the idle thread becomes the boot
 * stack's owner. That is why the call does not return: when the scheduler finds nothing
 * to run it resumes inside this function and parks the CPU in a halt loop, which is the
 * idle behaviour the sheet asks for and costs no second stack.
 *
 * Called once, from the boot thread, after scheduler_init, with a READY thread that is
 * not the idle thread. Preemption is disabled before the switch, because PC-13's five
 * writes are only atomic under that condition. The space is loaded by F-154 on the way
 * in, so the thread's first fetch is already translated by its own tables.
 *
 * Nothing in v1 calls it yet: the engine process it starts arrives with F-134. */
GEOS_NORETURN void scheduler_start_first(thread_t *first);

/* F-069. Disabling preemption is a counter, not a flag: nesting is normal, and
 * only the decrement that reaches zero may switch. Enabling with the counter
 * already at zero is ignored rather than wrapped, since wrapping would leave the
 * CPU permanently unpreemptible. */
void preempt_disable(void);
void preempt_enable(void);

/* F-066's monotone tick counter (section 7), the clock SYS_CLOCK reads. */
extern uint64_t g_ticks;

#endif /* GEOS_SCHEDULER_H */
