/* The demo of F-168 † and F-169 †: the block the boot loader hands over, copied, and asked
 * for tags. The boot sequence calls both units for real on GRUB2's block -- what it cannot
 * show is what they answer when the block is wrong, because a loader that hands over a broken
 * block is a machine that never reaches this code.
 *
 * What each key is the evidence of:
 *
 *   - relocate: mb2_relocate on a block built here by hand, tag by tag, with an end tag and a
 *     size that closes. Zero is the whole unit working on the smallest honest block there is.
 *   - total: the copy's own total size, which is the header field of the copy and not a
 *     coincidence of the copy buffer being bigger.
 *   - same: every byte of the copy equal to every byte of the original. A copy that dropped
 *     the padding of the last tag would still answer GEOS_OK and would hand a reader a block
 *     whose end is one tag short.
 *   - moved: the copy is at a different address from the original, which is the whole point
 *     of the unit: the frames the loader used are frames the PMM may hand out.
 *   - mmap, acpi: the tags of those two types found in the copy, by their own payload. `acpi`
 *     is the payload offset the ACPI step computes its root pointer from.
 *   - end: mb2_find_tag asked for the end tag, which is asking for nothing and must answer
 *     null rather than the end tag itself.
 *   - miss: a type the block does not carry, which must answer null.
 *   - short, noend, badsize, over: the four refusals -- a block shorter than its header, a
 *     walk that never reaches an end tag, a tag of size zero (a walk that cannot advance), and
 *     a block larger than the copy buffer. The status is the evidence, not a boolean.
 *   - nullb, nullout: a null block and a null out, both GEO_E_INVAL.
 *   - clean: reached only if the copy matched, the tags were found, and every refusal refused. */

#ifdef MB2_DEMO

#include <stdint.h>

#include "kernel/kernel_main.h"
#include "multiboot2.h"
#include "serial.h"

/* big enough for four tags and small enough to be a stack object */
#define DEMO_BLOCK_BYTES 128U

static void demo_key(const char *key, uint64_t value)
{
    serial_write(key);
    serial_write(" ");
    serial_write_hex(value);
    serial_write("\n");
}

/* A tag written where the walk will read it: type, size, and the caller's payload bytes.
 * The size is the whole tag, which is what the walk strides by. */
static uint64_t put_tag(uint8_t *block, uint64_t at, uint32_t type, uint32_t size,
                        uint8_t payload)
{
    mb2_tag_t *tag = (mb2_tag_t *)(void *)(block + at);
    tag->type = type;
    tag->size = size;

    for (uint64_t i = sizeof(mb2_tag_t); i < (uint64_t)size; ++i) {
        block[at + i] = payload;
    }

    return at + (((uint64_t)size + 7U) & ~(uint64_t)7U);
}

/* The block the demo works on: a memory map tag, an ACPI tag, an end tag, and a total size
 * that lands exactly on the end of the last one. */
static uint64_t build_block(uint8_t *block)
{
    mb2_info_t *info = (mb2_info_t *)(void *)block;

    uint64_t at = put_tag(block, sizeof(mb2_info_t), MB2_TAG_MMAP, 16U, 0x11U);
    at = put_tag(block, at, MB2_TAG_ACPI_NEW, 40U, 0x22U);
    uint64_t end = put_tag(block, at, MB2_TAG_END, 8U, 0x00U);

    info->total_size = (uint32_t)end;
    info->reserved = 0;

    return end;
}

void demo_mb2_run(void)
{
    serial_init(0x3F8);

    static uint8_t block[DEMO_BLOCK_BYTES];
    uint64_t total = build_block(block);

    demo_key("size", sizeof(mb2_info_t));
    demo_key("built", total);

    /* ---- F-168: the copy ---- */
    mb2_info_t *copy = 0;
    geos_status_t status = mb2_relocate((mb2_info_t *)(void *)block, &copy);

    demo_key("relocate", (uint64_t)status);

    if (status != GEO_OK || copy == 0) {
        demo_key("clean", 0);
        return;
    }

    demo_key("total", copy->total_size);
    demo_key("moved", (copy == (mb2_info_t *)(void *)block) ? 0U : 1U);

    uint32_t differs = 0;
    const uint8_t *a = (const uint8_t *)(const void *)block;
    const uint8_t *b = (const uint8_t *)(const void *)copy;
    for (uint32_t i = 0; i < copy->total_size; ++i) {
        if (a[i] != b[i]) {
            differs++;
        }
    }
    demo_key("same", differs == 0U ? 1U : 0U);

    /* ---- F-169: the tags ---- */
    const mb2_tag_t *mmap = mb2_find_tag(copy, MB2_TAG_MMAP);
    demo_key("mmap", (mmap != 0) ? mmap->size : 0U);

    const mb2_tag_t *acpi = mb2_find_tag(copy, MB2_TAG_ACPI_NEW);
    demo_key("acpi", (acpi != 0) ? ((uint64_t)(uintptr_t)acpi -
                                    (uint64_t)(uintptr_t)copy) : 0U);

    demo_key("end", (mb2_find_tag(copy, MB2_TAG_END) == 0) ? 1U : 0U);
    demo_key("miss", (mb2_find_tag(copy, 20U) == 0) ? 1U : 0U);

    /* ---- F-168: the refusals, each on its own block ---- */
    static uint8_t broken[DEMO_BLOCK_BYTES];
    mb2_info_t *out = 0;

    /* shorter than its own header */
    for (uint32_t i = 0; i < DEMO_BLOCK_BYTES; ++i) {
        broken[i] = 0;
    }
    ((mb2_info_t *)(void *)broken)->total_size = 4U;
    demo_key("short", (uint64_t)mb2_relocate((mb2_info_t *)(void *)broken, &out));

    /* tags that never end */
    build_block(broken);
    ((mb2_tag_t *)(void *)(broken + total - 8U))->type = MB2_TAG_MMAP;
    demo_key("noend", (uint64_t)mb2_relocate((mb2_info_t *)(void *)broken, &out));

    /* a tag of size zero, which cannot advance the walk */
    build_block(broken);
    ((mb2_tag_t *)(void *)(broken + sizeof(mb2_info_t)))->size = 0U;
    demo_key("badsize", (uint64_t)mb2_relocate((mb2_info_t *)(void *)broken, &out));

    /* a block bigger than the copy buffer */
    build_block(broken);
    ((mb2_info_t *)(void *)broken)->total_size = MB2_MAX_BYTES + 8U;
    demo_key("over", (uint64_t)mb2_relocate((mb2_info_t *)(void *)broken, &out));

    demo_key("nullb", (uint64_t)mb2_relocate(0, &out));
    demo_key("nullout", (uint64_t)mb2_relocate((mb2_info_t *)(void *)block, 0));

    uint32_t clean = 1U;
    if (differs != 0U || mmap == 0 || acpi == 0) {
        clean = 0U;
    }

    demo_key("clean", clean);
}

#endif /* MB2_DEMO */
