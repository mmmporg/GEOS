/* GEOS interrupt frame and handler registry, F-027.
 *
 * Two things live here that are not the table itself: the frame a handler
 * receives, and the signature it must have. Both are fixed by section 2.1, and
 * both are read by drivers, so they are declared once.
 *
 * The frame is described now even though the assembly that fills it belongs to
 * F-028, because the handler signature names it: a driver cannot register
 * `void (*)(interrupt_frame_t*)` against a type that does not exist yet. Writing
 * the layout down early also pins it -- the stubs will be written to produce this,
 * not the other way round.
 */

#ifndef GEOS_X86_64_ISR_H
#define GEOS_X86_64_ISR_H

#include <stddef.h>
#include <stdint.h>

#include "idt.h"
#include "status.h"

/* what a stub pushes before any C runs, in increasing memory order: the fifteen
 * general registers of SAVE_ALL, the vector, the CPU's error code (zero for the
 * vectors that push none), then the five words the processor itself pushed on the
 * transition. 176 bytes, and the offsets are what F-028's assembly must match. */
typedef struct {
    uint64_t r15;
    uint64_t r14;
    uint64_t r13;
    uint64_t r12;
    uint64_t r11;
    uint64_t r10;
    uint64_t r9;
    uint64_t r8;
    uint64_t rbp;
    uint64_t rdi;
    uint64_t rsi;
    uint64_t rdx;
    uint64_t rcx;
    uint64_t rbx;
    uint64_t rax;
    uint64_t vector;
    uint64_t error_code;
    uint64_t rip;
    uint64_t cs;
    uint64_t rflags;
    uint64_t rsp;
    uint64_t ss;
} interrupt_frame_t;

_Static_assert(sizeof(interrupt_frame_t) == 176, "the frame is 176 bytes");
_Static_assert(offsetof(interrupt_frame_t, rax) == 112, "rax is the last saved one");
_Static_assert(offsetof(interrupt_frame_t, vector) == 120, "the vector sits at 120");
_Static_assert(offsetof(interrupt_frame_t, error_code) == 128, "error code at 128");
_Static_assert(offsetof(interrupt_frame_t, rip) == 136, "rip at 136");
_Static_assert(offsetof(interrupt_frame_t, ss) == 168, "ss at 168");

/* the one signature a handler may have: it may read and write the frame, and it
 * returns nothing. A handler that wants to fail sets the frame's flags or calls
 * the panic path; a return value would be a second, silent protocol. */
typedef void (*irq_handler_t)(interrupt_frame_t *frame);

/* written by isr_register and by nothing else; read by isr_dispatch (F-028) and by
 * the tests, which is why it is named rather than buried in the file. A non-null
 * entry means the vector is claimed -- that invariant is what makes GEO_E_BUSY
 * meaningful, so no code outside isr_dispatch.c may assign to it. */
extern irq_handler_t g_irq_handlers[IDT_VECTOR_COUNT];

/* how many frames reached the dispatcher and which one arrived last: the two
 * numbers a test reads after the machine has stopped */
extern uint64_t g_isr_count;
extern uint64_t g_isr_last_vector;

/* the last vector that arrived with no handler: recorded, traced, then the machine
 * parks, because a frame nobody claimed cannot be resumed */
extern uint64_t g_isr_unhandled_vector;

/* Enters the handler registered for frame->vector, or parks the machine if the
 * vector is unclaimed. Called from isr_common in isr_stubs.asm with interrupts
 * already disabled; it never enables them (EP-08, PC-14). */
void isr_dispatch(interrupt_frame_t *frame);

/* Dumps the frame on the serial port, prints CR2 for a page fault, flushes the log
 * ring and then stops the machine. Called from isr_dispatch when a vector has no
 * handler, and directly by whatever decides the kernel cannot continue. Never
 * returns. */
void isr_panic(interrupt_frame_t *frame);

/* Claims `vector` for `handler`. Idempotence is not offered: a second call on a
 * claimed vector answers GEO_E_BUSY and leaves the first handler in place, so two
 * drivers cannot silently fight over one interrupt. A null handler answers
 * GEO_E_INVAL -- storing it would mark the vector free again while looking taken. */
geos_status_t isr_register(uint8_t vector, irq_handler_t handler);

#endif /* GEOS_X86_64_ISR_H */
