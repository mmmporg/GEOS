/* GEOS syscall arguments, ABI layer.
 *
 * Section 2.6 of the reference sheet names this file and the seven structures below,
 * with their widths. They are the only shapes that cross the gate, and they cross it
 * whole: a handler copies the structure out of user memory once, then reads fields it
 * already owns. Nothing here is interpreted before the dispatch, and no field is
 * re-read from the user after the copy.
 *
 * Every width is asserted. A structure that grew by a byte because a field was added
 * without the pad it needs would move the arguments of the next syscall by eight and
 * fail somewhere with no visible connection to the edit.
 *
 * F-088 is the first unit to consume one of these; the file exists from that moment
 * with all seven, because the sheet fixes them together and a half-written ABI header
 * invites a second definition elsewhere. */

#ifndef GEOS_ABI_SYSCALL_ABI_H
#define GEOS_ABI_SYSCALL_ABI_H

#include <stdint.h>

#include "status.h"
#include "types.h"

/* the generic entry: six words, never interpreted before the dispatch routes them */
typedef struct geos_syscall_args {
    uint64_t arg0;
    uint64_t arg1;
    uint64_t arg2;
    uint64_t arg3;
    uint64_t arg4;
    uint64_t arg5;
} geos_syscall_args_t;

_Static_assert(sizeof(geos_syscall_args_t) == 48, "geos_syscall_args_t must be 48 bytes");

/* the generic exit: a status and one word. `value` is undefined when `status` is not
 * GEO_OK, which is why it is a separate field and not the return of the call */
typedef struct geos_syscall_result {
    geos_status_t status;
    uint64_t value;
} geos_syscall_result_t;

_Static_assert(sizeof(geos_syscall_result_t) == 16, "geos_syscall_result_t must be 16 bytes");

/* F-088's argument. `dst_handle` names a buffer the kernel pinned earlier: an address
 * from user space is never taken here, because the controller writes to it physically
 * and a user address would be a translation the kernel does not do on the device's
 * behalf. `offset` and `length` are bytes; the driver converts them to blocks. */
typedef struct geos_read_async_args {
    uint64_t offset;
    uint32_t length;
    uint32_t dst_handle;
    uint32_t flags;
    uint32_t reserved;
    /* the sheet gives this structure 32 bytes and its five fields reach 24: the pad is
     * part of the shape, so that the next field added without one moves nothing */
    uint32_t pad[2];
} geos_read_async_args_t;

_Static_assert(sizeof(geos_read_async_args_t) == 32, "geos_read_async_args_t must be 32 bytes");

/* F-089's argument: a lot already written into the shared ring, named by its bounds,
 * and the fence the caller wants back */
typedef struct geos_gpu_submit_args {
    uint32_t cmd_head;
    uint32_t cmd_tail;
    uint64_t fence_seq;
    uint32_t pad[2];
} geos_gpu_submit_args_t;

_Static_assert(sizeof(geos_gpu_submit_args_t) == 24, "geos_gpu_submit_args_t must be 24 bytes");

/* F-090's argument: the same shape on the audio side, with the stream index instead of
 * a fence -- a stream has a position, not a sequence */
typedef struct geos_audio_submit_args {
    uint32_t ring_head;
    uint32_t ring_tail;
    uint8_t stream;
    /* fifteen bytes of pad, not seven: the sheet's width is 24 and the three fields
     * above reach nine */
    uint8_t pad[15];
} geos_audio_submit_args_t;

_Static_assert(sizeof(geos_audio_submit_args_t) == 24, "geos_audio_submit_args_t must be 24 bytes");

/* F-091's argument: a worker in the caller's own space, so there is no space field and
 * no entry check beyond the range the loader already applies */
typedef struct geos_thread_args {
    uint64_t entry;
    uint32_t stack_size;
    uint8_t priority;
    uint8_t cpu_affinity;
    uint8_t pad[2];
    char name[16];
} geos_thread_args_t;

_Static_assert(sizeof(geos_thread_args_t) == 32, "geos_thread_args_t must be 32 bytes");

/* F-093's answer: what the kernel measured about the frame just finished. Four
 * counters, the single window onto EP-02 and EP-05, and nothing that would let the
 * engine read kernel memory */
typedef struct geos_frame_stats {
    uint64_t frame_index;
    uint64_t dt_tsc;
    uint64_t gpu_wait_tsc;
    uint32_t syscalls;
    uint32_t pad;
} geos_frame_stats_t;

_Static_assert(sizeof(geos_frame_stats_t) == 32, "geos_frame_stats_t must be 32 bytes");

#endif /* GEOS_ABI_SYSCALL_ABI_H */
