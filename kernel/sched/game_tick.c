/* The tick counter, section 7: written by scheduler_tick, read by SYS_CLOCK.
 *
 * It lives in its own file because the sheet puts it there and because the
 * scheduler should not be the thing that owns a clock the whole kernel reads. The
 * count is monotone and never reset: a frame time is a difference between two
 * readings, and a counter that can go backwards turns a measurement into a guess.
 * 64 bits at a few hundred ticks a second is longer than any machine will run. */

#include <stdint.h>

uint64_t g_ticks;
