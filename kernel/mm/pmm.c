/* F-040: the physical memory manager's first half, the bitmap.
 *
 * This is the first unit that decides what memory exists. Everything above it
 * assumed addresses were readable; from here the kernel starts knowing which ones it
 * may hand out, and the direction of the initialisation is the whole design:
 *
 *   mark everything taken, then release what the boot loader says is available.
 *
 * The other direction -- release everything and then reserve what is mentioned --
 * fails open. A range the map does not mention, or a structure nobody remembered to
 * reserve, becomes a frame the allocator will hand out twice. The failure of this
 * direction is a machine that runs out of memory early, which is loud and harmless.
 */

#include "pmm.h"

#include "kernel/assert.h"

/* the image, from the linker: VMA equals LMA in this kernel, so the symbol value is
 * the physical address and the pair covers .text through .bss */
extern char kernel_start[];
extern char kernel_end[];

pmm_state_t g_pmm;

/* The bitmap lives in the image and is sized for the worst case the header allows:
 * one megaframe, 128 KiB. Allocating it from itself would be the first thing the
 * allocator could not do. */
static uint64_t g_bitmap[PMM_MAX_FRAMES / 64U];

/* the demo that checks the bitmap reads these fields through the state block, so
 * their offsets are part of the contract, not an implementation detail */
_Static_assert(__builtin_offsetof(pmm_state_t, bitmap) == 0, "bitmap is first");
_Static_assert(__builtin_offsetof(pmm_state_t, frame_count) == 8, "frame_count at 8");
_Static_assert(__builtin_offsetof(pmm_state_t, free_count) == 16, "free_count at 16");
_Static_assert(__builtin_offsetof(pmm_state_t, lock) == 24, "lock at 24");
_Static_assert(__builtin_offsetof(pmm_state_t, first_usable) == 32, "first_usable at 32");
_Static_assert(__builtin_offsetof(pmm_state_t, last_usable) == 40, "last_usable at 40");

_Static_assert(sizeof(g_bitmap) * 8U == PMM_MAX_FRAMES,
               "the bitmap must describe exactly PMM_MAX_FRAMES frames");

static void bitmap_set_all(uint64_t word)
{
    for (uint64_t i = 0; i < PMM_MAX_FRAMES / 64U; i++) {
        g_bitmap[i] = word;
    }
}

static int frame_is_taken(uint64_t frame)
{
    return (int)((g_bitmap[frame >> 6] >> (frame & 63U)) & 1ULL);
}

static void frame_take(uint64_t frame)
{
    g_bitmap[frame >> 6] |= 1ULL << (frame & 63U);
}

static void frame_release(uint64_t frame)
{
    g_bitmap[frame >> 6] &= ~(1ULL << (frame & 63U));
}

/* Marks every frame that overlaps [base, base + len). Partial frames are taken
 * whole: a frame that holds one byte of the kernel is not a frame the allocator may
 * hand out. */
static void reserve_range(uint64_t base, uint64_t len)
{
    if (len == 0U) {
        return;
    }

    uint64_t first = base / PAGE_SIZE;
    uint64_t last = (base + len + PAGE_SIZE - 1U) / PAGE_SIZE; /* exclusive */

    if (last > g_pmm.frame_count) {
        last = g_pmm.frame_count;
    }

    for (uint64_t f = first; f < last; f++) {
        frame_take(f);
    }
}

static uint64_t align_up_frame(uint64_t addr)
{
    return (addr + PAGE_SIZE - 1U) & ~(PAGE_SIZE - 1U);
}

static uint64_t align_down_frame(uint64_t addr)
{
    return addr & ~(PAGE_SIZE - 1U);
}

/* Where the search for a free frame starts, in words. Without it every allocation
 * would begin at word zero and walk over the words that are already full, which turns
 * filling the machine into a quadratic walk. It only ever moves forward, and F-043
 * pulls it back when a frame is returned.
 *
 * It is not part of pmm_state_t: no other unit and no test may read it, and a hint
 * that is wrong only costs a scan, never correctness. */
static uint64_t g_scan_word;

/* The lock is a byte that one CPU owns at a time. Boot runs with interrupts off and
 * one CPU, so pmm_init never takes it; everything from here on may run anywhere. */
static void pmm_lock(void)
{
    while (__atomic_exchange_n(&g_pmm.lock, 1U, __ATOMIC_ACQUIRE) != 0U) {
        while (__atomic_load_n(&g_pmm.lock, __ATOMIC_RELAXED) != 0U) {
            __builtin_ia32_pause();
        }
    }
}

static void pmm_unlock(void)
{
    __atomic_store_n(&g_pmm.lock, 0U, __ATOMIC_RELEASE);
}

static uint64_t count_free_frames(void)
{
    uint64_t free = 0;

    for (uint64_t f = 0; f < g_pmm.frame_count; f++) {
        if (!frame_is_taken(f)) {
            ++free;
        }
    }
    return free;
}

/* Walks the tags, calling nothing: the map is found first, because its size decides
 * whether the bitmap can describe the machine at all. */
static int tag_walk(const struct mb2_info *info, mb2_tag_mmap_t **map_out)
{
    const uint8_t *at = info->tags;
    const uint8_t *end = (const uint8_t *)info + info->total_size;

    *map_out = 0;

    while (at + sizeof(mb2_tag_t) <= end) {
        const mb2_tag_t *tag = (const mb2_tag_t *)(const void *)at;

        /* a tag that does not fit, or one too small to hold its own header, ends the
         * walk: the rest of the block cannot be trusted to be parsed any further */
        if (tag->size < sizeof(mb2_tag_t)) {
            return 0;
        }
        if ((uint64_t)(end - at) < (uint64_t)tag->size) {
            return 0;
        }

        if (tag->type == MB2_TAG_END) {
            break;
        }
        if (tag->type == MB2_TAG_MMAP) {
            if (tag->size < sizeof(mb2_tag_mmap_t)) {
                return 0;
            }
            if (*map_out == 0) {
                *map_out = (mb2_tag_mmap_t *)(uintptr_t)at;
            }
        }

        uint64_t step = ((uint64_t)tag->size + 7U) & ~7ULL;
        at += step;
    }

    return 1;
}

geos_status_t pmm_init(mb2_info_t *info)
{
    if (info == 0) {
        return GEO_E_INVAL;
    }

    /* the block has to be a block: a size that covers its own header. It is not
     * required to end on an eight byte boundary -- GRUB2's own block does not, and a
     * tag that overruns the end is caught by the walk's own bounds check */
    if (info->total_size < sizeof(struct mb2_info)) {
        return GEO_E_INVAL;
    }

    mb2_tag_mmap_t *map = 0;
    if (!tag_walk(info, &map) || map == 0) {
        return GEO_E_INVAL;
    }

    if (map->entry_size != sizeof(mb2_mmap_entry_t)) {
        return GEO_E_INVAL;
    }

    /* the map's own tag decides how many entries there are; a count that does not fit
     * in the tag is a tag whose length and stride disagree */
    uint64_t map_bytes = (uint64_t)map->size - sizeof(mb2_tag_mmap_t);
    if (map_bytes % map->entry_size != 0U) {
        return GEO_E_INVAL;
    }
    uint64_t entry_count = map_bytes / map->entry_size;
    const uint8_t *raw = (const uint8_t *)(const void *)map->entries;

    /* the size of the bitmap comes from the highest address the map calls available,
     * not from the highest address it mentions: the reserved ranges above RAM (the
     * firmware window just below 4 GiB) are not memory the kernel may use, and
     * describing them would cost a bitmap eight times larger for nothing */
    uint64_t highest = 0;

    for (uint64_t i = 0; i < entry_count; i++) {
        const mb2_mmap_entry_t *e =
            (const mb2_mmap_entry_t *)(const void *)(raw + i * map->entry_size);

        if (e->type != MB2_MEMORY_AVAILABLE || e->length == 0U) {
            continue;
        }
        uint64_t end = e->base + e->length;
        if (end > highest) {
            highest = end;
        }
    }

    if (highest == 0U) {
        return GEO_E_INVAL;
    }

    uint64_t frames = (highest + PAGE_SIZE - 1U) / PAGE_SIZE;
    if (frames > PMM_MAX_FRAMES) {
        return GEO_E_INVAL;
    }

    g_pmm.bitmap = g_bitmap;
    g_pmm.frame_count = frames;
    g_pmm.free_count = 0;
    g_pmm.lock = 0;
    /* everything taken, then released -- the only order that fails closed */
    bitmap_set_all(~0ULL);

    for (uint64_t i = 0; i < entry_count; i++) {
        const mb2_mmap_entry_t *e =
            (const mb2_mmap_entry_t *)(const void *)(raw + i * map->entry_size);

        if (e->type != MB2_MEMORY_AVAILABLE || e->length == 0U) {
            continue;
        }

        uint64_t first = align_up_frame(e->base) / PAGE_SIZE;
        uint64_t last = align_down_frame(e->base + e->length) / PAGE_SIZE;

        if (first < frames && last > first) {
            if (last > frames) {
                last = frames;
            }
            for (uint64_t f = first; f < last; f++) {
                frame_release(f);
            }
        }
    }

    /* frame zero is never a valid answer from an allocator, so it is never free */
    frame_take(0);

    /* and these bytes are inside a type 1 range and are certainly not free: the image,
     * the block that describes memory, and every module the boot loader loaded */
    reserve_range((uint64_t)(uintptr_t)kernel_start,
                  (uint64_t)(uintptr_t)kernel_end - (uint64_t)(uintptr_t)kernel_start);
    reserve_range((uint64_t)(uintptr_t)info, info->total_size);

    {
        const uint8_t *at = info->tags;
        const uint8_t *end = (const uint8_t *)info + info->total_size;

        while (at + sizeof(mb2_tag_t) <= end) {
            const mb2_tag_t *tag = (const mb2_tag_t *)(const void *)at;

            if (tag->size < sizeof(mb2_tag_t) || (uint64_t)(end - at) < (uint64_t)tag->size) {
                break;
            }
            if (tag->type == MB2_TAG_END) {
                break;
            }
            if (tag->type == MB2_TAG_MODULE && tag->size >= sizeof(mb2_tag_module_t)) {
                const mb2_tag_module_t *m = (const mb2_tag_module_t *)(const void *)at;
                if (m->mod_end > m->mod_start) {
                    reserve_range(m->mod_start, (uint64_t)m->mod_end - m->mod_start);
                }
            }
            at += ((uint64_t)tag->size + 7U) & ~7ULL;
        }
    }

    g_pmm.free_count = count_free_frames();

    /* the usable bounds are read off the finished bitmap, not off the map: the map
     * says where memory is, the bitmap says what is left of it, and after the
     * reservations above those are two different things. Both are frames that can
     * actually be handed out, so a caller that needs one contiguous run knows where
     * to look first. */
    g_pmm.first_usable = 0;
    g_pmm.last_usable = 0;

    for (uint64_t f = 0; f < g_pmm.frame_count; f++) {
        if (!frame_is_taken(f)) {
            g_pmm.first_usable = f * PAGE_SIZE;
            break;
        }
    }
    for (uint64_t f = g_pmm.frame_count; f > 0; f--) {
        if (!frame_is_taken(f - 1U)) {
            g_pmm.last_usable = f * PAGE_SIZE;
            break;
        }
    }

    g_scan_word = 0;

    return GEO_OK;
}

/* The lowest run of `count` free frames, or "none". Frame 0 is never in the answer,
 * because pmm_init keeps it taken and the search starts at frame one.
 *
 * Lowest fit, not any fit: the same request on the same machine always returns the
 * same address. A contiguous allocation is a queue ring or a DMA descriptor list, set
 * up a handful of times during boot, and a deterministic address is worth more there
 * than a search that starts wherever the last one stopped. */
static int find_run(uint32_t count, uint64_t *start_out)
{
    uint64_t frames = g_pmm.frame_count;
    uint64_t need = count;
    uint64_t run = 0;
    uint64_t run_start = 0;
    uint64_t f = 1;

    while (f < frames) {
        uint64_t w = f >> 6;
        uint64_t taken = g_pmm.bitmap[w];

        /* a whole free word advances the run by the frames it still has in front of
         * the cursor, in one comparison: without this, asking for a megabyte of queue
         * ring would be a walk over every bit of it */
        if (taken == 0U) {
            uint64_t avail = 64U - (f & 63U);
            uint64_t room = frames - f;

            if (avail > room) {
                avail = room;
            }
            if (run == 0U) {
                run_start = f;
            }
            run += avail;
            if (run >= need) {
                *start_out = run_start;
                return 1;
            }
            f += avail;
            continue;
        }

        if (((taken >> (f & 63U)) & 1ULL) == 0U) {
            if (run == 0U) {
                run_start = f;
            }
            run++;
            if (run >= need) {
                *start_out = run_start;
                return 1;
            }
        } else {
            run = 0;
        }
        f++;
    }

    return 0;
}

/* F-041.
 *
 * The first free frame, found with bsf on the inverted word: bsf gives the position of
 * the lowest set bit, so inverting the word turns "lowest free frame" into the
 * instruction's own definition. One word is skipped whole when it is full, which is
 * what makes the bitmap cheap: the check is one compare, not sixty four.
 *
 * The frame is taken before the answer is returned, under the lock, because two CPUs
 * asking at the same time must not get the same frame.
 *
 * Returns 0 when there is nothing left. Zero is the answer every caller reads as "no
 * frame", so frame zero is never in the bitmap as free -- pmm_init takes it. */
phys_addr_t pmm_alloc_frame(void)
{
    phys_addr_t out = 0;

    pmm_lock();

    if (g_pmm.free_count != 0U) {
        uint64_t words = (g_pmm.frame_count + 63U) / 64U;

        for (uint64_t pass = 0; pass < 2U && out == 0; pass++) {
            uint64_t w = (pass == 0U) ? g_scan_word : 0U;
            uint64_t stop = (pass == 0U) ? words : g_scan_word;

            for (; w < stop; w++) {
                uint64_t taken = g_pmm.bitmap[w];

                if (taken == ~0ULL) {
                    continue;
                }

                uint64_t bit = (uint64_t)__builtin_ctzll(~taken);
                uint64_t frame = w * 64U + bit;

                /* the bits past frame_count were never released, so this cannot
                 * happen; if it ever does, stop rather than hand out a frame that is
                 * not described by the bitmap */
                if (frame >= g_pmm.frame_count) {
                    break;
                }

                g_pmm.bitmap[w] = taken | (1ULL << bit);
                --g_pmm.free_count;
                g_scan_word = w;
                out = frame * PAGE_SIZE;
                break;
            }
        }
    }

    pmm_unlock();

    return out;
}

/* F-042.
 *
 * `count` frames in a row, for the rings and descriptor lists a device DMAs into: the
 * hardware is given one address and a length, so the frames have to be neighbours, and
 * no device can be told "these two are not adjacent, deal with it".
 *
 * Requests are made at boot, in the handful that the drivers need, which is why this is
 * the simple lowest-fit search and not a first-fit list of free runs: the extra
 * structure would have to be kept exact on every allocation and every free of F-041 and
 * F-043, and it would buy nothing that a linear scan does not already give.
 *
 * A request for zero frames is answered with zero, and zero is also the answer when no
 * run of that length exists -- including a request larger than the whole machine. */
phys_addr_t pmm_alloc_contiguous(uint32_t count)
{
    phys_addr_t out = 0;

    if (count == 0U) {
        return 0;
    }

    pmm_lock();

    if ((uint64_t)count <= g_pmm.free_count) {
        uint64_t start = 0;

        if (find_run(count, &start)) {
            for (uint64_t f = start; f < start + count; f++) {
                frame_take(f);
            }
            g_pmm.free_count -= count;
            out = start * PAGE_SIZE;
        }
    }

    pmm_unlock();

    return out;
}

/* F-043.
 *
 * A returned frame has to pass three checks before its bit moves, and all three are
 * assertions rather than error returns: each one means the caller broke the contract,
 * and a driver that frees the wrong address cannot be trusted with the rest of its
 * work either. Guessing here -- ignoring a misaligned address, or accepting a double
 * free -- produces a machine that boots and then hands one page to two owners.
 *
 * The alignment and range checks run before the lock, because they are properties of
 * the argument, not of the state; the double free check has to run inside it, because
 * that is the only place the bit cannot change under us.
 *
 * The scan hint is pulled back so the next allocation of one frame finds this one
 * immediately. Without it a program that frees the frame it just took would push the
 * hint to the end of the bitmap and would then pay a full scan per frame. */
void pmm_free_frame(phys_addr_t frame)
{
    GEOS_ASSERT(frame != 0U);
    GEOS_ASSERT((frame & (PAGE_SIZE - 1U)) == 0U);

    uint64_t index = frame / PAGE_SIZE;

    GEOS_ASSERT(index < g_pmm.frame_count);

    pmm_lock();

    /* a frame the bitmap already describes as free was never handed out, or was handed
     * out and already returned: either way the count would now be a lie */
    GEOS_ASSERT(frame_is_taken(index) != 0);
    GEOS_ASSERT(g_pmm.free_count < g_pmm.frame_count);

    frame_release(index);
    g_pmm.free_count++;

    if ((index >> 6) < g_scan_word) {
        g_scan_word = index >> 6;
    }

    pmm_unlock();
}

/* F-044.
 *
 * Marks [base, base + len) taken, whole frames, and keeps `free_count` exact by
 * decrementing only for the frames that were free before the call: reserving a range
 * that is already reserved -- the image overlaps a memory map hole, an MMIO window
 * overlaps another -- must not cost a frame, or the count stops describing the map.
 *
 * Boot only, no lock: it is what pmm_init uses to take the image and the modules, and
 * after boot nothing reserves memory.
 *
 * Two clamps, both silent because both mean "nothing there to reserve": a base past the
 * end of the bitmap, and a length that would run past it. The second is written as a
 * subtraction, not as `base + len`, so a length that would wrap the address space
 * reserves up to the end of the map instead of a handful of low frames. */
void pmm_reserve(phys_addr_t base, uint64_t len)
{
    if (len == 0U || base >= PMM_MAX_PHYS) {
        return;
    }

    uint64_t end = (len > (PMM_MAX_PHYS - base)) ? PMM_MAX_PHYS : base + len;
    uint64_t first = base / PAGE_SIZE;
    uint64_t last = (end + PAGE_SIZE - 1U) / PAGE_SIZE; /* exclusive */

    if (last > g_pmm.frame_count) {
        last = g_pmm.frame_count;
    }

    for (uint64_t f = first; f < last; f++) {
        if (frame_is_taken(f) == 0) {
            frame_take(f);
            g_pmm.free_count--;
        }
    }
}
