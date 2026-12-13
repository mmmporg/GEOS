/* The local APIC, F-030 onward.
 *
 * Every register of this unit is a 32-bit word in a page of physical memory that
 * the boot tables already map: the APIC window sits at 0xFEE00000, far below the
 * one gibibyte the identity map covers, so no mapping work is needed here and none
 * is added. The base is not hard coded either -- it is read from IA32_APIC_BASE,
 * because a machine that put the window somewhere else would otherwise be driven
 * through the wrong page and nothing would notice.
 *
 * Access is through two functions rather than through the pointer, so the volatile
 * lives in one place and every later unit (EOI, deadline, IPI) reads and writes the
 * same way.
 */

#ifndef GEOS_X86_64_LAPIC_H
#define GEOS_X86_64_LAPIC_H

#include <stdint.h>

/* register offsets from the window base, in bytes */
#define LAPIC_ID        0x020U
#define LAPIC_VERSION   0x030U
#define LAPIC_TPR       0x080U
#define LAPIC_SVR       0x0F0U
#define LAPIC_LVT_TIMER   0x320U
#define LAPIC_LVT_THERMAL 0x330U
#define LAPIC_LVT_PERF    0x340U
#define LAPIC_LVT_LINT0   0x350U
#define LAPIC_LVT_LINT1   0x360U
#define LAPIC_LVT_ERROR   0x370U

/* SVR: bit 8 is the unit's own enable, bits 7:0 the vector a spurious interrupt
 * carries. 0xFF is fixed by section 3.5, so the value the unit is left with is
 * 0x1FF and nothing else. */
#define LAPIC_SVR_ENABLE  (1U << 8)
#define LAPIC_SVR_VECTOR  0xFFU

/* bit 16 of an LVT entry or of a mask register: the entry cannot deliver */
#define LAPIC_LVT_MASKED  (1U << 16)

/* IA32_APIC_BASE, MSR 0x1B. Bit 11 is the global enable; bits 51:12 are the
 * physical base of the window and are what the accessors below trust. */
#define LAPIC_BASE_AE        (1ULL << 11)
#define LAPIC_BASE_ADDR_MASK 0x000FFFFFFFFFF000ULL

/* One MMIO read and one MMIO write. Offset must be a multiple of four and inside
 * the page: a read outside it returns whatever the neighbouring device decodes, and
 * an unaligned access to this page is a #GP, so neither case is defended against.
 * x86 orders device writes against each other, so no barrier is needed between two
 * writes here; where one is needed -- waiting for an ICR to be accepted -- the wait
 * is on the register, not on memory. */
uint32_t lapic_read(uint32_t offset);
void lapic_write(uint32_t offset, uint32_t value);

/* The window base the unit found in IA32_APIC_BASE, valid after lapic_init. */
uint32_t lapic_base(void);

/* Enables the unit: AE=1, TPR=0, every LVT entry masked, then SVR=0x1FF. Idempotent:
 * calling it twice leaves the same state, which matters because a second CPU's boot
 * path runs it again.
 *
 * The order is the point. TPR and the six LVT entries are written while the unit is
 * still disabled, and SVR -- the bit that makes it deliver anything -- is written
 * last. Enable first and an interrupt raised by the writes themselves finds a
 * vector table that is not configured yet. */
void lapic_init(void);

#endif /* GEOS_X86_64_LAPIC_H */
