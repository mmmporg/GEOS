/* GEOS x86_64 CPU interface, the part C code may call.
 * F-012 owns the CR3 accessors. The MSR numbers and the CR4 bit names of the
 * reference sheet section 3.5 belong to the same header and are added as the units
 * that need them land; nothing here is speculative. */

#ifndef GEOS_CPU_H
#define GEOS_CPU_H

#include <stdint.h>

/* CR3 layout as the sheet fixes it: bits 51:12 are the physical root, bits 11:0
 * are the PCID tag when CR4.PCIDE is set, and only then. Without PCIDE those low
 * bits are reserved and a non zero value is a #GP at the mov itself. */
#define CR3_ADDR_MASK   0x000FFFFFFFFFF000ULL
#define CR3_PCID_MASK   0x0FFFULL
#define CR3_PCD         (1ULL << 4)
#define CR3_PWT         (1ULL << 3)

/* stripped of the tag and of PCD/PWT, usable as a physical address */
#define CR3_ADDR(cr3)   ((cr3) & CR3_ADDR_MASK)

/* F-012 */
uint64_t read_cr3(void);
void write_cr3(uint64_t value);

#endif /* GEOS_CPU_H */