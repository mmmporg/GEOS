/* F-025, F-026: fill the 256 gates and load the register.
 *
 * Nothing here allocates, nothing reads a table from the boot path: the addresses
 * are the 256 stubs of isr_stubs.asm, in vector order, and the only decision per
 * vector is which IST index it uses. That decision is a property of the
 * architecture, not of a configuration file, so it is written as three compares.
 */

#include "idt.h"

#include "gdt_tss.h"
#include "kernel/assert.h"

/* KERNEL_CS is descriptor 1 of the table F-021 builds; the value is the one
 * gdt_selectors.inc fixes for every assembly file, and it is repeated here because
 * C cannot include that file. F-021 asserts the same byte in the descriptor. */
#define IDT_KERNEL_CS 0x08U

/* the three vectors that must not run on the current stack, each with the IST slot
 * tss_set_ist filled for them: double fault, non maskable interrupt, machine check.
 * Written as a small function rather than a table of 256 bytes because three
 * exceptions with three slots read better than a mostly empty array. */
static uint8_t idt_ist_for(uint32_t vector)
{
    if (vector == 8U) {
        return 1U;
    }
    if (vector == 2U) {
        return 2U;
    }
    if (vector == 18U) {
        return 3U;
    }
    return 0U;
}

/* one gate, written through the field layout of section 3.4 rather than by
 * shifting a 128-bit constant: the three offset fields are exactly the three
 * places the architecture splits the address.
 *
 * The three checks cost one compare each and run when a gate is installed, which
 * happens 256 times at boot and otherwise only when a driver claims a vector --
 * never in a game loop. They stay because each of them replaces a failure that is
 * silent: a DPL 3 gate lets Ring 3 choose its entry point (PC-06), a masked IST
 * index sends the handler to the wrong stack, and a null target recurses into the
 * very fault it was meant to report. */
void idt_set_gate(uint8_t vector, void *handler, uint8_t dpl, uint8_t ist)
{
    GEOS_ASSERT(handler != 0);
    GEOS_ASSERT(dpl == 0U);
    GEOS_ASSERT(ist <= 7U);

    idt_gate_t *gate = (idt_gate_t *)&idt64[(uint32_t)vector * sizeof(idt_gate_t)];
    uint64_t address = (uint64_t)(uintptr_t)handler;

    gate->offset_low = (uint16_t)(address & 0xFFFFU);
    gate->selector = IDT_KERNEL_CS;
    gate->ist = ist;
    gate->type_attr = (uint8_t)(IDT_TYPE_ATTR_INTERRUPT | ((dpl & 0x03U) << 5));
    gate->offset_mid = (uint16_t)((address >> 16) & 0xFFFFU);
    gate->offset_high = (uint32_t)(address >> 32);
    gate->reserved = 0U;
}

void idt_init(void)
{
    for (uint32_t vector = 0; vector < IDT_VECTOR_COUNT; ++vector) {
        idt_set_gate((uint8_t)vector,
                     (void *)(uintptr_t)isr_stub_table[vector],
                     0U,
                     idt_ist_for(vector));
    }

    /* the limit comes from the two symbols, so a table that changes size changes
     * the limit with it; 255 gates of 16 bytes is 4095, and a limit one byte short
     * would leave the last vector as a triple fault */
    idtr_t descriptor;
    descriptor.limit = (uint16_t)((uintptr_t)idt64_end - (uintptr_t)idt64 - 1U);
    descriptor.base = (uint64_t)(uintptr_t)idt64;

    GEOS_ASSERT(descriptor.limit == 4095U);

    load_idt(&descriptor);
}