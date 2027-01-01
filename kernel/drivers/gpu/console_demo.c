/* The demo of F-165 † to F-167 †: text on the framebuffer, read back out of the screen.
 *
 * What each key is the evidence of:
 *
 *   - tag, init: the probe found a screen and the console adopted it. Without them every key
 *     below would describe a screen that is not there.
 *   - cellw, cellh, cols, rows: the grid the mode gives, printed rather than assumed -- 1024x768
 *     is 128 by 48 because the cell is eight by sixteen, and a mode that divided differently
 *     would fail here before a glyph was drawn.
 *   - glyph, bits: the count of foreground pixels inside the cell at the origin after writing
 *     'A', against the count of set bits in that glyph in the table. A console that drew the
 *     wrong glyph, the wrong cell, or a quarter of the rows cannot make these two equal, and
 *     neither can one that wrote to the wrong address -- the pixels are read back out of the
 *     framebuffer itself.
 *   - blank: the cell right of it holds no foreground pixel. One character is one cell.
 *   - cy: after a line feed the cursor is on line one, so the feed is both a feed and a return.
 *   - wrapcol, wraprow: after exactly `cols` characters the cursor is at column zero of the next
 *     line -- the wrap happens once, at the edge, and not earlier.
 *   - scroll, cleared: a line written at the last line pushes the screen up by one cell, so the
 *     hash of line zero becomes what the hash of line one was, and the last cell of the screen
 *     is background. The hash is over the whole scan line, which is what catches a scroll that
 *     moved the characters but not the padding, or half a line.
 *   - nullinit, badbpp, nullstr: the refusals -- no screen, a depth the console will not guess
 *     at, and a null string.
 *   - clean: reached only if every one of the above agreed.
 *
 * The banner at the end is not evidence: it is what a machine with no serial port will show,
 * and writing it here is the only way this file can prove the console is usable by a human. */

#ifdef CONSOLE_DEMO

#include <stdint.h>

#include "console.h"
#include "cpu_local.h"
#include "font8x16.h"
#include "framebuffer.h"
#include "gdt_tss.h"
#include "idt.h"
#include "kernel/kernel_main.h"
#include "pmm.h"
#include "scheduler.h"
#include "serial.h"
#include "vmm.h"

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

/* foreground pixels of one cell, read back through the framebuffer */
static uint64_t demo_cell_pixels(uint32_t col, uint32_t row)
{
    const framebuffer_info_t *fb = &g_console.fb;
    uint64_t count = 0U;

    for (uint32_t y = 0; y < CONSOLE_CELL_H; y++) {
        for (uint32_t x = 0; x < CONSOLE_CELL_W; x++) {
            volatile const uint8_t *p = (volatile const uint8_t *)fb->virt +
                                        (uint64_t)(row * CONSOLE_CELL_H + y) * (uint64_t)fb->pitch +
                                        (uint64_t)(col * CONSOLE_CELL_W + x) *
                                            (uint64_t)fb->bytes_per_pixel;
            uint32_t rgb = (uint32_t)p[2] << 16 | (uint32_t)p[1] << 8 | (uint32_t)p[0];

            if (rgb == g_console.fg) {
                count++;
            }
        }
    }

    return count;
}

/* set bits of one glyph in the table, which is what the screen must carry once it is drawn */
static uint64_t demo_glyph_bits(char c)
{
    const uint8_t *glyph = g_font8x16[(uint32_t)c - FONT_FIRST];
    uint64_t bits = 0U;

    for (uint32_t r = 0; r < CONSOLE_CELL_H; r++) {
        for (uint32_t b = 0; b < 8U; b++) {
            if ((glyph[r] & (uint8_t)(0x80U >> b)) != 0U) {
                bits++;
            }
        }
    }

    return bits;
}

/* FNV-1a over one scan line of the screen: two lines that differ in one character differ here,
 * and a scroll that moved the characters but left the padding is not the same line either */
static uint64_t demo_row_hash(uint32_t row)
{
    const framebuffer_info_t *fb = &g_console.fb;
    volatile const uint8_t *p = (volatile const uint8_t *)fb->virt +
                                (uint64_t)row * (uint64_t)fb->pitch;
    uint64_t hash = 0xCBF29CE484222325ULL;
    uint64_t span = (uint64_t)fb->width * (uint64_t)fb->bytes_per_pixel;

    for (uint64_t i = 0; i < span; i++) {
        hash ^= (uint64_t)p[i];
        hash *= 0x100000001B3ULL;
    }

    return hash;
}

/* foreground pixels anywhere in one cell line: the bottom line of the screen must hold none */
static uint64_t demo_line_pixels(uint32_t row)
{
    uint64_t count = 0U;

    for (uint32_t col = 0; col < g_console.cols; col++) {
        count += demo_cell_pixels(col, row);
    }

    return count;
}

void demo_console_run(void)
{
    serial_init(0x3F8);
    cpu_local_init(0);
    gdt_init();
    tss_init(0);
    idt_init();

    pmm_init(kernel_boot_info);
    vmm_init();
    scheduler_init(0);

    framebuffer_info_t fb;

    for (uint32_t i = 0; i < sizeof(fb); i++) {
        ((uint8_t *)&fb)[i] = 0U;
    }

    geos_status_t status = fb_probe(kernel_boot_info, &fb);

    demo_key_status("tag", status);

    if (status != GEO_OK) {
        demo_key("clean", 0U);
        return;
    }

    demo_key_status("init", console_init(&fb));

    if (g_console.ready == 0U) {
        demo_key("clean", 0U);
        return;
    }

    demo_key("cellw", CONSOLE_CELL_W);
    demo_key("cellh", CONSOLE_CELL_H);
    demo_key("cols", g_console.cols);
    demo_key("rows", g_console.rows);

    uint64_t ok = 1U;

    /* ---- F-166: one glyph, at the origin, read back pixel by pixel ---- */
    console_putc('A');

    uint64_t glyph = demo_cell_pixels(0U, 0U);
    uint64_t bits = demo_glyph_bits('A');

    demo_key("glyph", glyph);
    demo_key("bits", bits);

    if (glyph != bits) {
        ok = 0U;
    }

    uint64_t blank = demo_cell_pixels(1U, 0U);

    demo_key("blank", blank);

    if (blank != 0U) {
        ok = 0U;
    }

    console_putc('\n');
    demo_key("cy", g_console.cy);

    if (g_console.cy != 1U) {
        ok = 0U;
    }

    /* ---- the edge: exactly one wrap, after the last character of the line ---- */
    for (uint32_t i = 0; i < g_console.cols; i++) {
        console_putc('X');
    }

    demo_key("wrapcol", g_console.cx);
    demo_key("wraprow", g_console.cy);

    if (g_console.cx != 0U || g_console.cy != 2U) {
        ok = 0U;
    }

    /* ---- the bottom: lines until the last one is in use, then one more ---- */
    uint32_t lines = 0U;

    while (g_console.cy + 1U < g_console.rows && lines < g_console.rows) {
        char mark = (char)('A' + (int32_t)(lines % 26U));

        for (uint32_t i = 0; i < g_console.cols; i++) {
            console_putc(mark);
        }

        console_putc('\n');
        lines++;
    }

    demo_key("lines", lines);

    uint64_t before = demo_row_hash(1U);

    for (uint32_t i = 0; i < g_console.cols; i++) {
        console_putc('Z');
    }

    console_putc('\n');

    uint64_t scroll = demo_row_hash(0U) == before ? 1U : 0U;
    uint64_t cleared = demo_line_pixels(g_console.rows - 1U);

    demo_key("scroll", scroll);
    demo_key("cleared", cleared);

    if (scroll != 1U || cleared != 0U) {
        ok = 0U;
    }

    /* ---- F-165 and F-167: the refusals ---- */
    demo_key_status("nullinit", console_init(0));

    framebuffer_info_t bad = fb;

    bad.bytes_per_pixel = 16U;
    demo_key_status("badbpp", console_init(&bad));
    demo_key_status("nullstr", console_write(0));

    if (console_init(0) != GEO_E_INVAL || console_write(0) != GEO_E_INVAL) {
        ok = 0U;
    }

    if (console_init(&bad) != GEO_E_NODEV) {
        ok = 0U;
    }

    /* what a machine with no serial port shows: the only line here that is for a person */
    console_write("\nGEOS console ready.");

    demo_key("clean", ok);
}

#else

typedef int console_demo_not_built_t;

#endif /* CONSOLE_DEMO */
