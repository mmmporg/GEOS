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

/* model specific registers, the numbers of the reference sheet section 3.5.
 * Only the ones a unit actually needs are here; the rest arrive with their
 * reader. */
#define MSR_APIC_BASE      0x0000001BU  /* F-030: local APIC window and enable */
#define MSR_TSC_DEADLINE   0x000006E0U  /* F-032: the one shot timer of the unit */
#define MSR_TSC            0x00000010U  /* F-032: the counter the deadline is in */
#define MSR_GS_BASE        0xC0000101U  /* GS segment base, Ring 0 through swapgs */
#define MSR_KERNEL_GS_BASE 0xC0000102U  /* the other half, exchanged by swapgs */
#define MSR_PAT            0x00000277U  /* F-051: the pattern table, PA4 for write combining */

/* F-082. The four registers of the SYSCALL gate, sheet section 3.4. STAR carries both
 * selectors in one word -- SYSCALL loads CS/SS from its top half on the way in, SYSRET
 * from its bottom half on the way out -- and the two halves are not symmetric: the
 * return half wants the Ring 3 pair first, which is why it is written shifted left by
 * 48 and the entry half by 32. */
#define MSR_EFER           0xC0000080U
#define MSR_STAR           0xC0000081U
#define MSR_LSTAR          0xC0000082U
#define MSR_FMASK          0xC0000084U

/* EFER bits. SCE is the one that makes SYSCALL exist at all: with it clear the
 * instruction is #UD, and the gate would be armed everywhere except in the opcode. */
#define EFER_SCE           (1ULL << 0)
#define EFER_LME           (1ULL << 8)
#define EFER_LMA           (1ULL << 10)
#define EFER_NXE           (1ULL << 11)

/* The pattern table indexes memory types eight at a time, PA0 to PA7, each one byte
 * of the MSR. Only the entry this kernel programs is here; the rest keep the values
 * the processor reset them to, which are the Intel defaults (WB, WT, UC-, UC). */
#define PAT_WC             0x01U        /* write combining, sheet ET-06 */

/* F-019 needs these two to arm GS. Both are privileged: a wrmsr outside Ring 0
 * is a #GP, and an rdmsr of an unimplemented number is one too, so nothing here
 * is called speculatively. */
uint64_t msr_read(uint32_t msr);
void msr_write(uint32_t msr, uint64_t value);

/* F-012 */
uint64_t read_cr3(void);
void write_cr3(uint64_t value);

/* F-032. The counter the deadline compares against. rdtsc reads the same value and
 * is what the scheduler will use for the short intervals; rdmsr is here because the
 * one place that must be exact is the deadline itself. */
uint64_t read_tsc(void);

/* F-029. The linear address of the last page fault, written by the processor when
 * the fault is raised and valid only while handling vector 14. The panic path reads
 * it instead of trying to recover the address from the instruction, which would
 * need a decoder. */
uint64_t read_cr2(void);

/* F-013. Invalidates every translation of one address space. The tag is ignored
 * when CR4.PCIDE is clear, because without PCID there is nothing to name and the
 * whole non global TLB goes. Global entries survive either path. */
void flush_tlb(uint16_t asid);

#endif /* GEOS_CPU_H */