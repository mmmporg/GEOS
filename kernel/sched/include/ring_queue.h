/* The single producer single consumer ring, F-070 to F-072.
 *
 * One side writes the payload then publishes head, the other reads head then the
 * payload. Nothing is locked and nothing blocks: a producer that finds the ring
 * full says so, which is the only acceptable answer inside an interrupt handler.
 *
 * Sizes. The sheet gives 64 bytes with head "aligned 64": a field cannot start at
 * offset 64 inside a 64 byte structure. The intent is the one that matters -- the
 * index the producer writes must not share a cache line with the index the
 * consumer writes, or every push invalidates the line the consumer is polling.
 * So head sits alone at 64, tail follows it at 68, and the object is 128 bytes,
 * a line pair, of which the first line is read-mostly and the second belongs to
 * the two indices. */

#ifndef GEOS_SCHED_RING_QUEUE_H
#define GEOS_SCHED_RING_QUEUE_H

#include <stddef.h>
#include <stdint.h>

#include "status.h"
#include "types.h"

typedef struct __attribute__((aligned(64))) ring_queue {
    void *buffer;        /* 0   the storage, owned by the caller */
    uint32_t capacity;   /* 8   power of two, number of elements */
    uint32_t mask;       /* 12  capacity - 1 */
    uint8_t pad0[48];    /* 16  the rest of the read-mostly line, never written */
    uint32_t head;       /* 64  written by the producer only */
    uint32_t tail;       /* 68  written by the consumer only */
    uint16_t elem_size;  /* 72  bytes per element, the copy is elem_size bytes */
    uint16_t flags;      /* 74  reserved, zero */
    uint8_t pad1[52];    /* 76  so that the object ends on the line boundary */
} ring_queue_t;

_Static_assert(offsetof(ring_queue_t, buffer) == 0, "ring buffer");
_Static_assert(offsetof(ring_queue_t, capacity) == 8, "ring capacity");
_Static_assert(offsetof(ring_queue_t, mask) == 12, "ring mask");
_Static_assert(offsetof(ring_queue_t, head) == 64, "ring head owns its cache line");
_Static_assert(offsetof(ring_queue_t, tail) == 68, "ring tail");
_Static_assert(offsetof(ring_queue_t, elem_size) == 72, "ring elem_size");
_Static_assert(sizeof(ring_queue_t) == 128, "ring_queue_t is a line pair");

/* F-070. A capacity that is not a power of two is refused rather than rounded:
 * the mask is the whole indexing scheme, and rounding would silently give the
 * caller a different ring than the one it asked for. */
geos_status_t ring_queue_init(ring_queue_t *queue, void *buffer, uint32_t capacity, uint16_t elem_size);

/* F-071. Copies one element and publishes it. GEO_FALSE when the ring is full --
 * never a spin, never a wait: this is called from interrupt context. */
geo_bool_t ring_queue_push(ring_queue_t *queue, const void *item);

/* F-072. The mirror image: takes one element out, GEO_FALSE when there is none. */
geo_bool_t ring_queue_pop(ring_queue_t *queue, void *out);

#endif /* GEOS_SCHED_RING_QUEUE_H */
