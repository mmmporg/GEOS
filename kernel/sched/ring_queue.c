/* The ring in one writer and one reader, with the two barriers that make the
 * payload visible before the index that announces it. */

#include "ring_queue.h"

#include <stdint.h>

#include "status.h"

/* no libc in a kernel, and the copy is at most elem_size bytes, so a byte loop is
 * both the correct thing and the cheap one at these sizes */
static void ring_copy(void *dst, const void *src, uint32_t len)
{
    uint8_t *out = (uint8_t *)dst;
    const uint8_t *in = (const uint8_t *)src;

    for (uint32_t i = 0; i < len; i++) {
        out[i] = in[i];
    }
}

geos_status_t ring_queue_init(ring_queue_t *queue, void *buffer, uint32_t capacity, uint16_t elem_size)
{
    if (queue == 0 || buffer == 0 || capacity == 0U || elem_size == 0U) {
        return GEO_E_INVAL;
    }

    if ((capacity & (capacity - 1U)) != 0U) {
        return GEO_E_INVAL;
    }

    queue->buffer = buffer;
    queue->capacity = capacity;
    queue->mask = capacity - 1U;
    queue->head = 0;
    queue->tail = 0;
    queue->elem_size = elem_size;
    queue->flags = 0;

    return GEO_OK;
}

geo_bool_t ring_queue_push(ring_queue_t *queue, const void *item)
{
    if (queue == 0 || item == 0) {
        return GEO_FALSE;
    }

    const uint32_t head = __atomic_load_n(&queue->head, __ATOMIC_RELAXED);
    /* the consumer's index is the only thing that frees space, and reading it
     * with acquire means the slots it released are already readable here */
    const uint32_t tail = __atomic_load_n(&queue->tail, __ATOMIC_ACQUIRE);

    if (head - tail >= queue->capacity) {
        return GEO_FALSE;
    }

    uint8_t *slot = (uint8_t *)queue->buffer + (uint64_t)(head & queue->mask) * queue->elem_size;
    ring_copy(slot, item, queue->elem_size);

    /* the payload first, the index after: a consumer that sees the new head is
     * then guaranteed to see the bytes it names */
    __atomic_store_n(&queue->head, head + 1U, __ATOMIC_RELEASE);

    return GEO_TRUE;
}

geo_bool_t ring_queue_pop(ring_queue_t *queue, void *out)
{
    if (queue == 0 || out == 0) {
        return GEO_FALSE;
    }

    const uint32_t tail = __atomic_load_n(&queue->tail, __ATOMIC_RELAXED);
    const uint32_t head = __atomic_load_n(&queue->head, __ATOMIC_ACQUIRE);

    if (tail == head) {
        return GEO_FALSE;
    }

    const uint8_t *slot = (const uint8_t *)queue->buffer + (uint64_t)(tail & queue->mask) * queue->elem_size;
    ring_copy(out, slot, queue->elem_size);

    /* released so that the producer, which reads tail with acquire, cannot reuse
     * this slot before the copy above has finished */
    __atomic_store_n(&queue->tail, tail + 1U, __ATOMIC_RELEASE);

    return GEO_TRUE;
}
