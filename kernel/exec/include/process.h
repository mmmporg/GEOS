/* The process: the owner of an address space and of the threads that run in it.
 *
 * v1 has exactly one (the engine), and the sheet says so in as many words, but the
 * structure is written for the version that has several: an identity, a state, the
 * space, the thread list, and a reference count that is what keeps a space alive
 * while something still maps it.
 *
 * Layout note, as in thread.h: the sheet fixes 64 bytes. The fields it lists take
 * exactly 40 (pid 0, state 4, space 8, threads 16, thread_count 24, exit_code 28,
 * refcount 32, lock 36), so the remaining 24 are declared rather than implied: the
 * entry point the process was created for, and two words of slack. A process that
 * has to grow later grows here, in the gap the sheet already paid for. */

#ifndef GEOS_EXEC_PROCESS_H
#define GEOS_EXEC_PROCESS_H

#include <stdint.h>

#include "status.h"
#include "types.h"
#include "vmm.h"

/* the states the sheet names in prose. The numbers are ours and are ordered by what
 * may follow: a process is created READY, runs, and leaves through EXITED; ZOMBIE is
 * the state it is in between being marked done and being reaped, which v1 never does
 * because v1 never joins -- the field exists so that "exited but not yet freed" has a
 * name when it does. */
#define PROCESS_READY  0U
#define PROCESS_RUNNING 1U
#define PROCESS_EXITED 2U
#define PROCESS_ZOMBIE 3U

/* how many processes may exist at once. v1 uses one; the table exists so that
 * process_exit can find a process without a global pointer, and so that the growth
 * path is a number to change rather than a design to redo. */
#define MAX_PROCESSES 8U

struct thread;  /* the forward declaration thread.h already makes the other way */

typedef struct __attribute__((aligned(8))) process {
    uint32_t pid;                /* 0   unique for the life of the kernel */
    uint32_t state;              /* 4   PROCESS_* */
    address_space_t *space;      /* 8   the tables this process runs on */
    struct thread *threads;      /* 16  singly linked through thread->next, unsorted */
    uint32_t thread_count;       /* 24  how many are on that list */
    int32_t exit_code;           /* 28  meaning only once state is EXITED */
    uint32_t refcount;           /* 32  holders of the process, not of the space */
    uint32_t lock;               /* 36  one byte owned at a time by a CPU */
    uint64_t entry;              /* 40  where the first thread will start */
    uint64_t reserved[2];        /* 48  the sheet's 64 bytes, declared not implied */
    /* reserved[0] is no longer slack. F-091 carves the stacks of the workers a process
     * creates out of the user half below its first stack, and the place to keep where the
     * next one starts is here: one address per process, in the gap the sheet already paid
     * for. Zero means "no worker yet", which is why nothing has to initialise it beyond
     * the zeroing process_create already does. reserved[1] stays slack. */
} process_t;

_Static_assert(sizeof(process_t) == 64, "process_t is 40 bytes of fields, the sheet's 64");

/* F-076.
 *
 * A process with fresh tables and nothing in them: vmm_new_space gives the space, the
 * registry takes the pid, and `entry` is remembered for the thread that will start it.
 * The space is not loaded here -- elf_load (F-075) does that, in whatever order the
 * caller needs, so that a process can exist before its image does and a failed load
 * leaves a process to destroy rather than a half built object to reason about.
 *
 * Returns null when the space or the descriptor cannot be allocated, or when the
 * registry is full; every failure undoes what it did, so a null return leaks nothing.
 * The new process owns one reference on its space. */
process_t *process_create(uint64_t entry);

/* F-077.
 *
 * Ends the process the running thread belongs to. The state becomes EXITED with the
 * code the caller gives, every thread of the process that is blocked is woken -- in v1
 * nothing else can, and a thread left blocked for ever on a process that no longer
 * exists is a slot of the runqueue nobody will ever reclaim -- and then the space is
 * released, which destroys it if this was the last reference.
 *
 * A thread that is not part of a process (the idle thread, a thread created before
 * F-076 existed) is not an error to end: the call does nothing and returns, so that
 * every exit path can call it without first asking who it is.
 *
 * The descriptor goes back to the heap and the registry slot is cleared, so a null
 * process pointer must never be dereferenced by a caller afterwards: the threads that
 * belonged to it are expected to exit on their own next turn.
 */
void process_exit(int32_t code);

/* F-155, added during development. The one place a process is freed.
 *
 * F-077 used to do this by hand, which was correct for the process it was called on and
 * wrong for everything the process still touched: it zeroed thread_count and freed the
 * descriptor, leaving every thread of the process holding `thread->process`, a pointer to
 * a heap block that had just gone back. F-154 made that reachable, because
 * scheduler_activate reads `next->process->space` on every switch: the first switch to a
 * thread whose process had exited would have read freed memory and loaded a space that
 * was already torn down.
 *
 * Three refusals, in this order, and each is a caller bug rather than a state to repair:
 *   - a null process: GEO_E_INVAL;
 *   - a process whose state is neither EXITED nor ZOMBIE: GEO_E_BUSY, because freeing a
 *     process under a thread that is still meant to run in it is not a teardown, it is a
 *     use after free;
 *   - a process whose refcount is not 1: GEO_E_BUSY. v1 creates every process with one
 *     holder and nothing ever takes a second, so a count above one is a holder nobody
 *     wrote down, and reaping it would free a descriptor still in use. When v2 has
 *     holders, the last one to drop the count calls this again.
 *
 * What it does, in this order: detaches every thread (thread->process = 0, so the next
 * switch to one of them loads the kernel's tables and the truth is a #PF on a page that
 * no longer exists, not a dereference of freed memory), empties the thread list, clears
 * the registry slot, forgets g_engine_process, and only then frees the descriptor and
 * drops the process's reference on the space (F-047), last, because the space is reached
 * through the descriptor.
 *
 * A refused call changes nothing, so a caller that gets GEO_E_BUSY still owns a process
 * that is in the table and still reachable by pid. */
geos_status_t process_destroy(process_t *process);

/* the process the running thread belongs to, or null. F-077 needs it, so does the
 * demo; nothing else reads the registry directly */
process_t *process_current(void);

/* the registry, published for the demo so that "created" and "gone" are two readings
 * and not one. Written only by F-076 and F-077. */
extern process_t *g_process_table[MAX_PROCESSES];
extern uint32_t g_process_count;
extern uint32_t g_next_pid;

/* The engine, sheet section 7: the one process v1 starts. Written by kernel_main when
 * the pack exists, read by the scheduler and the syscalls. Null until then, which is
 * also the answer to "is the engine running" everywhere else in the kernel. */
extern process_t *g_engine_process;

#endif /* GEOS_EXEC_PROCESS_H */
