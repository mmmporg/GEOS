/* The segmented part of the machine: one table, built in C, loaded once.
 *
 * The values themselves are in gdt_selectors.inc, which stays the only place a
 * selector number is written (AR-07). This header carries the structure the
 * hardware reads, and nothing else. */

#ifndef GEOS_ARCH_X86_64_GDT_TSS_H
#define GEOS_ARCH_X86_64_GDT_TSS_H

#include <stdint.h>

/* the ten bytes lgdt and lidt read: a 16 bit limit then a 64 bit base, packed so
 * that the hardware sees limit at offset 0 and base at offset 2 */
typedef struct __attribute__((packed)) {
    uint16_t limit;
    uint64_t base;
} gdtr_t;

_Static_assert(sizeof(gdtr_t) == 10, "gdtr_t is the ten bytes lgdt reads");

/* the table itself: null, kernel code, kernel data, user data, user code, then
 * the 16 byte TSS descriptor in the last two slots. Defined in boot/asm/gdt.asm
 * because the 32-bit path needs it before any C exists, and rewritten here. */
#define GDT_ENTRY_COUNT 7

extern uint64_t gdt64[GDT_ENTRY_COUNT];

/* Rebuild the five static descriptors from the values of ET-02, load the table
 * and reload every segment register from it. The TSS descriptor occupying the
 * last two slots belongs to tss_init (F-022) and is left as found. */
void gdt_init(void);

/* F-005, boot/asm/gdt.asm: lgdt, far return to reload CS, then DS/ES/FS/GS/SS.
 * Reused rather than duplicated, so that there is one sequence that reloads
 * segments in the kernel and it is the one already exercised at boot. */
void load_gdt(const gdtr_t *descriptor);

#endif /* GEOS_ARCH_X86_64_GDT_TSS_H */