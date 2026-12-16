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

#include "types.h"

/* register offsets from the window base, in bytes */
#define LAPIC_ID        0x020U
#define LAPIC_VERSION   0x030U
#define LAPIC_TPR       0x080U
#define LAPIC_EOI       0x0B0U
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

/* bits 18:17 of the timer entry: which mode it counts in. `10` is the TSC deadline
 * mode, where the entry has no period at all and the value written to
 * IA32_TSC_DEADLINE is the single instant it fires at; `00` is one shot off the
 * divide clock, `01` is periodic. F-032 arms the deadline mode and nothing else,
 * because a deadline is what a scheduler needs and a period is what it does not. */
#define LAPIC_TIMER_MODE_MASK  (3U << 17)
#define LAPIC_TIMER_TSC_DEADLINE (2U << 17)

/* bit 16 of an LVT entry or of a mask register: the entry cannot deliver */
#define LAPIC_LVT_MASKED  (1U << 16)

/* IA32_APIC_BASE, MSR 0x1B. Bit 11 is the global enable; bits 51:12 are the
 * physical base of the window and are what the accessors below trust. */
#define LAPIC_BASE_AE        (1ULL << 11)
#define LAPIC_BASE_ADDR_MASK 0x000FFFFFFFFFF000ULL

/* In service register, four words of 32 bits starting at 0x100: vector v is bit
 * v % 32 of word v / 32. Read only, and the only observable that says whether an
 * interrupt is still being serviced. F-031's test uses it; nothing in the kernel
 * needs it. */
#define LAPIC_ISR       0x100U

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

/* Acknowledges the interrupt that is being serviced: one write of zero to EOI.
 *
 * Called after the handler has run and never before it -- the sheet is explicit,
 * and the reason is that the EOI tells the unit the in service slot is free, so an
 * EOI before the handler lets the same vector be delivered again while the handler
 * is still running. Nothing is returned and nothing is waited for: the write is the
 * acknowledgement.
 *
 * A spurious interrupt (vector 0xFF) is never acknowledged this way, which is why
 * the dispatcher, not the handler, is where this is called. */
void lapic_eoi(void);

/* Arms the one shot timer at an absolute TSC value: the interrupt is delivered when
 * the counter reaches it, once. A value of zero disarms -- cancelling a pending
 * deadline is writing zero, not masking the entry, and the architecture defines it
 * that way so that a timer can be cancelled without recomputing anything.
 *
 * Preconditions, both the caller's business: CR4.TSD clear (otherwise the write is a
 * #GP from Ring 3 and the read is one everywhere) and the LVT timer entry in TSC
 * deadline mode with the vector the caller wants. A deadline armed while the entry
 * is still masked is not lost -- it is pending and fires when the entry is unmasked,
 * which is why this function does not touch the entry.
 *
 * The write is a single wrmsr. There is no read back and no wait: the value is
 * absolute, so arming twice simply replaces the instant, and the kernel does not
 * need to know whether the previous one had already fired. */
void lapic_arm_deadline(uint64_t tsc);

/* Interrupt command register, two 32-bit halves at 0x300 and 0x310. The low half
 * carries the vector and the meaning of the message, the high half the destination.
 * Writing the low half is what sends: the destination must already be in the high
 * half, which is why F-033 writes them in that order and not the other way.
 *
 * Only one shape of message is used -- fixed delivery, physical destination,
 * asserted -- because that is the only one an IPI needs to wake or nudge another
 * CPU. NMI, INIT, startup and lowest priority all go through the same register and
 * none of them is a thing this kernel sends yet. */
#define LAPIC_ICR_LOW   0x300U
#define LAPIC_ICR_HIGH  0x310U

#define LAPIC_ICR_DELIVERY_MODE_MASK  (7U << 8)
#define LAPIC_ICR_MODE_FIXED          (0U << 8)   /* deliver the vector */
#define LAPIC_ICR_DEST_PHYSICAL       (0U << 11)  /* the high half is an APIC id */
#define LAPIC_ICR_LEVEL_ASSERT        (1U << 14)  /* what fixed delivery requires */
#define LAPIC_ICR_DELIVERY_PENDING    (1U << 12)  /* read only: not accepted yet */
#define LAPIC_ICR_DEST_SHIFT          24U

/* Sends vector `vector` to the CPU whose block is `target`: fixed delivery,
 * physical destination, asserted.
 *
 * The target is an index into cpu_local, not an APIC id -- the two differ on a
 * machine whose ids are sparse, and the block already resolved one into the other
 * at boot. A target that has not been brought up is the caller's mistake, not this
 * function's: the promise is that the block exists, and the assertion checks only
 * that the index is inside the table.
 *
 * The send is complete when the delivery status bit clears, and this waits for it.
 * That wait is what makes the function's return mean "the message left", which is
 * the only thing a caller can know: delivery to the other CPU is not reported here,
 * and an interrupt that arrives after this returns is normal.
 *
 * Interrupts are not enabled or disabled here. A message sent to the sending CPU
 * itself stays pending until the flags allow it to be taken, so a caller that
 * expects its own handler to run must have interrupts on. */
void lapic_send_ipi(cpu_id_t target, uint8_t vector);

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
