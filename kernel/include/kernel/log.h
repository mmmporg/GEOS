/* The panic trace ring.
 * A ring of bytes written by log_push (F-039) and read once, by
 * serial_panic_dump (F-018), when the kernel is already dying. It is a byte ring
 * and not a record ring on purpose: the last thing a dying kernel needs is a
 * formatter that can fault.
 *
 * head is the count of bytes ever written, never reset. The byte at position p
 * lives at g_log_ring[p & (LOG_RING_SIZE - 1)], so the newest bytes are always
 * the ones immediately before head and an old byte is overwritten rather than
 * the ring being shifted. That is why the size is a power of two. */

#ifndef GEOS_KERNEL_LOG_H
#define GEOS_KERNEL_LOG_H

#include <stdint.h>

/* the contract fixes this at 64 KiB */
#define LOG_RING_SIZE 65536

_Static_assert((LOG_RING_SIZE & (LOG_RING_SIZE - 1)) == 0,
               "LOG_RING_SIZE must be a power of two, the index is a mask");
_Static_assert(LOG_RING_SIZE >= 4096,
               "a ring smaller than a few pages would lose the boot trace");

/* storage, defined in kernel_main.c next to the boot sequence it traces */
extern char g_log_ring[LOG_RING_SIZE];

/* bytes written since boot; written by log_push, read by the dump. Volatile
 * because the dump may run on one CPU while another is still writing, and the
 * read has to reach memory. */
extern volatile uint32_t g_log_head;

#endif /* GEOS_KERNEL_LOG_H */