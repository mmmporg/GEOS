/* The numbers of the gate, sheet section 3.6.
 *
 * Ten calls are named and the table holds sixteen: the four spare slots exist so that
 * adding a call is a number and a row, never a table resize, and an unused slot is
 * refused with GEO_E_NOSYS rather than treated as a missing handler to invent.
 *
 * The numbers are ABI. Once a binary is built against VERSION 1 of abi_version.h and
 * ships, renumbering a call silently rebinds it, so a change here is a change of
 * GEOS_ABI_VERSION -- which the loader is what refuses. */

#ifndef GEOS_ABI_SYSCALL_NUMBERS_H
#define GEOS_ABI_SYSCALL_NUMBERS_H

#define SYS_NULL          0U  /* no argument, returns the time stamp counter */
#define SYS_YIELD         1U  /* no argument, gives the CPU up */
#define SYS_EXIT          2U  /* code, does not return */
#define SYS_READ_ASYNC    3U  /* geos_read_async_args_t* */
#define SYS_GPU_SUBMIT    4U  /* geos_gpu_submit_args_t* */
#define SYS_AUDIO_SUBMIT  5U  /* geos_audio_submit_args_t* */
#define SYS_THREAD_CREATE 6U  /* geos_thread_args_t* */
#define SYS_THREAD_EXIT   7U  /* no argument, does not return */
#define SYS_MAP_PACK      8U  /* path offset inside the pack */
#define SYS_CLOCK         9U  /* geos_frame_stats_t* */

/* the table is this wide, not this many calls: slots 10..15 are free and answer
 * GEO_E_NOSYS until a unit claims one */
#define MAX_SYSCALL 16U

#endif /* GEOS_ABI_SYSCALL_NUMBERS_H */
