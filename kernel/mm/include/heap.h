/* F-058 and F-059: the kernel's own allocator.
 *
 * Two functions and one structure, fixed by the sheet: a singly linked list of blocks,
 * each 24 bytes of header, each carrying its own size, and first fit as the policy. The
 * header is the whole bookkeeping -- there is no bitmap, no per-size free list and no
 * out of band table, because a structure that lives next to the memory it describes
 * cannot disagree with that memory after a copy or a page fault.
 *
 * The layout is stated in one invariant, and every line of kmalloc keeps it: a block
 * starts eight bytes past a sixteen byte boundary, its size is a multiple of sixteen,
 * and therefore the payload -- header plus twenty four -- starts on sixteen. A caller
 * that gets a block back may hand its payload to anything that wants 16-byte alignment,
 * which in this kernel is every allocation the engine makes before the loop starts.
 *
 * Nothing here allocates a frame. The arena is a static array in the image: the sheet
 * gives this unit no initialisation function, so kmalloc seeds its single block on the
 * first call, which is what lets an allocator exist before the heap could be mapped
 * anywhere. A block is grown by F-059 merging neighbours, never by asking the PMM, and
 * a request larger than the arena is a refusal rather than an attempt. */

#ifndef GEOS_MM_HEAP_H
#define GEOS_MM_HEAP_H

#include <stdint.h>

#include "kernel/port.h"

/* Sheet section 2.2. Internal, so not packed: `free` sits in the padding a uint64_t
 * alignment would have left anyway, and the whole block is three words on every
 * optimisation level -- a header whose size the compiler could change would move the
 * payload and break the alignment invariant above. */
typedef struct heap_block_s {
    uint64_t size;  /* 0: bytes of payload that follow the header, a multiple of 16 */
    uint8_t free;   /* 8: 1 while the block is available */
    uint8_t pad[7]; /* 9: padding, so that next lands on a word boundary */
    uint64_t next;  /* 16: address of the next block, 0 at the end of the list */
} heap_block_t;

GEOS_STATIC_ASSERT(sizeof(heap_block_t) == 24, "the sheet fixes a block header at 24 bytes");
GEOS_STATIC_ASSERT(__builtin_offsetof(heap_block_t, next) == 16, "next is the last word");

/* F-058.
 *
 * Returns the payload of the first free block whose size is at least the request rounded
 * up to sixteen, and marks it taken; 0 when no such block exists, and 0 for a request of
 * zero bytes, which names an allocation with no payload to hand back. A block larger than
 * the request is split, and only when the tail can still hold a header and one aligned
 * payload -- a split that left a block too small to ever be handed out would turn free
 * memory into permanent waste.
 *
 * The size is refused before it is rounded when it exceeds the whole arena, because
 * `size + 15` on a value near UINT64_MAX wraps and a wrapped request would walk the list
 * asking for a small block.
 *
 * Context K/NP: the list is singly linked and has no lock, so this is not reentrant and
 * not preemptible. Nothing in v1 allocates from an interrupt. */
void *kmalloc(uint64_t size);

/* F-059.
 *
 * Marks a block free, then joins it with the block that follows and with the block that
 * precedes it when either is free as well. Both directions are needed and in that order:
 * absorbing the successor first leaves one larger free block for the predecessor to absorb,
 * which is what turns a run of three freed neighbours back into one block instead of two.
 *
 * The header has no backward link -- 24 bytes is what the sheet gives it -- so finding the
 * predecessor costs a walk from the head. That is the price of the layout, and it is paid
 * at teardown and on the slow paths, not in the frame loop: the alternative is eight more
 * bytes in every block of a kernel whose allocator runs beside a game loop.
 *
 * A null pointer is a no-op. A block that is already free is a no-op too, which is what
 * keeps a double free from growing a block by its own header twice. A pointer that was
 * never handed out is a caller bug this unit does not detect: the walk looks for identity,
 * a foreign address matches no block, and the sheet gives this function no error to
 * report. */
void kfree(void *ptr);

#endif /* GEOS_MM_HEAP_H */
