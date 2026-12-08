/* GEOS syscall gate contract.
 * syscall_entry_asm fills the frame, syscall_dispatch consumes it. The layout is
 * frozen by the reference sheet section 2.1: nine 64-bit fields, 72 bytes.
 * F-010 owns the entry, F-082 the MSR setup, F-084 the dispatch. */

#ifndef GEOS_SYSCALL_GATEWAY_H
#define GEOS_SYSCALL_GATEWAY_H

#include "status.h"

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

/* boot context writes the MSRs, F-082 */
void syscall_init(void);

/* non preemptible, no allocation, refuses an unknown number with GEO_E_NOSYS */
geos_status_t syscall_dispatch(syscall_frame_t *frame, uint64_t *out);

#endif /* GEOS_SYSCALL_GATEWAY_H */