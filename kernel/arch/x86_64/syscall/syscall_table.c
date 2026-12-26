/* F-083, the table of the gate.
 *
 * Sixteen slots, twelve of which nothing claims today. The table is a separate
 * translation unit for one reason: the dispatch must be able to read it without the
 * linker dragging in the definition of every handler that ever registers, and a boot
 * stage that only wants to look at the count must not pull the gate's whole world in.
 *
 * Boot context only. syscall_register is called while the machine is still one CPU and
 * still in the middle of EF-01, and syscall_dispatch reads the table afterwards with no
 * lock on the strength of that. */

#include "syscall_gateway.h"

#include "kernel/assert.h"

syscall_fn_t g_syscall_table[MAX_SYSCALL];

geos_status_t syscall_register(uint8_t n, syscall_fn_t fn)
{
    /* a number outside the table, or a null handler, is a bug in the caller and not
     * something to report back: the second would be a slot that looks taken and
     * refuses every call, which is worse than a stop with a line number. The guard
     * that follows the assertion is what a build with assertions compiled out falls
     * back on, and it refuses rather than writing past the array. */
    GEOS_ASSERT(n < MAX_SYSCALL);
    GEOS_ASSERT(fn != 0);

    if (n >= MAX_SYSCALL || fn == 0) {
        return GEO_E_BUSY;
    }

    if (g_syscall_table[n] != 0) {
        return GEO_E_BUSY;
    }

    g_syscall_table[n] = fn;

    return GEO_OK;
}
