/* GEOS syscall gate contract.
 * syscall_entry_asm fills the frame, syscall_dispatch consumes it. The layout is
 * frozen by the reference sheet section 2.1: nine 64-bit fields, 72 bytes.
 * F-010 owns the entry, F-082 the MSR setup, F-083 the table, F-084 the dispatch. */

#ifndef GEOS_SYSCALL_GATEWAY_H
#define GEOS_SYSCALL_GATEWAY_H

#include <stdint.h>

#include "status.h"
#include "syscall_numbers.h"

/* number in RAX, args in RDI/RSI/RDX/R10/R8/R9 (System V, RCX is clobbered by
 * SYSCALL itself), then the two registers SYSCALL saves. The user RSP is not a
 * field: it lives in cpu_local.user_rsp_scratch, written before the switch. */
typedef struct syscall_frame {
    uint64_t number;
    uint64_t arg0;
    uint64_t arg1;
    uint64_t arg2;
    uint64_t arg3;
    uint64_t arg4;
    uint64_t arg5;
    uint64_t user_rip;
    uint64_t user_rflags;
} syscall_frame_t;

_Static_assert(sizeof(syscall_frame_t) == 72, "syscall_frame_t must stay 72 bytes");

/* the one signature a handler has, sheet section 1. The value a call produces leaves
 * through `out` and not through the return, because the return is the status and a
 * status that doubled as a value would make GEO_OK and a legitimate zero the same
 * answer. */
typedef geos_status_t (*syscall_fn_t)(syscall_frame_t *frame, uint64_t *out);

/* boot context writes the MSRs, F-082.
 *
 * STAR, LSTAR, FMASK, EFER.SCE and KERNEL_GS_BASE, and nothing else: the table is
 * empty at this point and the gate would answer every call with GEO_E_NOSYS, which is
 * the honest state of a kernel whose handlers are registered by the stage that owns
 * them. Kept free of handlers so that F-082 and F-083 stay independent units. */
void syscall_init(void);

/* F-083. Installs one handler.
 *
 * A number past the table is a GEOS_ASSERT and not a status: the caller is code, not
 * data, and a table index computed at run time that leaves the array is a bug to stop
 * on. A slot already taken is GEO_E_BUSY and is the one refusal a caller may see,
 * because two units claiming one number is a link error that happens at boot.
 *
 * Boot context only, like the table itself: the gate reads it without a lock and
 * relies on nothing writing it once the system is up. */
geos_status_t syscall_register(uint8_t n, syscall_fn_t fn);

/* non preemptible, no allocation, refuses an unknown number with GEO_E_NOSYS.
 *
 * F-084. `out` is zeroed first and unconditionally: the assembly loads RAX from it
 * whatever the status, so a failed call must leave a defined word there. A null frame
 * or a null out is GEO_E_FAULT -- a pointer the gate was handed and cannot use. */
geos_status_t syscall_dispatch(syscall_frame_t *frame, uint64_t *out);

/* F-085. The reference call of EP-02: the cheapest thing that crosses the gate, so
 * that the cost of crossing is measurable on its own. Returns the time stamp counter
 * in *out. */
geos_status_t sys_null(syscall_frame_t *frame, uint64_t *out);

/* F-086. Gives the CPU up through the same path a tick would, so that a Ring 3
 * cooperative loop can be bounded by a turn rather than by a sleep. */
geos_status_t sys_yield(syscall_frame_t *frame, uint64_t *out);

/* F-087. Ends the calling thread through thread_exit and never returns.
 *
 * The frame it was called with is abandoned with the kernel stack: there is no return
 * path to restore a frame for, and the user registers of a dead thread are worth
 * nothing. The process is not ended here -- process_exit owns that decision, and a
 * process outlives the first of its threads. */
__attribute__((noreturn)) geos_status_t sys_exit(syscall_frame_t *frame, uint64_t *out);

/* The table, sheet section 7: written by syscall_register at boot, read by
 * syscall_dispatch without a lock. A null entry is a slot nobody claimed. */
extern syscall_fn_t g_syscall_table[MAX_SYSCALL];

#endif /* GEOS_SYSCALL_GATEWAY_H */
