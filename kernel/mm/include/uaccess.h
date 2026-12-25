/* F-056 and F-057: the kernel reading and writing memory it does not own.
 *
 * Every other copy in this kernel trusts both of its ends. These two do not, because
 * one end is an address a program supplied: it may name a page that is not mapped, a
 * page that belongs to another space, or an address above the user half that the
 * kernel kept for itself. A copy that trusted such an address would turn a bad
 * argument into a kernel page fault, which is a program killing the machine.
 *
 * So the address is checked before anything is touched -- the whole range has to lie
 * below USER_ADDR_MAX and the addition must not wrap -- and the copy itself is written
 * to take the fault it cannot rule out: the faulting instruction is inside a window
 * this unit publishes, the page fault path recognises that window and resumes the copy
 * at its fixup, and the copy returns GEO_E_FAULT to the caller instead of returning to
 * nothing. Anything the range check cannot prove is left to that mechanism, which also
 * covers the page boundary: a range that starts below USER_ADDR_MAX and runs into an
 * unmapped page faults on the page it enters.
 *
 * The window is opened with STAC and closed with CLAC where the processor has SMAP,
 * sheet PC-04: with SMAP enabled the kernel may not touch a user page at all unless AC
 * is set, and AC is a flag the kernel must not keep -- leaving it set for the next
 * function would silently hand every later read the permission these two functions ask
 * for one copy at a time. On a processor without SMAP both instructions are no-ops and
 * are not executed at all, since the instruction itself is what is missing.
 *
 * A recovered fault is not a crash and not an invisible event: g_uaccess_faults counts
 * the ones that happened, which is what a test reads.
 */

#ifndef GEOS_MM_UACCESS_H
#define GEOS_MM_UACCESS_H

#include <stdint.h>

#include "isr.h"
#include "status.h"

/* F-056.
 *
 * Copies `len` bytes from the user address `user_src` into the kernel buffer `dst`.
 * `len` of zero succeeds and touches nothing -- an empty read is a question with an
 * empty answer, not an argument error.
 *
 * GEO_E_INVAL when the range cannot be a user range: a null base, a base above
 * USER_ADDR_MAX (the kernel window or the direct map), or a length that would carry
 * the base past USER_ADDR_MAX or past the end of the address space. GEO_E_FAULT when
 * the range was acceptable but the processor could not read it, at the very first byte
 * or at any byte of the copy.
 *
 * A copy that takes a fault is not rolled back: the bytes before the fault have
 * already landed in `dst`, and the caller owns `dst` and knows the copy failed. This is
 * the same contract the sheet gives this unit, which asks for a status and not for a
 * transactional copy.
 *
 * Context K/NP: the AC flag and the fault window are per processor state, so the copy
 * runs without preemption, and the recovery entry reads a window that no other call on
 * the same processor can be inside at the same time. */
geos_status_t uaccess_copy_from(void *dst, const void *user_src, uint64_t len);

/* F-057.
 *
 * The same direction reversed: `len` bytes from the kernel buffer `src` into the user
 * address `user_dst`, with the same range check, the same window and the same two
 * errors. The partial-write rule of F-056 applies unchanged, and a fault in the middle
 * of a write leaves the user page with the bytes that were already written. */
geos_status_t uaccess_copy_to(void *user_dst, const void *src, uint64_t len);

/* The page fault side of the pair, called from isr_dispatch (F-028) before it parks the
 * machine. Returns GEO_TRUE when the faulting instruction is inside one of the
 * published copy windows, in which case frame->rip has been moved to that window's
 * fixup and the interrupt return will resume there instead of dying; GEO_FALSE for
 * every other fault, which is what keeps a genuine bug a panic.
 *
 * A table rather than one pair of symbols, because the sheet names a table: a second
 * recoverable instruction -- a user string instruction, or a FUTEX compare -- adds a
 * row and nothing else. The windows are compared half open, start inclusive and end
 * exclusive, since the end label sits on the first instruction that is no longer
 * recoverable. */
geo_bool_t uaccess_pf_recover(interrupt_frame_t *frame);

/* how many copies reached the processor and how many of those faulted, in the same
 * shape as the other published counters this kernel keeps for the tests */
extern uint64_t g_uaccess_copies;
extern uint64_t g_uaccess_faults;

#endif /* GEOS_MM_UACCESS_H */
