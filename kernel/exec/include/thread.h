/* The thread, the unit the scheduler moves.
 *
 * Not one function of this file exists yet -- thread_create is F-078 -- but the
 * structure cannot wait for it: the runqueue stores thread pointers and reads
 * priority and next (F-061), so the type has to be fixed before the first queue
 * is written. Field order is the order of the reference sheet, section 2.3.
 *
 * Layout notes, because two numbers of the sheet cannot both be honoured:
 *
 *   the sheet gives 128 bytes with the context at 48. The nine fields it lists
 *   need 144: 0 tid, 4 state, 8 priority, 9 pad, 12 quantum, 16 cpu, 24 process,
 *   32 kernel_stack_base, 40 kernel_rsp_saved, 48 context (64 bytes, 16 byte
 *   aligned as it must be for switch_to), 112 next, 120 wait_queue, 128 user_rsp,
 *   136 fpu_area. So the context stays where the sheet puts it, and the size is
 *   144 rather than 128 -- 128 would require dropping two fields.
 *
 *   the 64-byte alignment of the sheet then rounds the object to 192. That costs
 *   nothing worth counting: one thread per worker, thirty two of them at most in
 *   v1, so the alignment is kept rather than argued with.
 *
 * The hot half is what matters and it is where the sheet wants it: state,
 * priority, quantum and the whole saved context live inside the first 128 bytes,
 * which is the cache line pair a switch touches and nothing else does. */

#ifndef GEOS_EXEC_THREAD_H
#define GEOS_EXEC_THREAD_H

#include <stddef.h>
#include <stdint.h>

#include "scheduler.h"
#include "types.h"

/* The states the sheet names in prose (F-078 READY, F-079 ZOMBIE, F-080
 * BLOCKED). The numbers are ours because the sheet does not give any, and they
 * are ordered by what a state transition looks like: a thread is born READY,
 * becomes RUNNING for as long as it holds the CPU, and leaves through BLOCKED or
 * ZOMBIE and never comes back from the last one. */
#define THREAD_READY   0U
#define THREAD_RUNNING 1U
#define THREAD_BLOCKED 2U
#define THREAD_ZOMBIE  3U

/* the process the thread belongs to, defined by F-076; only the pointer is used
 * here, so the tag is enough and the two headers do not include each other */
struct process;

typedef struct __attribute__((aligned(64))) thread {
    uint32_t tid;               /* 0   identity, unique for the life of the kernel */
    uint32_t state;             /* 4   THREAD_* */
    uint8_t priority;           /* 8   0 .. MAX_PRIORITIES-1, higher wins */
    uint8_t pad[3];             /* 9   so that quantum stays 4 byte aligned */
    uint32_t quantum;           /* 12  ticks left before NEED_RESCHED */
    cpu_id_t cpu;               /* 16  affinity: the runqueue that owns it */
    uint8_t pad2[3];            /* 17 */
    struct process *process;    /* 24  never null once F-076 exists */
    uint64_t kernel_stack_base; /* 32  base of the 16 KiB kernel stack */
    uint64_t kernel_rsp_saved;  /* 40  RSP to reload when the thread is resumed */
    context_t context;          /* 48  exactly what switch_to saves */
    struct thread *next;        /* 112 the runqueue link, owned by the queue */
    wait_queue_t *wait_queue;   /* 120 the queue this thread blocks on, if any */
    uint64_t user_rsp;          /* 128 Ring 3 stack pointer, 0 for a kernel thread */
    uint64_t fpu_area;          /* 136 512 byte area, 64 byte aligned */
    struct thread *process_next; /* 144 the link inside its process, owned by F-076 */
} thread_t;

/* every offset above, so that no field can move without this file failing to
 * compile: the runqueue and, later, the assembly of the switch read them */
_Static_assert(offsetof(thread_t, tid) == 0, "thread tid");
_Static_assert(offsetof(thread_t, state) == 4, "thread state");
_Static_assert(offsetof(thread_t, priority) == 8, "thread priority");
_Static_assert(offsetof(thread_t, quantum) == 12, "thread quantum");
_Static_assert(offsetof(thread_t, cpu) == 16, "thread cpu");
_Static_assert(offsetof(thread_t, process) == 24, "thread process");
_Static_assert(offsetof(thread_t, kernel_stack_base) == 32, "thread kernel_stack_base");
_Static_assert(offsetof(thread_t, kernel_rsp_saved) == 40, "thread kernel_rsp_saved");
_Static_assert(offsetof(thread_t, context) == 48, "thread context");
_Static_assert(offsetof(thread_t, next) == 112, "thread next");
_Static_assert(offsetof(thread_t, wait_queue) == 120, "thread wait_queue");
_Static_assert(offsetof(thread_t, user_rsp) == 128, "thread user_rsp");
_Static_assert(offsetof(thread_t, fpu_area) == 136, "thread fpu_area");
/* the sixteenth field, and the reason the sheet's 144 becomes 152: a thread is on two
 * lists at once -- its runqueue, through `next`, owned by F-061, and its process,
 * through this one, owned by F-076. Sharing one link is what would break the moment a
 * blocked thread is also a member of a process, which is the normal case. The 64 byte
 * alignment still rounds the object to 192, so nothing else in the layout moves. */
_Static_assert(offsetof(thread_t, process_next) == 144, "thread process_next");
_Static_assert(sizeof(thread_t) == 192, "thread_t is 152 bytes of fields, 64 byte aligned");
_Static_assert(sizeof(context_t) % 16 == 0, "switch_to needs a 16 byte context");

/* F-078.
 *
 * A thread with a 16 KiB kernel stack, a 512 byte FPU area aligned 64, and a context
 * that has never been switched out of: only two of its eight words are written, which
 * is all switch_to needs to start one.
 *
 * Born READY and therefore queued at once -- a READY thread that is on no runqueue is
 * a thread nothing will ever pick. The caller does not have to enqueue it.
 *
 * Refused with null, without leaking: no process or a zero entry, a priority the
 * bitmap cannot hold, a user entry whose stack_top is zero, above USER_ADDR_MAX or not
 * 16 byte aligned, and a kernel entry that names a stack_top at all (the kernel stack is
 * allocated by this function so that the block freed later is provably the one the
 * thread ran on -- the sheet's parameter is kept and answered rather than ignored).
 *
 * F-153, added during development and absent from every version of the sheet: a user
 * entry point is no longer refused. thread_enter_ring3, hand written next to F-009,
 * takes the entry and the user stack off the top of the kernel stack and iretq's into
 * them, so the thread's first instruction already runs at CPL 3. That is what user_rsp
 * here is for: it is where the trampoline starts the thread, and the only reason a
 * Ring 3 thread needs nothing else from this structure.
 *
 * Returns null when the descriptor, the stack or the FPU area cannot be allocated,
 * with everything already taken given back. */
thread_t *thread_create(struct process *process, uint64_t entry, uint64_t stack_top, uint8_t priority);

/* F-079.
 *
 * Ends the running thread: ZOMBIE, then straight to the switch, never through
 * scheduler_yield -- a yield puts the caller back on its queue and that is exactly
 * what exiting must not do. Never returns: a ZOMBIE thread is never picked again, so
 * anything that resumed it would be a scheduler bug, and the loop at the end exists to
 * make that a stop rather than a jump into a reused stack.
 *
 * The kernel stack and the FPU area are not given back here: they belong to the thread
 * that is still using them while it runs this function. Reclaiming them is the job of
 * whatever reaps the ZOMBIE, which v1 does not have. */
void thread_exit(void);

/* F-080.
 *
 * Blocks the running thread on `queue` and switches away. Pre: preemption is off (the
 * sheet's precondition, asserted): the thread's state, the queue's head and the
 * queue's count have to agree before another CPU may look at any of them.
 *
 * Returns when something has woken this thread and the scheduler has chosen it again,
 * which is why it can be used as a plain "wait here". */
void thread_block(wait_queue_t *queue);

/* F-081.
 *
 * Wakes a blocked thread: out of its queue, READY, and enqueued. Only a BLOCKED thread
 * may be woken; anything else is a GEOS_ASSERT, because waking a runnable thread
 * double-runs it and waking a ZOMBIE resurrects it. */
void thread_wake(thread_t *thread);

/* F-153, added during development. Declared here because thread_create (C, this module)
 * is the only writer of a context that starts at Ring 3, and because the demo reads it
 * to check the slot it was given. void, no arguments: everything it needs is on the
 * kernel stack it was entered with. Never returns. */
void thread_enter_ring3(void);

/* the registry, published for F-076's iteration and for the demo. Written only here. */
extern thread_t *g_threads[MAX_THREADS];
extern uint32_t g_thread_count;
extern uint32_t g_next_tid;

#endif /* GEOS_EXEC_THREAD_H */
