/* The linear framebuffer, and why it is a unit of its own.
 *
 * The sheet's GPU section (F-118 to F-123) assumes a device that answers commands. A machine
 * whose graphics adapter the kernel does not recognise has no such device, and the alternative
 * to a driver for it is not "no screen" but "the screen the firmware already set up": a region
 * of physical memory, a pitch, a width, a height, a depth, and nothing else. That is the whole
 * of what GRUB2 hands over in tag type 8 of the multiboot2 block, and this unit is what reads
 * it and what can draw into it.
 *
 * Two things it is deliberately not: it is not a console (there is no font here, and text on
 * this screen is a later concern), and it is not a GPU backend yet. It is the floor: present
 * without a queue, refuse a command buffer instead of pretending to take one.
 *
 * Layout, from the specification (multiboot2 §3.6.8, tag type 8):
 *
 *   u32 type = 8, u32 size, u64 addr, u32 pitch, u32 width, u32 height, u8 bpp, u8 type,
 *   u16 reserved
 *
 * `pitch` is bytes per scan line and is *not* width times depth: firmware pads the line, and a
 * blit that assumes equality shears the image on exactly the machines that pad. `type` is 0 for
 * indexed, 1 for direct RGB, 2 for EGA text; only 1 is accepted here, and the other two are
 * refused with GEO_E_NODEV rather than drawn into.
 *
 * F-159 † and F-160 †: added during development, not in v1.0 of the reference sheet, which has
 * no graphics at all without a GPU. */

#ifndef GEOS_GPU_FRAMEBUFFER_H
#define GEOS_GPU_FRAMEBUFFER_H

#include <stdint.h>

#include "multiboot2.h"
#include "status.h"
#include "types.h"

/* the window in the kernel half, next to PCI's 0xFFFF91, NVMe's 0xFFFF92 and HDA's 0xFFFF93.
 * One framebuffer, one address; a second screen on a second adapter is a v2 question. */
#define FB_WINDOW_VIRT 0xFFFF940000000000ULL

/* What a probe will map at most. 32 MiB covers 3840x2160 at 32 bits (33 MiB is just over, so
 * a 4K panel is refused -- deliberately: page by page mapping of 33 MiB at boot is a second of
 * the boot budget for a mode the engine does not ask for). */
#define FB_MAX_BYTES (32ULL * 1024ULL * 1024ULL)

/* multiboot2 tag type 8, the one this unit reads. The other tag numbers live in
 * kernel/mm/include/multiboot2.h; this one arrived with the graphics work, not with F-040. */
#define MB2_TAG_FRAMEBUFFER 8U

/* multiboot2's own field, `framebuffer_type`: 1 is direct RGB and the only one accepted */
#define MB2_FRAMEBUFFER_DIRECT_RGB 1U

/* The tag, exactly as it arrives: 32 bytes including the header, a u16 of padding closing it
 * two bytes of type and depth. */
typedef struct __attribute__((packed)) {
    uint32_t type;
    uint32_t size;
    uint64_t addr;          /* physical, as the firmware left it */
    uint32_t pitch;         /* bytes per scan line, padding included */
    uint32_t width;         /* pixels per line */
    uint32_t height;        /* scan lines */
    uint8_t  bpp;           /* 15, 16, 24 or 32 */
    uint8_t  framebuffer_type;
    uint16_t reserved;
} mb2_tag_framebuffer_t;

_Static_assert(sizeof(mb2_tag_framebuffer_t) == 32, "tag type 8 is 32 bytes: 20 of fields and 12 of header");

/* What a caller gets back: the tag's fields, plus the virtual address the region is mapped at
 * and the byte count that mapping covers. `virt` is zero when `fb_probe` failed, which is why a
 * probe result is never read without its status. */
typedef struct __attribute__((packed)) {
    phys_addr_t addr;       /* physical base, as reported */
    uint64_t    virt;       /* kernel window address of the first pixel */
    uint64_t    size;       /* bytes mapped, page rounded */
    uint32_t    pitch;      /* bytes per scan line */
    uint32_t    width;      /* pixels per line */
    uint32_t    height;     /* scan lines */
    uint32_t    bpp;        /* 15, 16, 24 or 32 */
    uint8_t     bytes_per_pixel;
    uint8_t     framebuffer_type;   /* 1, always, or the probe refused */
    uint8_t     reserved[6];
} framebuffer_info_t;

_Static_assert(sizeof(framebuffer_info_t) == 48, "the info block is a wire contract for the demo");

/* F-159.
 *
 * Reads tag type 8 out of the block GRUB2 handed over and adopts the region it names: the tag
 * is validated, the bytes are mapped into the kernel half at FB_WINDOW_VIRT with write
 * combining (a framebuffer written through uncached mappings is an order of magnitude slower
 * for no benefit), and `out` is filled in.
 *
 * Refused with GEO_E_INVAL, before anything is mapped: a null block, a null result, a total
 * size too small to hold a header and an end tag, a tag whose size is under eight bytes or
 * runs past the end of the block, a pitch smaller than one scan line of the depth it claims,
 * a depth that is not 15, 16, 24 or 32, and a zero width or height.
 *
 * Refused with GEO_E_NODEV: no tag type 8 in the block at all (GRUB2 was not asked for a video
 * mode -- tools/iso/grub.cfg does not ask, so this is the normal answer on today's image), a
 * `framebuffer_type` that is not direct RGB, a region larger than FB_MAX_BYTES, and a zero
 * physical base.
 *
 * GEO_E_NOMEM comes from the mapping itself, when a table frame is not available; the failure
 * is the mapping's, and nothing is published in `out` in any failure case. */
geos_status_t fb_probe(mb2_info_t *info, framebuffer_info_t *out);

/* F-160.
 *
 * Copies a rectangle from a tightly packed source -- rows of exactly `w` pixels, no padding --
 * into the framebuffer at (`x`, `y`), one scan line at a time, at the destination's pitch. The
 * source needs no alignment and does not move; the copy is byte wide because the destination is
 * device memory behind a write combining mapping and a wider store buys nothing there.
 *
 * `h` and `w` are pixels, `bytes_per_pixel` comes from the probe. A rect larger than the screen
 * is refused rather than clipped: a caller that computed an off-screen rectangle has a bug, and
 * clipping it would hide that bug under a picture that looks nearly right.
 *
 * Refused with GEO_E_INVAL: a null info, a null source, a zero width or height, an x or y past
 * the edge, and a rectangle that runs past the right or bottom edge (checked in that order, so
 * the additions cannot overflow a 32 bit coordinate). Refused with GEO_E_NODEV when the probe
 * that built `info` never mapped anything. */
geos_status_t fb_present_rect(const framebuffer_info_t *fb, const void *src,
                              uint32_t x, uint32_t y, uint32_t w, uint32_t h);

#endif /* GEOS_GPU_FRAMEBUFFER_H */
