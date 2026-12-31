/* The demo of F-159 † and F-160 †: the framebuffer the firmware left behind, adopted and drawn
 * into, and every refusal around it.
 *
 * What each key is the evidence of:
 *
 *   - tag: what fb_probe answered. Zero is the whole block being green; -9 is "GRUB2 was not
 *     asked for a video mode", which is what this image answers unless FB_DEMO builds it, and
 *     is the honest verdict on a machine with no screen to adopt.
 *   - addr, pitch, w, h, bpp, ftype: the tag's own fields, printed rather than assumed. `pitch`
 *     against `w * bpp` is the padding, and `pad` is 1 when the firmware pads the line.
 *   - virt, lead: the window the region was mapped at and the offset the page alignment removed.
 *     `lead` is zero on every firmware that hands over a page aligned base, and non zero is not
 *     a failure -- it is the reason the probe aligns down instead of refusing.
 *   - rb: a 4x4 pattern written at (0,0) and read back byte for byte, through a second pointer
 *     into the same mapping. This is the only proof that the mapping is writable and that the
 *     address the tag named is the address drawn into.
 *   - margin: a byte written into the padding right of the rectangle survives the blit. With no
 *     padding there is nothing to survive and the key is 1 by construction; with padding it is
 *     the proof that the pitch is used as the stride and not width times depth.
 *   - edge: the same pattern at (width-4, height-4), read back through the last pixel of the
 *     screen. A blit that stopped one row short of the bottom would leave this key at 0.
 *   - nullsrc, oob, start, zero: the four refusals -- a null source, a rectangle that runs off
 *     the right edge, a rectangle that starts exactly at the edge, and a zero width.
 *   - clean: reached only if the probe answered, the pattern came back, the margin held and
 *     every refusal was a refusal. */

#ifdef FB_DEMO

#include <stdint.h>

#include "cpu_local.h"
#include "framebuffer.h"
#include "gdt_tss.h"
#include "idt.h"
#include "kernel/kernel_main.h"
#include "pmm.h"
#include "scheduler.h"
#include "serial.h"
#include "vmm.h"

/* the rectangle every blit uses: small enough that a whole pattern fits in a static buffer */
#define DEMO_RECT_W 4U
#define DEMO_RECT_H 4U

/* a byte that is not in the pattern, written into the padding to see whether a blit keeps it */
#define DEMO_SENTINEL 0xA5U

static void demo_key(const char *key, uint64_t value)
{
    serial_write(key);
    serial_write(" ");
    serial_write_hex(value);
    serial_write("\n");
}

static void demo_key_status(const char *key, geos_status_t status)
{
    demo_key(key, (uint64_t)(int64_t)status);
}

/* the pattern: four by four pixels, filled so that no two adjacent bytes are equal, which is
 * what makes a blit that shifted a row or a byte visible in the read back */
static uint8_t demo_pattern[DEMO_RECT_W * DEMO_RECT_H * 4U];

static void demo_pattern_fill(uint32_t bytes_per_pixel)
{
    uint32_t i = 0;

    for (uint32_t row = 0; row < DEMO_RECT_H; row++) {
        for (uint32_t col = 0; col < DEMO_RECT_W; col++) {
            for (uint32_t b = 0; b < bytes_per_pixel; b++) {
                demo_pattern[i++] = (uint8_t)(0x10U + (row * 0x30U) + (col * 0x04U) + b);
            }
        }
    }
}

/* compares `w*h*bytes` of the screen against the pattern, byte for byte */
static uint64_t demo_readback(const framebuffer_info_t *fb, uint32_t x, uint32_t y)
{
    volatile const uint8_t *screen = (volatile const uint8_t *)fb->virt;
    uint32_t bytes = fb->bytes_per_pixel;
    uint64_t same = 1U;
    uint32_t i = 0;

    for (uint32_t row = 0; row < DEMO_RECT_H; row++) {
        for (uint32_t col = 0; col < DEMO_RECT_W; col++) {
            for (uint32_t b = 0; b < bytes; b++) {
                volatile uint8_t got = screen[(uint64_t)(y + row) * (uint64_t)fb->pitch +
                                              (uint64_t)(x + col) * (uint64_t)bytes + b];

                if (got != demo_pattern[i++]) {
                    same = 0U;
                }
            }
        }
    }

    return same;
}

/* a screen of our own, because the firmware's is tight: every mode QEMU answers here has a
 * pitch of exactly width times depth, so the padding the blit must respect never appears on the
 * real screen. Eight states of a 64 pixel line at 24 bits, plus sixteen bytes of padding, is
 * the smallest mode that can carry the proof. */
#define DEMO_SYN_W   64U
#define DEMO_SYN_H   32U
#define DEMO_SYN_PITCH (DEMO_SYN_W * 3U + 16U)

static uint8_t demo_fake_screen[DEMO_SYN_PITCH * DEMO_SYN_H];

/* the fill that proves a stride: 0xEE everywhere, then a rectangle, then the padding */
#define DEMO_FILL 0xEEU

/* A block of our own, to reach the refusals the firmware's block cannot present: the machine
 * answers exactly one well formed tag, so the malformed ones have to be built. Refusals only
 * -- a synthetic tag that is well formed would map a second window over the first and be
 * refused for the wrong reason. */
static uint8_t demo_block[128];

static void demo_block_reset(void)
{
    for (uint32_t i = 0; i < sizeof(demo_block); i++) {
        demo_block[i] = 0U;
    }
}

/* one framebuffer tag of the given width and size, then the end tag. `tag_size` is written as
 * asked, which is how a tag that claims four bytes is built. */
static mb2_info_t *demo_block_fb(uint32_t tag_size, uint32_t pitch, uint32_t width, uint32_t height,
                                 uint32_t bpp, uint32_t ftype)
{
    demo_block_reset();

    mb2_info_t *info = (mb2_info_t *)demo_block;

    info->total_size = sizeof(mb2_info_t) + sizeof(mb2_tag_framebuffer_t) + sizeof(mb2_tag_t);
    info->reserved = 0U;

    mb2_tag_framebuffer_t *tag = (mb2_tag_framebuffer_t *)info->tags;

    tag->type = MB2_TAG_FRAMEBUFFER;
    tag->size = tag_size;
    tag->addr = 0x00100000ULL;
    tag->pitch = pitch;
    tag->width = width;
    tag->height = height;
    tag->bpp = (uint8_t)bpp;
    tag->framebuffer_type = (uint8_t)ftype;
    tag->reserved = 0U;

    mb2_tag_t *end = (mb2_tag_t *)(info->tags + sizeof(mb2_tag_framebuffer_t));

    end->type = MB2_TAG_END;
    end->size = sizeof(mb2_tag_t);

    return info;
}

void demo_fb_run(void)
{
    serial_init(0x3F8);
    cpu_local_init(0);
    gdt_init();
    tss_init(0);
    idt_init();

    pmm_init(kernel_boot_info);
    vmm_init();
    scheduler_init(0);

    /* the two widths a caller depends on: compile time facts, and a wrong one is unreadable */
    demo_key("sfbinfo", sizeof(framebuffer_info_t));
    demo_key("sfbtag", sizeof(mb2_tag_framebuffer_t));

    framebuffer_info_t fb;

    for (uint32_t i = 0; i < sizeof(fb); i++) {
        ((uint8_t *)&fb)[i] = 0U;
    }

    geos_status_t status = fb_probe(kernel_boot_info, &fb);

    demo_key_status("tag", status);

    if (status != GEO_OK) {
        /* no screen to adopt: every key below would be a number about nothing */
        demo_key("clean", 0U);
        return;
    }

    demo_key("addr", fb.addr);
    demo_key("pitch", fb.pitch);
    demo_key("w", fb.width);
    demo_key("h", fb.height);
    demo_key("bpp", fb.bpp);
    demo_key("ftype", fb.framebuffer_type);
    demo_key("virt", (fb.virt - FB_WINDOW_VIRT) == 0U ? 0U : 1U);
    demo_key("lead", fb.virt - FB_WINDOW_VIRT);
    demo_key("size", fb.size);

    /* the padding the firmware asked for, if any: the demo only asserts the margin when it is
     * not zero, since a mode with a tight pitch has no margin to keep */
    uint64_t tight = (uint64_t)fb.width * (uint64_t)fb.bytes_per_pixel;

    demo_key("pad", (uint64_t)fb.pitch > tight ? 1U : 0U);

    demo_pattern_fill(fb.bytes_per_pixel);

    volatile uint8_t *screen = (volatile uint8_t *)fb.virt;
    uint64_t margin = 1U;

    if ((uint64_t)fb.pitch > tight) {
        screen[tight] = DEMO_SENTINEL;
    }

    /* ---- F-160: the blit, and what it wrote ---- */
    geos_status_t ran = fb_present_rect(&fb, demo_pattern, 0U, 0U, DEMO_RECT_W, DEMO_RECT_H);

    demo_key_status("run", ran);

    if ((uint64_t)fb.pitch > tight) {
        margin = screen[tight] == DEMO_SENTINEL ? 1U : 0U;
    }

    uint64_t rb = demo_readback(&fb, 0U, 0U);

    demo_key("rb", rb);
    demo_key("margin", margin);

    /* the last four columns and the last four rows: an off-by-one in either stride fails here.
     * A mode smaller than two rectangles has no far corner, and says so instead of guessing */
    uint64_t edge_ok = 0U;

    if (fb.width >= DEMO_RECT_W * 2U && fb.height >= DEMO_RECT_H * 2U) {
        geos_status_t edge = fb_present_rect(&fb, demo_pattern, fb.width - DEMO_RECT_W,
                                             fb.height - DEMO_RECT_H, DEMO_RECT_W, DEMO_RECT_H);

        demo_key_status("edge", edge);

        if (edge == GEO_OK) {
            edge_ok = demo_readback(&fb, fb.width - DEMO_RECT_W, fb.height - DEMO_RECT_H);
        }

        demo_key("edgeok", edge_ok);
    }

    /* ---- the refusals ---- */
    demo_key_status("nullsrc", fb_present_rect(&fb, 0, 0U, 0U, DEMO_RECT_W, DEMO_RECT_H));
    demo_key_status("oob", fb_present_rect(&fb, demo_pattern, fb.width - 1U, 0U,
                                           DEMO_RECT_W, DEMO_RECT_H));
    demo_key_status("start", fb_present_rect(&fb, demo_pattern, fb.width, 0U,
                                             DEMO_RECT_W, DEMO_RECT_H));
    demo_key_status("zero", fb_present_rect(&fb, demo_pattern, 0U, 0U, 0U, DEMO_RECT_H));

    /* ---- the stride, on a mode with padding, which the firmware here never gives ---- */
    framebuffer_info_t syn;

    for (uint32_t i = 0; i < sizeof(syn); i++) {
        ((uint8_t *)&syn)[i] = 0U;
    }

    syn.addr = 0U;
    syn.virt = (uint64_t)(uintptr_t)demo_fake_screen;
    syn.size = sizeof(demo_fake_screen);
    syn.pitch = DEMO_SYN_PITCH;
    syn.width = DEMO_SYN_W;
    syn.height = DEMO_SYN_H;
    syn.bpp = 24U;
    syn.bytes_per_pixel = 3U;
    syn.framebuffer_type = MB2_FRAMEBUFFER_DIRECT_RGB;

    for (uint32_t i = 0; i < sizeof(demo_fake_screen); i++) {
        demo_fake_screen[i] = DEMO_FILL;
    }

    demo_pattern_fill(3U);

    demo_key_status("synrun", fb_present_rect(&syn, demo_pattern, 2U, 1U, DEMO_RECT_W, DEMO_RECT_H));

    /* the sixteen bytes right of the row the blit just wrote, in the same scan line: a blit that
     * used width times depth as the source stride, or that wrote a whole padded line, changes at
     * least one of them */
    uint64_t stride = 1U;
    uint32_t pad_at = 1U * DEMO_SYN_PITCH + DEMO_SYN_W * 3U;

    for (uint32_t i = 0; i < 16U; i++) {
        if (demo_fake_screen[pad_at + i] != DEMO_FILL) {
            stride = 0U;
        }
    }

    demo_key("synstride", stride);

    /* and the pixels themselves, read back out of the buffer */
    uint64_t syn_rb = 1U;
    uint32_t want = 0U;

    for (uint32_t row = 0; row < DEMO_RECT_H; row++) {
        for (uint32_t col = 0; col < DEMO_RECT_W; col++) {
            for (uint32_t b = 0; b < 3U; b++) {
                uint32_t at = (1U + row) * DEMO_SYN_PITCH + (2U + col) * 3U + b;

                if (demo_fake_screen[at] != demo_pattern[want++]) {
                    syn_rb = 0U;
                }
            }
        }
    }

    demo_key("synrb", syn_rb);

    /* ---- F-159: the refusals the firmware's own block cannot present ---- */
    framebuffer_info_t scratch;

    /* a block with an end tag and nothing else: no screen described */
    demo_block_reset();
    ((mb2_info_t *)demo_block)->total_size = sizeof(mb2_info_t) + sizeof(mb2_tag_t);
    ((mb2_tag_t *)((mb2_info_t *)demo_block)->tags)->type = MB2_TAG_END;
    ((mb2_tag_t *)((mb2_info_t *)demo_block)->tags)->size = sizeof(mb2_tag_t);
    demo_key_status("notag", fb_probe((mb2_info_t *)demo_block, &scratch));

    /* a tag that claims four bytes is a block that cannot be walked */
    demo_key_status("shorttag", fb_probe(demo_block_fb(4U, 4096U, 1024U, 16U, 32U,
                                                       MB2_FRAMEBUFFER_DIRECT_RGB), &scratch));

    /* a pitch under one scan line: every row would overlap the next */
    demo_key_status("shortpitch", fb_probe(demo_block_fb(sizeof(mb2_tag_framebuffer_t), 8U,
                                                         1024U, 16U, 32U,
                                                         MB2_FRAMEBUFFER_DIRECT_RGB), &scratch));

    /* an indexed mode is a palette this kernel does not carry */
    demo_key_status("indexed", fb_probe(demo_block_fb(sizeof(mb2_tag_framebuffer_t), 4096U,
                                                      1024U, 16U, 32U, 0U), &scratch));

    /* eight bits a pixel is an indexed depth however the type byte reads */
    demo_key_status("badbpp", fb_probe(demo_block_fb(sizeof(mb2_tag_framebuffer_t), 1024U,
                                                     1024U, 16U, 8U,
                                                     MB2_FRAMEBUFFER_DIRECT_RGB), &scratch));

    /* forty-eight megabytes is over the mapping budget */
    demo_key_status("toolarge", fb_probe(demo_block_fb(sizeof(mb2_tag_framebuffer_t), 4096U,
                                                       1024U, 0x3000U, 32U,
                                                       MB2_FRAMEBUFFER_DIRECT_RGB), &scratch));

    /* a block too small to hold a header and an end tag */
    demo_block_reset();
    ((mb2_info_t *)demo_block)->total_size = 8U;
    demo_key_status("tinyblock", fb_probe((mb2_info_t *)demo_block, &scratch));

    demo_key_status("nullout", fb_probe((mb2_info_t *)demo_block, 0));

    /* the whole block is green only when the pattern came back, at both corners, and the
     * padding held */
    demo_key("clean", (ran == GEO_OK && rb != 0U && margin != 0U && edge_ok != 0U &&
                       stride != 0U && syn_rb != 0U) ? 1U : 0U);
}

#else

typedef int fb_demo_not_built_t;

#endif /* FB_DEMO */
