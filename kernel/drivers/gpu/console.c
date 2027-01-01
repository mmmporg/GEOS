/* F-165 † console_init, F-166 † console_putc, F-167 † console_write: text on the framebuffer.
 *
 * Three units over one state, in the order they are used: adopt the mode, draw a character,
 * draw a string. The glyphs are a bitmap (font8x16.h) and the cell is fixed by it, which is why
 * the geometry is a division and not a layout decision.
 *
 * Everything below writes through volatile pointers: the framebuffer is a write combining
 * mapping, the CPU is allowed to hold a store until it likes, and a compiler that decided to
 * merge two pixel stores would be merging them into device memory it does not own. */

#include "console.h"

#include <stdint.h>

#include "font8x16.h"
#include "status.h"

fb_console_t g_console;

/* one pixel, at the depth the mode gave. Only the two depths console_init accepts reach here. */
static void con_pixel(uint32_t x, uint32_t y, uint32_t rgb)
{
    volatile uint8_t *dst = (volatile uint8_t *)g_console.fb.virt +
                            (uint64_t)y * (uint64_t)g_console.fb.pitch +
                            (uint64_t)x * (uint64_t)g_console.fb.bytes_per_pixel;

    dst[0] = (uint8_t)(rgb & 0xFFU);          /* blue */
    dst[1] = (uint8_t)((rgb >> 8) & 0xFFU);   /* green */
    dst[2] = (uint8_t)((rgb >> 16) & 0xFFU);  /* red */

    if (g_console.fb.bytes_per_pixel == 4U) {
        dst[3] = 0xFFU;                       /* the fourth byte is not a colour, it is padding */
    }
}

/* a filled rectangle of cells, in pixels: the background is laid before any glyph so that a
 * character drawn over another one replaces it instead of sitting inside it */
static void con_fill(uint32_t x, uint32_t y, uint32_t w, uint32_t h, uint32_t rgb)
{
    for (uint32_t row = 0; row < h; row++) {
        for (uint32_t col = 0; col < w; col++) {
            con_pixel(x + col, y + row, rgb);
        }
    }
}

/* the glyph of a code point, or the replacement for one the table does not carry */
static const uint8_t *con_glyph(char c)
{
    uint32_t code = (uint8_t)c;

    if (code < FONT_FIRST || code > FONT_LAST) {
        code = (uint32_t)'?';
    }

    return g_font8x16[code - FONT_FIRST];
}

/* one cell: the glyph's sixteen rows, the background behind every unlit bit */
static void con_draw_cell(uint32_t col, uint32_t row, char c)
{
    const uint8_t *glyph = con_glyph(c);
    uint32_t x = col * CONSOLE_CELL_W;
    uint32_t y = row * CONSOLE_CELL_H;

    for (uint32_t r = 0; r < CONSOLE_CELL_H; r++) {
        uint8_t bits = glyph[r];

        for (uint32_t b = 0; b < CONSOLE_CELL_W; b++) {
            uint32_t lit = (uint32_t)(bits & (uint8_t)(0x80U >> b));

            con_pixel(x + b, y + r, lit != 0U ? g_console.fg : g_console.bg);
        }
    }
}

/* one line up: every scan line but the first moves down by a cell, and the last cell of the
 * screen becomes background. Width times depth is the span, since the padding right of the last
 * character is never drawn into and moving it would be bytes copied for no reader. */
static void con_scroll(void)
{
    uint64_t span = (uint64_t)g_console.fb.width * (uint64_t)g_console.fb.bytes_per_pixel;

    for (uint32_t y = CONSOLE_CELL_H; y < g_console.fb.height; y++) {
        volatile uint8_t *to = (volatile uint8_t *)g_console.fb.virt +
                               (uint64_t)(y - CONSOLE_CELL_H) * (uint64_t)g_console.fb.pitch;
        volatile uint8_t *from = (volatile uint8_t *)g_console.fb.virt +
                                 (uint64_t)y * (uint64_t)g_console.fb.pitch;

        for (uint64_t i = 0; i < span; i++) {
            to[i] = from[i];
        }
    }

    con_fill(0U, (g_console.rows - 1U) * CONSOLE_CELL_H, g_console.fb.width, CONSOLE_CELL_H,
             g_console.bg);

    g_console.cy = g_console.rows - 1U;
}

/* a line feed: column zero, one line down, one scroll when the last line was already in use */
static void con_newline(void)
{
    g_console.cx = 0U;

    if (g_console.cy + 1U >= g_console.rows) {
        con_scroll();
    } else {
        g_console.cy++;
    }
}

geos_status_t console_init(const framebuffer_info_t *fb)
{
    if (fb == 0 || fb->virt == 0U) {
        return GEO_E_INVAL;
    }

    if (fb->bytes_per_pixel != 3U && fb->bytes_per_pixel != 4U) {
        return GEO_E_NODEV;
    }

    uint32_t cols = fb->width / CONSOLE_CELL_W;
    uint32_t rows = fb->height / CONSOLE_CELL_H;

    if (cols == 0U || rows == 0U) {
        return GEO_E_NODEV;
    }

    g_console.fb = *fb;
    g_console.cols = cols;
    g_console.rows = rows;
    g_console.cx = 0U;
    g_console.cy = 0U;
    g_console.fg = CONSOLE_FG;
    g_console.bg = CONSOLE_BG;
    g_console.ready = 1U;

    for (uint32_t i = 0; i < sizeof(g_console.reserved); i++) {
        g_console.reserved[i] = 0U;
    }

    /* the whole mode, not just the grid: the firmware may have left a picture behind, and a
     * console that inherited one would have its first line drawn over it */
    con_fill(0U, 0U, fb->width, fb->height, g_console.bg);

    return GEO_OK;
}

geos_status_t console_putc(char c)
{
    if (g_console.ready == 0U) {
        return GEO_E_NODEV;
    }

    if (c == '\n') {
        con_newline();
        return GEO_OK;
    }

    if (c == '\r') {
        g_console.cx = 0U;
        return GEO_OK;
    }

    if (c == '\b') {
        if (g_console.cx > 0U) {
            g_console.cx--;
            con_fill(g_console.cx * CONSOLE_CELL_W, g_console.cy * CONSOLE_CELL_H,
                     CONSOLE_CELL_W, CONSOLE_CELL_H, g_console.bg);
        }

        return GEO_OK;
    }

    if (c == '\t') {
        uint32_t next = (g_console.cx + 8U) & ~7U;

        while (g_console.cx < next && g_console.cx < g_console.cols) {
            con_fill(g_console.cx * CONSOLE_CELL_W, g_console.cy * CONSOLE_CELL_H,
                     CONSOLE_CELL_W, CONSOLE_CELL_H, g_console.bg);
            g_console.cx++;
        }

        if (g_console.cx >= g_console.cols) {
            con_newline();
        }

        return GEO_OK;
    }

    con_draw_cell(g_console.cx, g_console.cy, c);

    g_console.cx++;

    if (g_console.cx >= g_console.cols) {
        con_newline();
    }

    return GEO_OK;
}

geos_status_t console_write(const char *s)
{
    if (s == 0) {
        return GEO_E_INVAL;
    }

    while (*s != '\0') {
        geos_status_t status = console_putc(*s);

        if (status != GEO_OK) {
            return status;
        }

        s++;
    }

    return GEO_OK;
}
