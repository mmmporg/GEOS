/* F-168 + F-169: the block the boot loader hands over, and the two things the boot
 * sequence needs from it -- a copy that outlives the frames it arrived in, and a way
 * to ask for one tag.
 *
 * The walk lives here once instead of twice. The PMM reads the memory map with a walk
 * of its own because it also has to check that each entry fits its tag; the ACPI step
 * needs a tag and nothing more, and a second copy of the loop is a second place where
 * a length can be read past the end of the block.
 *
 * Every length here is a stride, so every length is checked before it is used. The
 * closing test is one pass of its own, and both callers take it before they read a tag:
 * a list that does not close is a list whose lengths cannot be trusted, and a tag read
 * out of a half trusted list has unknown neighbours. */

#include "multiboot2.h"

#include "types.h"

/* tag sizes are padded to eight bytes, and the walk is only correct with the padding
 * counted; the alignment is also what makes the next tag readable as a structure at all */
#define MB2_TAG_ALIGN 8U

/* the copy, in kernel memory, eight byte aligned because a tag holds 64-bit fields */
static uint8_t g_mb2_copy[MB2_MAX_BYTES] __attribute__((aligned(MB2_TAG_ALIGN)));

static uint64_t align_up_tag(uint64_t value)
{
    return (value + (MB2_TAG_ALIGN - 1U)) & ~(uint64_t)(MB2_TAG_ALIGN - 1U);
}

/* The two header fields every walk starts from, checked once: a block shorter than its
 * own header has no tags, and a block claiming to be longer than the copy buffer is a
 * loader telling the kernel more than the kernel promised to hear. */
static geo_bool_t mb2_header_ok(const mb2_info_t *info)
{
    if (info == 0) {
        return GEO_FALSE;
    }
    if (info->total_size < sizeof(mb2_info_t) || info->total_size > MB2_MAX_BYTES) {
        return GEO_FALSE;
    }
    return GEO_TRUE;
}

/* True when the list ends on an end tag and the padded end tag lands exactly on the
 * size the header claimed. Nothing short of both is a list: an end tag early leaves
 * bytes the loader did not describe, and a walk that runs out of block is a tag whose
 * length pointed past the end. */
static geo_bool_t mb2_closes(const mb2_info_t *info)
{
    if (mb2_header_ok(info) == GEO_FALSE) {
        return GEO_FALSE;
    }

    uint64_t total = info->total_size;
    const uint8_t *base = (const uint8_t *)info;
    uint64_t pos = sizeof(mb2_info_t);

    while (pos + sizeof(mb2_tag_t) <= total) {
        const mb2_tag_t *tag = (const mb2_tag_t *)(const void *)(base + pos);

        if (tag->size < sizeof(mb2_tag_t) || (uint64_t)tag->size > total - pos) {
            return GEO_FALSE;
        }

        if (tag->type == MB2_TAG_END) {
            return (align_up_tag(pos + (uint64_t)tag->size) == align_up_tag(total))
                       ? GEO_TRUE
                       : GEO_FALSE;
        }

        pos += align_up_tag((uint64_t)tag->size);
    }

    return GEO_FALSE;
}

/* The first tag of `type`, on a block already known to close. Kept separate from the
 * closing test so that a caller of mb2_find_tag never reads a tag out of a list that
 * was not proved to end where it says it ends. */
static const mb2_tag_t *mb2_first(const mb2_info_t *info, uint32_t type)
{
    uint64_t total = info->total_size;
    const uint8_t *base = (const uint8_t *)info;
    uint64_t pos = sizeof(mb2_info_t);

    while (pos + sizeof(mb2_tag_t) <= total) {
        const mb2_tag_t *tag = (const mb2_tag_t *)(const void *)(base + pos);

        if (tag->type == type) {
            return tag;
        }

        pos += align_up_tag((uint64_t)tag->size);
    }

    return 0;
}

geos_status_t mb2_relocate(mb2_info_t *info, mb2_info_t **out)
{
    if (info == 0 || out == 0) {
        return GEO_E_INVAL;
    }
    if (mb2_header_ok(info) == GEO_FALSE) {
        /* the size was either under the header or over the buffer; the second is the
         * closer reading of a loader that overshot, and it is the one that tells a
         * reader which of the two to look at */
        return (info->total_size > MB2_MAX_BYTES) ? GEO_E_NOMEM : GEO_E_INVAL;
    }
    if (mb2_closes(info) == GEO_FALSE) {
        return GEO_E_INVAL;
    }

    /* a byte copy, not a tag copy: the block is one contiguous run of whatever the
     * loader chose to put in it, including tags this kernel has no shape for */
    uint64_t total = info->total_size;
    uint8_t *dst = g_mb2_copy;
    const uint8_t *src = (const uint8_t *)info;

    for (uint64_t i = 0; i < total; ++i) {
        dst[i] = src[i];
    }

    *out = (mb2_info_t *)(void *)g_mb2_copy;
    return GEO_OK;
}

const mb2_tag_t *mb2_find_tag(const mb2_info_t *info, uint32_t type)
{
    /* asking for the end of the list is asking for nothing: the caller wants a tag */
    if (type == MB2_TAG_END) {
        return 0;
    }
    if (mb2_closes(info) == GEO_FALSE) {
        return 0;
    }

    return mb2_first(info, type);
}
