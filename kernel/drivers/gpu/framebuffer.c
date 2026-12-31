/* F-159 † fb_probe and F-160 † fb_present_rect: the floor under the GPU section.
 *
 * Both units exist because a machine with a graphics adapter the kernel does not recognise must
 * still have a screen. The probe is what turns the firmware's leftover mode into something the
 * kernel can name; the present is what puts a rectangle of pixels into it.
 *
 * The walk is the same walk pmm_init does over the block: a header, then tags end to end, each
 * one padded to eight bytes, ended by type zero or by the size of the block -- whichever comes
 * first. What makes it safe here is that a tag larger than the block is refused rather than
 * trusted, since the block is a claim by the boot loader and not a guarantee.
 *
 * The mapping is done by vmm_map_mmio, page by page, with write combining: write combining is
 * entry four of the pattern table, already programmed by vmm_init. The physical base is aligned
 * down to a page boundary because vmm_map_mmio refuses an unaligned address, and the pixels
 * start at the offset that alignment removed -- which is kept in `virt` so that a caller never
 * has to know. */

#include "framebuffer.h"

#include <stdint.h>

#include "status.h"
#include "types.h"
#include "vmm.h"

/* bytes per pixel of a depth, or zero when the depth has no unambiguous one: 15 and 16 are two
 * bytes, 24 is three, 32 is four, and anything else (including the 8 of an indexed mode) has no
 * answer here */
static uint32_t fb_bytes_of(uint32_t bpp)
{
    if (bpp == 15U || bpp == 16U) {
        return 2U;
    }

    if (bpp == 24U) {
        return 3U;
    }

    if (bpp == 32U) {
        return 4U;
    }

    return 0U;
}

/* one tag of the block, or null when the walk is over. `offset` is advanced past this tag,
 * padding included. A tag whose size cannot be trusted returns null with `*bad` set, since the
 * caller has to tell "no more tags" from "this block is lying". */
static const mb2_tag_t *fb_next_tag(const mb2_info_t *info, uint32_t *offset, geo_bool_t *bad)
{
    while (*offset + sizeof(mb2_tag_t) <= info->total_size) {
        const mb2_tag_t *tag = (const mb2_tag_t *)(info->tags + *offset);

        if (tag->type == MB2_TAG_END) {
            return 0;
        }

        if (tag->size < sizeof(mb2_tag_t) || (uint64_t)*offset + (uint64_t)tag->size > info->total_size) {
            *bad = GEO_TRUE;
            return 0;
        }

        *offset += (tag->size + 7U) & ~7U;

        return tag;
    }

    return 0;
}

geos_status_t fb_probe(mb2_info_t *info, framebuffer_info_t *out)
{
    if (info == 0 || out == 0) {
        return GEO_E_INVAL;
    }

    /* the block carries a size and a reserved word before the first tag; less than that is not
     * a block, and every field read below would be past its end */
    if (info->total_size < sizeof(mb2_info_t) + sizeof(mb2_tag_t)) {
        return GEO_E_INVAL;
    }

    const mb2_tag_framebuffer_t *tag = 0;
    uint32_t offset = 0;
    geo_bool_t bad = GEO_FALSE;

    for (;;) {
        const mb2_tag_t *next = fb_next_tag(info, &offset, &bad);

        if (bad != GEO_FALSE) {
            return GEO_E_INVAL;
        }

        if (next == 0) {
            break;
        }

        if (next->type == MB2_TAG_FRAMEBUFFER) {
            if (next->size < sizeof(mb2_tag_framebuffer_t)) {
                return GEO_E_INVAL;
            }

            tag = (const mb2_tag_framebuffer_t *)next;
            break;
        }
    }

    /* no tag is the normal answer on an image whose grub.cfg never asked for a video mode, and
     * it is a refusal here rather than an error: there is simply no screen described */
    if (tag == 0) {
        return GEO_E_NODEV;
    }

    if (tag->addr == 0U || tag->framebuffer_type != MB2_FRAMEBUFFER_DIRECT_RGB) {
        return GEO_E_NODEV;
    }

    uint32_t bpp = fb_bytes_of(tag->bpp);

    if (bpp == 0U || tag->width == 0U || tag->height == 0U) {
        return GEO_E_INVAL;
    }

    /* one scan line is width times depth, and a pitch under it is a tag that would have every
     * row of the blit overlap the next */
    uint64_t line = (uint64_t)tag->width * (uint64_t)bpp;

    if ((uint64_t)tag->pitch < line) {
        return GEO_E_INVAL;
    }

    uint64_t bytes = (uint64_t)tag->pitch * (uint64_t)tag->height;

    if (bytes == 0U || bytes > FB_MAX_BYTES) {
        return GEO_E_NODEV;
    }

    /* align down, map from there, and let the pixels start at the offset that was removed */
    phys_addr_t base = tag->addr & ~(PAGE_SIZE - 1U);
    uint64_t lead = tag->addr - base;
    uint64_t len = lead + bytes;
    virt_addr_t window = (virt_addr_t)(FB_WINDOW_VIRT + lead);

    geos_status_t status = vmm_map_mmio((virt_addr_t)FB_WINDOW_VIRT, base, len, GEO_TRUE);

    if (status != GEO_OK) {
        return status;
    }

    out->addr = tag->addr;
    out->virt = window;
    out->size = (len + (PAGE_SIZE - 1U)) & ~(PAGE_SIZE - 1U);
    out->pitch = tag->pitch;
    out->width = tag->width;
    out->height = tag->height;
    out->bpp = tag->bpp;
    out->bytes_per_pixel = (uint8_t)bpp;
    out->framebuffer_type = tag->framebuffer_type;

    for (uint32_t i = 0; i < sizeof(out->reserved); i++) {
        out->reserved[i] = 0U;
    }

    return GEO_OK;
}

geos_status_t fb_present_rect(const framebuffer_info_t *fb, const void *src,
                              uint32_t x, uint32_t y, uint32_t w, uint32_t h)
{
    if (fb == 0 || src == 0 || w == 0U || h == 0U) {
        return GEO_E_INVAL;
    }

    if (fb->virt == 0U || fb->bytes_per_pixel == 0U) {
        return GEO_E_NODEV;
    }

    /* past the edge first, then the far edge: a rectangle that starts off the screen must not
     * have its width added to a coordinate that is already out of range */
    if (x >= fb->width || y >= fb->height) {
        return GEO_E_INVAL;
    }

    if ((uint64_t)x + (uint64_t)w > (uint64_t)fb->width ||
        (uint64_t)y + (uint64_t)h > (uint64_t)fb->height) {
        return GEO_E_INVAL;
    }

    volatile uint8_t *screen = (volatile uint8_t *)fb->virt;
    const uint8_t *from = (const uint8_t *)src;
    uint64_t row_bytes = (uint64_t)w * (uint64_t)fb->bytes_per_pixel;

    for (uint32_t row = 0; row < h; row++) {
        volatile uint8_t *to = screen + (uint64_t)(y + row) * (uint64_t)fb->pitch +
                              (uint64_t)x * (uint64_t)fb->bytes_per_pixel;
        const uint8_t *line = from + (uint64_t)row * row_bytes;

        for (uint64_t i = 0; i < row_bytes; i++) {
            to[i] = line[i];
        }
    }

    return GEO_OK;
}
