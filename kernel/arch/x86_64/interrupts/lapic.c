/* F-030: bring the local APIC up. F-031: acknowledge an interrupt. F-033: send
 * one to another CPU.
 *
 * This is the first unit that talks to a device, and the device is special: it is
 * inside the CPU, it has no driver probe, and it must be on before any other
 * interrupt source can be routed. Everything it needs is already in place -- the
 * window is covered by the identity map built at boot, and the IDT is loaded -- so
 * what is left is four writes and one MSR.
 */

#include "lapic.h"

#include "cpu.h"
#include "cpu_local.h"
#include "kernel/kernel_main.h"
#include "kernel/assert.h"

/* Where the window sits in the address space the kernel runs in. The physical page
 * is mapped once, at boot, through the direct map -- see the APIC block of
 * build_page_tables -- and this is the only offset the accessors add. */
#define DIRECT_MAP_BASE 0xFFFF800000000000ULL

/* the base read from the MSR once, and the only value the accessors use. Read-only
 * after lapic_init, and nothing before it calls them. */
static volatile uint32_t g_lapic_base;

/* A register address, built from the base and the offset. The pointer is volatile
 * because the page changes underneath the compiler: without it a second read of SVR
 * would be folded into the first, and a caller polling ICR would poll a register
 * value that was cached at the top of the loop. */
static volatile uint32_t *lapic_reg(uint32_t offset)
{
    return (volatile uint32_t *)(uintptr_t)(DIRECT_MAP_BASE + g_lapic_base + offset);
}

uint32_t lapic_read(uint32_t offset)
{
    return *lapic_reg(offset);
}

void lapic_write(uint32_t offset, uint32_t value)
{
    *lapic_reg(offset) = value;
}

uint32_t lapic_base(void)
{
    return g_lapic_base;
}

void lapic_eoi(void)
{
    /* zero, not a vector number: the register is write only and the value is
     * ignored by the architecture. It is a store through the same volatile pointer
     * as every other access, so the compiler cannot drop it as a dead write. */
    lapic_write(LAPIC_EOI, 0U);
}

void lapic_arm_deadline(uint64_t tsc)
{
    /* Absolute, and zero disarms. Nothing is read back: the MSR is write only in
     * the sense that it has no meaning to read, and the interrupt itself is the
     * only thing that can report the deadline was reached. */
    msr_write(MSR_TSC_DEADLINE, tsc);
}

void lapic_send_ipi(cpu_id_t target, uint8_t vector)
{
    GEOS_ASSERT((uint32_t)target < (uint32_t)MAX_CPUS);

    /* The destination is the APIC id of the target, which the per-CPU block got
     * from CPUID at boot. It is not the cpu index: on a machine whose ids are
     * sparse the two numbers are unrelated, and sending to the index would deliver
     * to whichever processor happens to own that id, possibly none. */
    uint32_t dest = g_cpu_locals[target].lapic_id;

    /* High first. The low half is the trigger, so writing it before the
     * destination is set would send the vector to whatever was in the register
     * last. */
    lapic_write(LAPIC_ICR_HIGH, dest << LAPIC_ICR_DEST_SHIFT);

    lapic_write(LAPIC_ICR_LOW,
                (uint32_t)vector |
                LAPIC_ICR_MODE_FIXED |
                LAPIC_ICR_DEST_PHYSICAL |
                LAPIC_ICR_LEVEL_ASSERT);

    /* Until the bit clears the message has not been accepted by the unit, and a
     * second send would be dropped. Reading the register is the wait: an MMIO read
     * of the ICR is ordered against the write that started it, so no barrier is
     * needed and no delay is inserted. */
    while ((lapic_read(LAPIC_ICR_LOW) & LAPIC_ICR_DELIVERY_PENDING) != 0U) {
    }
}

void lapic_init(void)
{
    uint64_t apic_base = msr_read(MSR_APIC_BASE);
    uint32_t base = (uint32_t)(apic_base & LAPIC_BASE_ADDR_MASK);

    /* The base has to be known before the first MMIO access. It is not in the
     * identity mapped gibibyte -- 0xFEE00000 is just under four gibibytes -- which is
     * why the boot tables map that one page into the direct map. A machine that moved
     * the window would fault on the first access instead of driving the wrong page,
     * which is the failure mode this ordering is meant to produce. */
    g_lapic_base = base;

    /* AE=1. Written back with the rest of the MSR untouched: bit 8 is the BSP flag
     * and is read only in the sense that the processor sets it, bits 10:0 below AE
     * are reserved, and the base in bits 51:12 must be preserved or the window
     * moves. */
    msr_write(MSR_APIC_BASE, apic_base | LAPIC_BASE_AE);

    /* TPR=0: accept every priority. A task priority above zero would block the
     * vectors below it, and the timer and the IPIs are all priorities the scheduler
     * cannot afford to have filtered. */
    lapic_write(LAPIC_TPR, 0U);

    /* Every LVT entry masked. The timer, the thermal sensor, the performance
     * counters and the two LINT pins are four units that do not exist yet (F-032
     * arms the timer) or are wired to the 8259 on this platform, and an unmasked
     * entry with vector 0 in it delivers interrupt 0 -- a divide error -- the first
     * time the source fires. Masking writes bit 16 with a zero vector, which is why
     * the constant is the whole entry rather than an OR of a vector. */
    lapic_write(LAPIC_LVT_TIMER, LAPIC_LVT_MASKED);
    lapic_write(LAPIC_LVT_THERMAL, LAPIC_LVT_MASKED);
    lapic_write(LAPIC_LVT_PERF, LAPIC_LVT_MASKED);
    lapic_write(LAPIC_LVT_LINT0, LAPIC_LVT_MASKED);
    lapic_write(LAPIC_LVT_LINT1, LAPIC_LVT_MASKED);
    lapic_write(LAPIC_LVT_ERROR, LAPIC_LVT_MASKED);

    /* Last, the enable. 0x1FF is bit 8 plus the spurious vector 0xFF of section
     * 3.5; with SVR clear the unit delivers nothing at all, which is why every
     * write above could be done in any order and this one could not. */
    lapic_write(LAPIC_SVR, LAPIC_SVR_ENABLE | LAPIC_SVR_VECTOR);
}
