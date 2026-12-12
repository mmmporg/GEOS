/* GEOS interrupt descriptor table, F-025.
 *
 * The table itself is storage the boot path already owns: 256 gates of 16 bytes,
 * page aligned, sitting in isr_stubs.asm since F-007, and loaded there through
 * load_idt. What is missing before this unit is the content: 256 zeroed gates
 * turn every exception into a triple fault, which is a reset with no message.
 *
 * The handler addresses come from isr_stub_table, also in isr_stubs.asm: one small
 * stub per vector, so that the number of the vector that fired is on the stack
 * before any C runs. The table is indexed by vector, which is the only ordering
 * that survives being read six months later. */

#ifndef GEOS_X86_64_IDT_H
#define GEOS_X86_64_IDT_H

#include <stddef.h>
#include <stdint.h>

#include "types.h"

/* number of gates, fixed by the architecture and by section 3.4 of the sheet */
#define IDT_VECTOR_COUNT 256

/* the ten bytes lidt reads, the idtr_t of section 2.1 */
typedef struct __attribute__((packed)) {
    uint16_t limit;
    uint64_t base;
} idtr_t;

_Static_assert(sizeof(idtr_t) == 10, "idtr_t is the ten bytes lidt reads");

/* one gate, section 3.4: the target split in three, the code selector, the IST
 * index the CPU switches to, and the attribute byte that says what kind of gate
 * this is. Present, DPL 0, type 0xE: an interrupt gate, which clears IF on entry
 * and is what a kernel wants for everything it does not hand to Ring 3. */
typedef struct __attribute__((packed)) {
    uint16_t offset_low;
    uint16_t selector;
    uint8_t ist;
    uint8_t type_attr;
    uint16_t offset_mid;
    uint32_t offset_high;
    uint32_t reserved;
} idt_gate_t;

_Static_assert(sizeof(idt_gate_t) == 16, "a gate is 16 bytes");
_Static_assert(offsetof(idt_gate_t, selector) == 2, "selector sits at 2");
_Static_assert(offsetof(idt_gate_t, ist) == 4, "the IST index sits at 4");
_Static_assert(offsetof(idt_gate_t, type_attr) == 5, "the attribute sits at 5");
_Static_assert(offsetof(idt_gate_t, offset_mid) == 6, "offset bits 16:31 at 6");
_Static_assert(offsetof(idt_gate_t, offset_high) == 8, "offset bits 63:32 at 8");

/* the attribute byte of every gate this unit writes: present, DPL 0, interrupt
 * gate, and the three bits above it reserved at zero */
#define IDT_TYPE_ATTR_INTERRUPT 0x8E

/* the storage, from isr_stubs.asm, and its end so that the limit is computed from
 * the same symbols the linker sees rather than from a constant written twice */
extern uint8_t idt64[];
extern uint8_t idt64_end[];

/* the 256 stub entry points, in vector order */
extern const uint64_t isr_stub_table[IDT_VECTOR_COUNT];

/* last vector that reached a stub, and how many did: written by isr_common in
 * isr_stubs.asm. Until F-028 dispatches, landing there parks the CPU, and these
 * two fields are how a test sees which vector arrived. */
extern uint64_t g_isr_last_vector;
extern uint64_t g_isr_count;

/* Fills all 256 gates with their stub, DPL 0 and the IST index the sheet assigns
 * (#DF on 8, NMI on 2, #MC on 18), then loads the register. The IST slots have to
 * be filled by tss_set_ist before an interrupt can use them. */
void idt_init(void);

/* Installs one gate, replacing whatever was there. `vector` is a byte, so it is a
 * valid vector by construction and needs no range check.
 *
 * `dpl` must be 0 for every hardware vector (PC-06): a gate with DPL 3 is reachable
 * from Ring 3 by an ordinary `int n`, which would hand a user program an entry into
 * kernel code on a vector of its choosing. Nothing in this kernel has a reason to
 * ask for that, so the value is a bug wherever it appears and GEOS_ASSERT says so.
 *
 * `ist` is the 3-bit index of the TSS slot the CPU switches to on entry; 0 means
 * "stay on the current stack". It is range checked rather than masked, because
 * masking drops bits silently and the handler would then run on the wrong stack --
 * a fault that surfaces far from its cause.
 *
 * `handler` must not be null: a gate aimed at address 0 turns its first interrupt
 * into a fault inside the fault handler. */
void idt_set_gate(uint8_t vector, void *handler, uint8_t dpl, uint8_t ist);

/* F-007, isr_stubs.asm: lidt and nothing else. */
void load_idt(const idtr_t *descriptor);

#endif