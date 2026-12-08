/* GEOS scheduler types, ABI between C and switch.asm.
 * F-011 needs exactly one structure: context_t. thread_t, runqueue_t and the
 * policy live in their own units, nothing of them is written yet. */

#ifndef GEOS_SCHEDULER_H
#define GEOS_SCHEDULER_H

#include <stdint.h>

/* the frozen save area of switch_to: the six callee-saved registers, then the
 * stack pointer, then the return address. 64 bytes, 16 byte aligned so it can
 * sit in a cache line pair without straddling a page. */
typedef struct context {
    uint64_t r15;
    uint64_t r14;
    uint64_t r13;
    uint64_t r12;
    uint64_t rbp;
    uint64_t rbx;
    uint64_t rsp;
    uint64_t rip;
} context_t;

_Static_assert(sizeof(context_t) == 64, "context_t must stay 64 bytes");
_Static_assert(__builtin_offsetof(context_t, rsp) == 48, "context_t rsp must sit at 48");
_Static_assert(__builtin_offsetof(context_t, rip) == 56, "context_t rip must sit at 56");

/* F-011, RDI is prev and RSI is next, System V. Never inline, never reordered:
 * the compiler must not assume anything about the stack across the call. */
void switch_to(context_t *prev, context_t *next);

#endif /* GEOS_SCHEDULER_H */