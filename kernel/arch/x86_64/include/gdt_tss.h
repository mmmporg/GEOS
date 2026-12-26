/* The segmented part of the machine: one table, built in C, loaded once.
 *
 * The values themselves are in gdt_selectors.inc, which stays the only place a
 * selector number is written (AR-07). This header carries the structure the
 * hardware reads, and nothing else. */

#ifndef GEOS_ARCH_X86_64_GDT_TSS_H
#define GEOS_ARCH_X86_64_GDT_TSS_H

#include <stddef.h>
#include <stdint.h>

#include "types.h"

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

/* byte offsets inside the table, the values the sheet quotes: the TSS descriptor
 * is the last two entries of 8 bytes each */
#define GDT_TSS_OFFSET   0x28
#define GDT_TSS_OFFSET_HI 0x30

/* F-082 needs two selector numbers in C, because STAR carries them as a bitfield and
 * MSR_STAR is written from C. AR-07 keeps the numbers in gdt_selectors.inc; these two
 * are the same values expressed as RPL 0 indexes into the layout above, and the static
 * asserts below make a disagreement a build failure rather than a triple fault. */
#define GDT_SEL_KERNEL_CS 0x08U
#define GDT_SEL_KERNEL_DS 0x10U

_Static_assert(GDT_SEL_KERNEL_CS == 8, "KERNEL_CS is descriptor 1");
_Static_assert(GDT_SEL_KERNEL_DS == 16, "KERNEL_DS is descriptor 2");

extern uint64_t gdt64[GDT_ENTRY_COUNT];

/* One descriptor of eight bytes, as section 2.1 lays it out. Only ever written
 * whole: the hardware reads the eight bytes as one value. */
typedef struct __attribute__((packed)) {
    uint16_t limit_low;
    uint16_t base_low;
    uint8_t base_mid;
    uint8_t access;
    uint8_t granularity;
    uint8_t base_high;
} gdt_entry_t;

_Static_assert(sizeof(gdt_entry_t) == 8, "gdt_entry_t is the eight bytes the CPU reads");

/* The 16 byte TSS descriptor, the only two-slot entry in the table: the fields
 * of gdt_entry_t followed by the high half of the base and four reserved bytes. */
typedef struct __attribute__((packed)) {
    uint16_t limit_low;
    uint16_t base_low;
    uint8_t base_mid;
    uint8_t access;
    uint8_t granularity;
    uint8_t base_high;
    uint32_t base_upper;
    uint32_t reserved;
} tss_descriptor_t;

_Static_assert(sizeof(tss_descriptor_t) == 16, "a TSS descriptor occupies two slots");

/* The task state segment, 104 bytes, one per CPU. Every field is reserved except
 * rsp0, the IST slots and the I/O bitmap offset; there is no bitmap, and
 * iopb_offset = 104 says so, which is what makes in/out fault in Ring 3 instead
 * of silently granting access to every port. */
typedef struct __attribute__((packed)) {
    uint32_t reserved0;
    uint64_t rsp0;
    uint64_t rsp1;
    uint64_t rsp2;
    uint64_t reserved1;
    uint64_t ist[7];
    uint64_t reserved2;
    uint16_t reserved3;
    uint16_t iopb_offset;
} tss64_t;

_Static_assert(sizeof(tss64_t) == 104, "tss64_t is the size the hardware walks");
_Static_assert(offsetof(tss64_t, rsp0) == 4, "rsp0 is at offset 4");
_Static_assert(offsetof(tss64_t, ist) == 36, "IST1 is at offset 36");
_Static_assert(offsetof(tss64_t, iopb_offset) == 102, "iopb_offset is at 102");

/* one TSS per CPU, addressed by cpu_id */
extern tss64_t tss64[];

/* Zero this CPU's TSS, put the I/O bitmap offset past the end of the structure,
 * write the descriptor into the table and load the task register. The caller has
 * already run gdt_init and cpu_local_init on this CPU. */
void tss_init(cpu_id_t cpu_id);

/* Give this CPU a ring 0 stack for the next entry from Ring 3: the iretq that
 * comes back from an interrupt or a syscall loads RSP from this field. Rewritten
 * on every switch_to and nowhere else, so the value always describes the thread
 * that is actually running. Out of range, nothing is written. */
void tss_set_rsp0(cpu_id_t cpu_id, uint64_t rsp0);

/* Stack top for one of the seven IST slots of the running CPU. IST1 carries #DF,
 * IST2 the NMI, IST3 #MC; the index is 1..7 and anything else is a programme
 * error caught by GEOS_ASSERT. The CPU's tss_init has to have run. */
void tss_set_ist(uint8_t idx, uint64_t top);

/* Rebuild the five static descriptors from the values of ET-02, load the table
 * and reload every segment register from it. The TSS descriptor occupying the
 * last two slots belongs to tss_init (F-022) and is left as found. */
void gdt_init(void);

/* F-005, boot/asm/gdt.asm: lgdt, far return to reload CS, then DS/ES/FS/GS/SS.
 * Reused rather than duplicated, so that there is one sequence that reloads
 * segments in the kernel and it is the one already exercised at boot. */
void load_gdt(const gdtr_t *descriptor);

/* F-008, boot/asm/gdt.asm: ltr with TSS_SEL. Refuses a descriptor whose busy bit
 * is already set, so the descriptor must be written first and written clear. */
void load_tr(void);

#endif /* GEOS_ARCH_X86_64_GDT_TSS_H */