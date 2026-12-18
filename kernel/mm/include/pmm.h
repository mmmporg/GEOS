/* The physical memory manager: one bitmap, one bit per 4 KiB frame.
 *
 * Bit set means the frame is taken. The kernel never allocates through a list of
 * free frames, because a bitmap compresses the whole machine into a few kilobytes
 * that fit in cache and needs no metadata beyond itself.
 *
 * Frame zero is never handed out: a physical address of zero is the error return of
 * every allocator in the kernel, so it must never be a valid answer. */

#ifndef GEOS_MM_PMM_H
#define GEOS_MM_PMM_H

#include <stdint.h>

#include "status.h"
#include "types.h"
#include "kernel/kernel_main.h"
#include "multiboot2.h"

/* the frame size the whole memory design assumes; 2 MiB pages are built from these */
#define PAGE_SIZE 4096ULL

/* ceiling on the address space the bitmap can describe. 4 GiB is more than the v1
 * machine and is what the bitmap is sized for: one bit per frame is 32 KiB per GiB,
 * so a fixed table for the worst case is cheaper than an allocator for the table */
#define PMM_MAX_PHYS 0x100000000ULL
#define PMM_MAX_FRAMES (PMM_MAX_PHYS / PAGE_SIZE)

/* a page table entry, as the whole memory system sees it: 64 bits, bits in §3.3 */
typedef uint64_t page_entry_t;

/* Unique state of the PMM. Every access is under `lock`, except during boot, when
 * there is one thread and it is this one. */
typedef struct {
    uint64_t *bitmap;       /* one bit per frame, set means taken */
    uint64_t frame_count;   /* frames the bitmap describes */
    uint64_t free_count;    /* clear bits, and the number the tests check */
    uint32_t lock;          /* taken by the allocator, never by boot */
    uint64_t first_usable;  /* lowest frame of available memory */
    uint64_t last_usable;   /* one past the highest frame of available memory */
} pmm_state_t;

extern pmm_state_t g_pmm;

/* F-040.
 *
 * Builds the bitmap from the memory map: everything is taken, then the type 1
 * ranges are released. That direction matters -- a frame the map forgets to mention
 * stays reserved, and forgetting to reserve memory you promised to hand out is the
 * only failure mode of a PMM that cannot be recovered from.
 *
 * Then the image itself and every module are reserved, and the information block,
 * because those bytes are inside a type 1 range and are certainly not free.
 *
 * GEO_E_INVAL when the block or its map is not one this kernel can trust: no block,
 * no memory map, a tag that runs past the end of the block, a map entry that does not
 * fit in its own tag, no available memory at all, or more memory than the bitmap can
 * describe.
 *
 * Post: frame_count and free_count exact, first_usable and last_usable the bounds of
 * available memory, every frame outside them taken. */
geos_status_t pmm_init(mb2_info_t *info);

/* F-041.
 *
 * The first free frame, as a physical address, or 0 when the machine has none left.
 * Zero is never a frame: it is the error return of every allocator in the kernel, and
 * pmm_init keeps frame zero taken so that no caller can ever mistake one for the other.
 *
 * The frame comes back taken; the caller owns it until pmm_free_frame (F-043). Safe to
 * call from any CPU: the search and the mark happen under the state lock. */
phys_addr_t pmm_alloc_frame(void);

/* F-042.
 *
 * `count` frames that are physically next to each other, which is what a device needs:
 * a ring or a descriptor list is handed over as one address and one length. Lowest fit,
 * so the same request on the same machine answers with the same address.
 *
 * Returns 0 for a request of zero frames and 0 when no run that long is free -- the
 * same answer as "no frame" everywhere else in the kernel, and a request larger than
 * the machine is simply one of those. All `count` frames come back taken. */
phys_addr_t pmm_alloc_contiguous(uint32_t count);

/* F-043.
 *
 * Returns `frame` to the bitmap and to the free count, and pulls the search hint back
 * so the next allocation of one frame finds it at once.
 *
 * `frame` is the address pmm_alloc_frame or pmm_alloc_contiguous returned, unchanged.
 * Anything else trips GEOS_ASSERT: zero, an address that is not frame aligned, an
 * address past the end of the bitmap, and a frame that is not currently taken. The
 * last one covers the double free, which a bitmap cannot otherwise distinguish from a
 * first free -- the bits look identical and only the count would be wrong. */
void pmm_free_frame(phys_addr_t frame);

/* F-044.
 *
 * Takes [base, base + len) away from the allocator, partial frames included: a frame
 * that holds one byte of an MMIO window is not a frame anyone may be handed.
 *
 * Boot only. `free_count` stays exact -- frames that were already taken cost nothing --
 * so the count is still the number of frames the allocator believes it has. A range
 * beyond the end of the bitmap reserves what overlaps it and nothing else. */
void pmm_reserve(phys_addr_t base, uint64_t len);

#endif /* GEOS_MM_PMM_H */
