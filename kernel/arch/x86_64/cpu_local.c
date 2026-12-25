/* F-019 cpu_local_init.
 * One block per CPU, addressed through GS from the first syscall onward. The
 * layout is frozen in cpu_local.h and checked there against the assembly
 * offsets, so this file only has to fill it honestly.
 *
 * Two decisions worth knowing. The block is zeroed by hand rather than with a
 * memset the kernel does not have yet, and zeroing first is what makes
 * "preempt_count = 0" and "flags = 0" true rather than intended. And the APIC id
 * is taken from CPUID at this stage: the LAPIC is not mapped yet, and the
 * identifier of the CPU we are running on is exactly what CPUID.01H:EBX[31:24]
 * answers. F-030 will confirm it against the MMIO register once the LAPIC is
 * there. */

#include "cpu.h"
#include "cpu_local.h"
#include "kernel/kernel_main.h"

/* 64-byte aligned so that no two CPUs share a cache line through their blocks:
 * every field here is written by its own CPU only, and false sharing would cost
 * on every syscall entry. */
cpu_local_t g_cpu_locals[MAX_CPUS] __attribute__((aligned(64)));

/* Section 7: the set of CPUs that have run cpu_local_init, one bit each. The
 * scheduler needs it to tell "this CPU exists" from "this number is inside the
 * array" -- the two are not the same thing on a machine that has brought up one
 * AP out of eight, and a thread pinned to a CPU that never came up has to be
 * adopted rather than queued for ever. Atomic because APs raise their own bit
 * from their own CPU. */
uint32_t g_cpus_online;

/* CPUID.01H:EBX[31:24]. Valid on every x86_64 that has an APIC, which is every
 * one this kernel will ever run on. */
static uint32_t initial_apic_id(void)
{
    uint32_t a;
    uint32_t b;
    uint32_t c;
    uint32_t d;

    __asm__ volatile("cpuid" : "=a"(a), "=b"(b), "=c"(c), "=d"(d) : "a"(1U), "c"(0U));
    (void)a;
    (void)c;
    (void)d;

    return (b >> 24) & 0xFFU;
}

void cpu_local_init(cpu_id_t cpu_id)
{
    /* no status to return: an index past the table is a mistake in the code that
     * brought this CPU up, and leaving the block untouched is the failure the
     * caller can see (self_ptr stays null). */
    if ((uint32_t)cpu_id >= (uint32_t)MAX_CPUS) {
        return;
    }

    cpu_local_t *self = &g_cpu_locals[cpu_id];

    uint8_t *bytes = (uint8_t *)self;
    for (uint32_t i = 0; i < sizeof(cpu_local_t); ++i) {
        bytes[i] = 0;
    }

    self->self_ptr = (uint64_t)(uintptr_t)self;
    self->cpu_index = (uint32_t)cpu_id;
    self->lapic_id = initial_apic_id();
    self->preempt_count = 0;

    /* both halves of the GS pair point at the same block: at boot there is no
     * Ring 3, so swapgs would swap two identical values, which is precisely why
     * it is safe to arm it this early */
    __atomic_fetch_or(&g_cpus_online, 1U << (uint32_t)cpu_id, __ATOMIC_RELEASE);

    msr_write(MSR_GS_BASE, (uint64_t)(uintptr_t)self);
    msr_write(MSR_KERNEL_GS_BASE, (uint64_t)(uintptr_t)self);
}
/* F-020 cpu_current.
 * One instruction, on purpose. The block's own address sits at a fixed offset
 * from the start of the block, so GS plus that offset is the answer and no
 * pointer chases are needed: this is called at every syscall entry and by every
 * per CPU counter, and anything but a load would be noticed.
 *
 * GS is read rather than the g_cpu_locals symbol because the symbol is the base
 * of the array, correct only for CPU 0. The GS base is what swapgs makes correct
 * for whichever CPU is running, which is the whole reason the block is reachable
 * this way. */
cpu_local_t *cpu_current(void)
{
    uint64_t self;

    __asm__ volatile("movq %%gs:%c1, %0"
                     : "=r"(self)
                     : "i"(offsetof(cpu_local_t, self_ptr))
                     : "memory");

    return (cpu_local_t *)(uintptr_t)self;
}
