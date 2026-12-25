/* F-058, first fit, and the arena the list starts from.
 *
 * The sheet gives this unit no initialisation function, so the list seeds itself on the
 * first call: one block, the whole arena, free. That is not a shortcut around the sheet
 * -- it is the only shape that works, because an allocator that needed a setup call would
 * need a unit of its own to make it, and section 5.3 does not have one between the
 * mapping calls and this.
 *
 * The arena is a static array rather than frames taken from the PMM, and the reason is
 * the same one the sheet gives for the whole allocator: a request that can move a page
 * table or ask a lock cannot be made from everywhere this allocator is called. Two
 * hundred and fifty six kibibytes is the arithmetic of v1 -- 64 threads of 16 KiB stacks
 * are taken from the frames directly, and what is left to allocate is the small
 * structures around them.
 *
 * The alignment invariant is one sentence and both functions depend on it: a block starts
 * eight bytes past a sixteen byte boundary, and every block size is a multiple of
 * sixteen, so every payload starts on sixteen. Twenty four bytes of header is what forces
 * the eight: the arena is aligned to sixteen, the first header therefore goes eight bytes
 * in, and its payload lands at thirty two. */

#include "heap.h"

#define HEAP_ALIGN 16ULL

/* the arena, in bytes of address space rather than of payload: the header of the first
 * block comes out of it */
#define HEAP_ARENA_SIZE (256ULL * 1024ULL)

/* where the first header sits: far enough into the arena that the payload after it is
 * aligned, which for a 24 byte header and a 16 byte alignment is eight */
#define HEAP_SEED_OFFSET (HEAP_ALIGN - (sizeof(heap_block_t) % HEAP_ALIGN))

#define HEAP_OVERHEAD sizeof(heap_block_t)

static uint8_t g_heap_arena[HEAP_ARENA_SIZE] __attribute__((aligned(16)));

/* 0 until the first call seeds it. A pointer rather than the block itself, because the
 * list head changes identity the moment the first split happens: the head stays, but a
 * reader that kept the address of a field would not. */
static heap_block_t *g_heap;

static void heap_seed(void)
{
    g_heap = (heap_block_t *)(uintptr_t)(g_heap_arena + HEAP_SEED_OFFSET);

    /* the size is pulled down to a multiple of sixteen so the invariant holds for the
     * next block as well; what the rounding drops is the last few bytes of the arena,
     * which no request could have used anyway */
    g_heap->size = GEOS_ALIGN_DOWN(HEAP_ARENA_SIZE - HEAP_SEED_OFFSET, HEAP_ALIGN);
    g_heap->free = 1U;

    for (uint32_t i = 0U; i < (uint32_t)sizeof(g_heap->pad); i++) {
        g_heap->pad[i] = 0U;
    }

    g_heap->next = 0U;
}

void *kmalloc(uint64_t size)
{
    /* refused before the rounding, not after: size + 15 on a value near UINT64_MAX wraps
     * to something small, and a wrapped request would walk the list looking for a block
     * it could never be given. A request of zero bytes is refused here as well -- it names
     * an allocation with no payload, and handing back a pointer to it would make a caller
     * that forgot to check size look correct. */
    if (size == 0U || size > HEAP_ARENA_SIZE) {
        return 0;
    }

    uint64_t need = GEOS_ALIGN_UP(size, HEAP_ALIGN);

    if (need + HEAP_OVERHEAD > HEAP_ARENA_SIZE) {
        return 0;
    }

    if (g_heap == 0) {
        heap_seed();
    }

    for (heap_block_t *block = g_heap; block != 0;
         block = (heap_block_t *)(uintptr_t)block->next) {
        if (block->free == 0U || block->size < need) {
            continue;
        }

        uint64_t rest = block->size - need;

        /* the split costs a header, so it only happens when the tail can still hold one
         * and one aligned payload: a smaller tail could never be handed out, and cutting
         * the block would turn usable memory into a hole no request can name */
        if (rest >= HEAP_OVERHEAD + HEAP_ALIGN) {
            heap_block_t *tail =
                (heap_block_t *)(uintptr_t)((uint8_t *)block + HEAP_OVERHEAD + need);

            tail->size = rest - HEAP_OVERHEAD;
            tail->free = 1U;

            for (uint32_t i = 0U; i < (uint32_t)sizeof(tail->pad); i++) {
                tail->pad[i] = 0U;
            }

            tail->next = block->next;
            block->next = (uint64_t)(uintptr_t)tail;
            block->size = need;
        }

        block->free = 0U;

        return (void *)(uintptr_t)((uint8_t *)block + HEAP_OVERHEAD);
    }

    return 0;
}
