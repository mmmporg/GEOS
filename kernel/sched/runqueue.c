/* The runqueue, in the order the sheet lists it: empty it, push, pop, and the
 * bitmap staying honest in between. */

#include "runqueue.h"

#include <stdint.h>

#include "kernel/assert.h"
#include "kernel/port.h"
#include "thread.h"

void runqueue_init(runqueue_t *queue)
{
    GEOS_ASSERT(queue != 0);

    queue->bitmap = 0;
    queue->count = 0;
    queue->lock = 0;

    for (uint32_t prio = 0; prio < MAX_PRIORITIES; prio++) {
        queue->head[prio] = 0;
    }
}

void runqueue_push(runqueue_t *queue, thread_t *thread)
{
    GEOS_ASSERT(queue != 0);
    GEOS_ASSERT(thread != 0);
    GEOS_ASSERT(thread->priority < MAX_PRIORITIES);

    const uint32_t prio = thread->priority;

    /* append, so that the head stays the oldest and the queue behaves as a round
     * robin rather than a stack; see the contract in runqueue.h */
    thread->next = 0;

    if (queue->head[prio] == 0) {
        queue->head[prio] = thread;
    } else {
        thread_t *tail = queue->head[prio];

        while (tail->next != 0) {
            tail = tail->next;
        }

        tail->next = thread;
    }

    queue->bitmap |= GEOS_BIT(prio);
    queue->count++;
}

thread_t *runqueue_pop_highest(runqueue_t *queue)
{
    GEOS_ASSERT(queue != 0);

    if (queue->count == 0U) {
        GEOS_ASSERT(queue->bitmap == 0);
        return 0;
    }

    GEOS_ASSERT(queue->bitmap != 0);

    /* the highest set bit, which is the most urgent priority that has anybody
     * waiting: one instruction on the machine, a builtin here */
    const uint32_t prio = 63U - (uint32_t)__builtin_clzll(queue->bitmap);

    thread_t *thread = queue->head[prio];
    GEOS_ASSERT(thread != 0);

    queue->head[prio] = thread->next;
    thread->next = 0;
    queue->count--;

    /* the bit goes out with the last thread of that priority, in the same
     * critical section, so the bitmap can never promise a list that is empty */
    if (queue->head[prio] == 0) {
        queue->bitmap &= ~GEOS_BIT(prio);
    }

    return thread;
}
