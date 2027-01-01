/* The text console on the linear framebuffer.
 *
 * Why it exists: every GEOS key so far has been read from COM1, and a machine without a serial
 * port -- any laptop -- is therefore a machine where the kernel boots and says nothing. This is
 * the unit that makes a bare metal boot observable: the same text, on the screen the firmware
 * already set up, through the two units of framebuffer.c.
 *
 * It is a console, not a window system. One 8x16 cell, 95 glyphs (ASCII 32 to 126, so English
 * code and comments render and so does a French message without its accents -- an accented
 * byte draws the replacement glyph and nothing lies about it), a cursor, a carriage return, a
 * backspace, a tab, a line feed, and scrolling. No colours beyond a foreground and a background,
 * no attributes, no cursor blink: each of those is a piece of a terminal that nothing needs yet.
 *
 * Geometry comes from the mode: columns are the width over eight, rows the height over sixteen,
 * so 1024x768 gives 128 by 48 and a 1920x1080 mode gives 240 by 67.
 *
 * Only the two depths whose pixel layout is unambiguous are accepted, 24 and 32 bits per pixel,
 * both written as B, G, R in memory. A 16 bit mode is refused with GEO_E_NODEV rather than
 * guessed at: the five and six bit channel layouts differ between firmwares and a console that
 * draws the wrong colours is worse than one that says it cannot draw.
 *
 * F-165 † to F-167 †: added during development, not in v1.0 of the reference sheet. */

#ifndef GEOS_GPU_CONSOLE_H
#define GEOS_GPU_CONSOLE_H

#include <stdint.h>

#include "framebuffer.h"
#include "status.h"

/* the cell, fixed by the font: eight pixels across, sixteen down */
#define CONSOLE_CELL_W 8U
#define CONSOLE_CELL_H 16U

/* 0x00RRGGBB, written to the screen as B, G, R. The pair is what a framebuffer console has: a
 * foreground and a background, and nothing else to configure. */
#define CONSOLE_FG 0x00C8C8C8U
#define CONSOLE_BG 0x00000000U

/* The console's whole state, published so that a demo can read the cursor without a second
 * source of truth. `ready` is the only field a caller may trust before an init returned GEO_OK:
 * a console that was never initialised has no `fb` and drawing through it would write to the
 * address zero. */
typedef struct __attribute__((packed)) {
    framebuffer_info_t fb;
    uint32_t cols;      /* characters per line */
    uint32_t rows;      /* lines on the screen */
    uint32_t cx;        /* cursor cell, column */
    uint32_t cy;        /* cursor cell, line */
    uint32_t fg;        /* 0x00RRGGBB */
    uint32_t bg;        /* 0x00RRGGBB */
    uint8_t  ready;
    uint8_t  reserved[3];
} fb_console_t;

extern fb_console_t g_console;

/* F-165.
 *
 * Adopts an already probed screen: computes the grid, paints every pixel with the background --
 * the firmware's mode may hold anything, and a console that inherited a picture would be a
 * console whose first line is unreadable -- and puts the cursor at the top left.
 *
 * Refused with GEO_E_INVAL: a null info, or a screen whose `virt` is zero, which is a screen the
 * probe never mapped. Refused with GEO_E_NODEV: a depth other than 24 or 32 bits, and a mode
 * smaller than one cell in either direction. Nothing is published in `g_console` on failure,
 * except the zeroed state that leaves `ready` false. */
geos_status_t console_init(const framebuffer_info_t *fb);

/* F-166.
 *
 * Draws one character at the cursor and advances it. `\n` is a line feed and a carriage return
 * together, which is what the callers of a kernel console write; `\r` returns to column zero;
 * `\b` steps back one cell and blanks it; `\t` advances to the next multiple of eight; a code
 * point outside 32..126 draws the replacement glyph and advances like any other.
 *
 * A glyph past the right edge wraps to the next line, and a line past the bottom scrolls the
 * screen up by one cell -- the copy is width times depth bytes per line, not the pitch, because
 * the padding of a scan line holds no character and moving it would be work with no reader.
 *
 * Refused with GEO_E_NODEV when the console was never initialised. */
geos_status_t console_putc(char c);

/* F-167.
 *
 * The loop: every character through F-166, stopping at the first refusal and returning it. It is
 * a unit of its own because every caller of a console writes strings and none of them should
 * carry the loop, and because a string that fails halfway must report it rather than look
 * written. */
geos_status_t console_write(const char *s);

#endif /* GEOS_GPU_CONSOLE_H */
