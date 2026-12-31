/* The tick counter, section 7: written by scheduler_tick, read by SYS_CLOCK.
 *
 * It lives in its own file because the sheet puts it there and because the
 * scheduler should not be the thing that owns a clock the whole kernel reads. The
 * count is monotone and never reset: a frame time is a difference between two
 * readings, and a counter that can go backwards turns a measurement into a guess.
 * 64 bits at a few hundred ticks a second is longer than any machine will run.
 *
 * `g_tsc_per_us` is section 7's other clock and lives here for the same reason: it is
 * a measurement of the CPU, not of any one driver. It stays zero until the boot
 * calibrates it, which no unit of the sheet owns yet, so every reader keeps a
 * documented fallback instead of assuming a frequency. */

#include <stdint.h>

uint64_t g_ticks;
uint64_t g_tsc_per_us;
