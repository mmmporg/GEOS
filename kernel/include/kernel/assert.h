/* GEOS_ASSERT, the kernel's way of saying that a promise was broken.
 *
 * The reference document fixes the contract: in the kernel the assertion reports
 * the file and the line and stops the machine; in Ring 3 the whole thing compiles
 * to ((void)0), because an engine must not pay for a check that a driver's bug can
 * never trigger. The two builds share the same source, so the decision is made
 * here, once, and not at each call site.
 *
 * The reporting side is geos_assert_fail, which F-038 turns into panic with the
 * serial trace and the log ring behind it. Until then it records and parks, the
 * same way boot_stop does: a check that cannot say where it fired is a check that
 * costs more than it gives. */

#ifndef GEOS_KERNEL_ASSERT_H
#define GEOS_KERNEL_ASSERT_H

#include <stdint.h>

#if defined(GEOS_RING3)

#define GEOS_ASSERT(condition) ((void)0)

#else

/* records the file and the line, then parks this CPU for good. Never returns. */
void geos_assert_fail(const char *file, uint32_t line);

/* the condition is evaluated once and only on the failing path is anything
 * called: the branch is not taken in the normal case, which is the whole point of
 * a kernel assertion */
#define GEOS_ASSERT(condition) \
    ((condition) ? (void)0 : geos_assert_fail(__FILE__, (uint32_t)__LINE__))

#endif

#endif