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

/* F-039. Appends the bytes of `msg` to the ring, up to its terminator, and returns
 * how many bytes it wrote. A null message writes nothing.
 *
 * A byte at a time, and not a block copy: the ring wraps, so a message longer than
 * the space left is not one contiguous write, and splitting it would be the only
 * thing a memcpy could not do here anyway. There is no formatter and no allocation:
 * this is called from paths that are already in trouble.
 *
 * No lock, by contract: one writer per CPU. On one CPU that is trivially true; on
 * many, the head belongs to the writer and the ring is per CPU. The head is
 * published once, after the bytes, so a dump on another CPU sees either the old
 * head with old bytes, or the new head with the new bytes -- never a count that
 * promises bytes not yet written.
 *
 * Old bytes are overwritten rather than the ring being shifted: after 64 KiB of
 * trace, the oldest line is gone and head keeps counting. */
uint32_t log_push(const char *msg);

#endif /* GEOS_KERNEL_LOG_H */