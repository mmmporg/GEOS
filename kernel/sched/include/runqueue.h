/* The per CPU runqueue: sixty four priority lists and one bitmap that says which
 * of them are not empty.
 *
 * The whole point of the structure is that choosing what runs next is one `bsr`
 * and a pointer bump, so the bitmap is not a convenience, it is the index. A
 * list that becomes empty clears its bit in the same breath, which is what keeps
 * the two representations from disagreeing.
 *
 * Sizes. The sheet gives 528 bytes, 64 byte aligned: 8 of bitmap, 512 of heads,
 * 4 of count, 4 of lock. That is the extent of the fields, and it is what this
 * header asserts field by field. Aligning the object to 64 bytes then rounds
 * sizeof up to 576, which is the number the linker will actually reserve; 528 is
 * not a multiple of 64, so the two figures cannot be the same number. The
 * assertion on the fields is the one that matters, since that is the layout the
 * scheduler reads. */

#ifndef GEOS_SCHED_RUNQUEUE_H
#define GEOS_SCHED_RUNQUEUE_H

#include <stddef.h>
#include <stdint.h>

#include "scheduler.h"

typedef struct __attribute__((aligned(64))) runqueue {
    uint64_t bitmap;                 /* 0   one bit per non empty priority */
    thread_t *head[MAX_PRIORITIES];  /* 8   the list of each priority */
    uint32_t count;                  /* 520 threads in the queue, all priorities */
    uint32_t lock;                   /* 524 ticket lock, held across a push or a pop */
    uint8_t pad[48];                 /* 528 what the cache line alignment adds */
} runqueue_t;

_Static_assert(offsetof(runqueue_t, bitmap) == 0, "runqueue bitmap");
_Static_assert(offsetof(runqueue_t, head) == 8, "runqueue heads");
_Static_assert(offsetof(runqueue_t, count) == 520, "runqueue count");
_Static_assert(offsetof(runqueue_t, lock) == 524, "runqueue lock");
_Static_assert(sizeof(runqueue_t) == 576, "runqueue is 528 bytes rounded to a cache line");

/* One runqueue per CPU, owned by the scheduler (section 7). Declared here rather
 * than in scheduler.h because this is the header that has the complete type. */
extern runqueue_t g_runqueues[];

/* F-060. Empty, and able to be emptied: every bit clear, every head null, the
 * count at zero, the lock free. Boot context, so no lock is taken here. */
void runqueue_init(runqueue_t *queue);

/* F-061. Appends the thread to the list of its priority and raises that
 * priority's bit.
 *
 * The sheet says "insertion en tete de la priorite". Read as insertion at the
 * head of the list, that makes the list a stack, and F-062 pops the head, so the
 * thread that just ran -- which F-067 puts back at the head -- would be chosen
 * again for ever and every other thread of that priority would starve. F-065
 * promises a round robin at equal priority, and a FIFO is the only ordering that
 * keeps that promise: the head is the oldest, the tail is what a push appends to.
 * So the push appends, and the walk it costs is bounded by MAX_THREADS. */
void runqueue_push(runqueue_t *queue, thread_t *thread);

/* F-062. The thread of the highest non empty priority, removed from the list.
 * Null when the queue is empty -- the caller decides that the idle thread runs,
 * because only it knows which CPU it is on. */
thread_t *runqueue_pop_highest(runqueue_t *queue);

#endif /* GEOS_SCHED_RUNQUEUE_H */
