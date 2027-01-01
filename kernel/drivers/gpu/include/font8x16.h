/* The 8x16 console font: ASCII 32 to 126, one glyph per entry, sixteen rows of eight bits.
 *
 * Each byte is one row of the cell and the most significant bit is the leftmost pixel, which
 * is the order a human reads a row in and the order the console blits it. Generated code:
 * tools/font8x16.ps1 rendered it from Ubuntu Mono at 15 pixels with single-bit grid fitting
 * and fitted the whole set to the cell with one translation, so the bitmap is reviewable and
 * reproducible. The typeface is under the Ubuntu Font Licence; what ships here is the bitmap.
 *
 * A code point outside this range has no glyph: the console draws the replacement below. */

#ifndef GEOS_GPU_FONT8X16_H
#define GEOS_GPU_FONT8X16_H

#include <stdint.h>

/* first and last code point the table covers */
#define FONT_FIRST 32U
#define FONT_LAST  126U
#define FONT_COUNT (FONT_LAST - FONT_FIRST + 1U)

/* sixteen bytes per glyph, one byte per row of the cell */
extern const uint8_t g_font8x16[FONT_COUNT][16];

#endif /* GEOS_GPU_FONT8X16_H */

