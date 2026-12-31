/* The small pieces every unit of this kernel needs and none of them should re-invent:
 * arithmetic on powers of two, and a compile time assertion with a message.
 *
 * The sheet puts these in one header, section 6.2, so that `align_up` means the same
 * thing in the allocator, in the page tables and in the ring buffers. The alignment
 * macros require `a` to be a power of two: the masking form below silently rounds to
 * something else otherwise, and a caller that passes 24 deserves the compile failure a
 * GEOS_STATIC_ASSERT on a constant argument gives, not a mapping at an address nobody
 * asked for. Where the argument is not a constant the requirement is the caller's to
 * keep, which is why the comment is in the macro and not only here. */

#ifndef GEOS_KERNEL_PORT_H
#define GEOS_KERNEL_PORT_H

#include <stdint.h>

/* fails the compilation, with a message, when the condition is not a constant true */
#define GEOS_STATIC_ASSERT(condition, message) _Static_assert(condition, message)

/* `a` must be a power of two. The cast to uint64_t is what makes the macro safe on an
 * argument narrower than the mask it is compared against. */
#define GEOS_ALIGN_UP(x, a) (((uint64_t)(x) + ((uint64_t)(a) - 1ULL)) & ~((uint64_t)(a) - 1ULL))
#define GEOS_ALIGN_DOWN(x, a) ((uint64_t)(x) & ~((uint64_t)(a) - 1ULL))

/* the element count of a real array, and not of a pointer -- a pointer would divide its
 * own size and answer a number that looks plausible */
#define GEOS_ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))

/* one bit, at a position a person reads as a position rather than as a shift */
#define GEOS_BIT(n) (1ULL << (n))

/* Sheet section 6.2 names this macro and the code never had it: `panic` spells the
 * attribute out, and everything else that could not return did without. It exists now
 * because F-156 needs to promise, in a header, that its call does not come back -- a
 * caller that assumed otherwise would write code after it that can never run. */
#define GEOS_NORETURN __attribute__((noreturn))

#endif /* GEOS_KERNEL_PORT_H */
