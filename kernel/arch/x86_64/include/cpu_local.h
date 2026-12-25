/* Per CPU state, the block GS points at.
 * Exactly 64 bytes, 64-byte aligned, one per CPU: the assembly side reaches the
 * first six fields through GS with the offsets of boot/asm/cpu_offsets.inc, so
 * the layout is frozen here and checked by static assertion rather than trusted.
 * Field order is the order of the reference sheet section 2.1. */

#ifndef GEOS_ARCH_X86_64_CPU_LOCAL_H
#define GEOS_ARCH_X86_64_CPU_LOCAL_H

#include <stddef.h>
#include <stdint.h>

#include "types.h"

typedef struct {
    uint64_t kernel_rsp;       /* 0  kernel stack of the running thread */
    uint64_t user_rsp_scratch; /* 8  user RSP taken at a syscall entry */
    uint64_t self_ptr;         /* 16 address of this block, after swapgs */
    uint64_t current;          /* 24 thread_t* of the running thread */
    uint64_t tss;              /* 32 tss64_t of this CPU */
    uint64_t idle_thread;      /* 40 never destroyed */
    uint32_t cpu_index;        /* 48 0 .. MAX_CPUS-1 */
    uint32_t lapic_id;         /* 52 may differ from cpu_index */
    uint32_t preempt_count;    /* 56 non zero forbids preemption */
    uint32_t flags;            /* 60 CPU_FLAG_* */
} cpu_local_t;

_Static_assert(sizeof(cpu_local_t) == 64, "cpu_local_t is frozen at 64 bytes");

/* the offsets the assembly depends on, checked here so that a field cannot move
 * without this file failing to compile */
_Static_assert(offsetof(cpu_local_t, kernel_rsp) == 0, "CPU_KERNEL_RSP");
_Static_assert(offsetof(cpu_local_t, user_rsp_scratch) == 8, "CPU_USER_RSP");
_Static_assert(offsetof(cpu_local_t, self_ptr) == 16, "CPU_SELF");
_Static_assert(offsetof(cpu_local_t, current) == 24, "CPU_CURRENT");
_Static_assert(offsetof(cpu_local_t, tss) == 32, "CPU_TSS");
_Static_assert(offsetof(cpu_local_t, cpu_index) == 48, "cpu_index");
_Static_assert(offsetof(cpu_local_t, lapic_id) == 52, "lapic_id");
_Static_assert(offsetof(cpu_local_t, preempt_count) == 56, "CPU_PREEMPT");

/* one block per CPU, defined in cpu_local.c */
extern cpu_local_t g_cpu_locals[];

/* one bit per CPU that has run cpu_local_init (section 7) */
extern uint32_t g_cpus_online;

/* cpu_local_t.flags (section 3.4). The first three are facts about the CPU, the
 * fourth is the scheduler asking for something: a tick that ran out of quantum
 * cannot switch inside the handler (EP-08), so it leaves this bit and the next
 * preempt_enable, or the next yield, does the work. */
#define CPU_FLAG_BSP          (1U << 0)
#define CPU_FLAG_ONLINE       (1U << 1)
#define CPU_FLAG_IDLE         (1U << 2)
#define CPU_FLAG_NEED_RESCHED (1U << 3)

/* Fill the block of one CPU, zero first so that no field is left to a previous
 * life, then point GS at it: GS_BASE and KERNEL_GS_BASE are written with the
 * same value, which is the truth until Ring 3 exists and swapgs has two
 * different things to swap. */
void cpu_local_init(cpu_id_t cpu_id);

/* The block of the CPU this runs on, read out of GS. Never null once F-019 has
 * run on this CPU: the value returned is the one cpu_local_init wrote into
 * self_ptr and into GS_BASE, so there is no window in which one is set and the
 * other is not. Hot enough that it is a plain load and nothing else: syscall
 * entry and any per CPU counter go through here. */
cpu_local_t *cpu_current(void);

#endif /* GEOS_ARCH_X86_64_CPU_LOCAL_H */