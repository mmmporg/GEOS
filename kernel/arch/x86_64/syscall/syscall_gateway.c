/* GEOS syscall dispatch.
 * F-010 scope: the gate has to call something, and that something must be a real
 * symbol with the final signature. Only the refusal path exists: no handler is
 * registered yet, so every call is answered with GEO_E_NOSYS. The table, the
 * bound check and the handler call are F-084. */

#include "syscall_gateway.h"

geos_status_t syscall_dispatch(syscall_frame_t *frame, uint64_t *out)
{
    /* the frame is only read once entries exist; touching it now would pin down
     * a layout that F-084 is still allowed to negotiate */
    (void)frame;

    /* a failed call defines no value, zero keeps the slot deterministic for the
     * assembly side which loads RAX from it unconditionally */
    if (out != 0) {
        *out = 0;
    }

    return GEO_E_NOSYS;
}