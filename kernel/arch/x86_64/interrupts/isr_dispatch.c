/* F-027: the registry of who owns which vector.
 *
 * A table of 256 pointers, written by one function. Nothing here masks an
 * interrupt, allocates, or takes a lock: claiming a vector happens while the
 * driver initialises, before the vector is unmasked, so the slot is written once
 * and read afterwards -- and a lock on a path an interrupt can interrupt is a
 * deadlock waiting for the first reentrant registration.
 */

#include "isr.h"

#include "cpu.h"
#include "lapic.h"
#include "serial.h"
#include "uaccess.h"

/* the table the section names, and the reason GEO_E_BUSY exists */
irq_handler_t g_irq_handlers[IDT_VECTOR_COUNT];

/* how many frames have arrived, and the last one that had no handler. The pair is
 * what a test can read after the machine has stopped, so the counters live here
 * rather than in the assembly. */
uint64_t g_isr_count;
uint64_t g_isr_last_vector;

/* the vector that found no handler, kept apart from g_isr_last_vector so that the
 * two questions stay separate: which vector arrived last, and which one was
 * unclaimed */
uint64_t g_isr_unhandled_vector;

_Static_assert(sizeof(g_irq_handlers) == 2048, "256 handlers of 8 bytes");

/* One frame, one handler. This runs with interrupts already disabled, on the
 * interrupted stack, and it must not enable them (EP-08, PC-14).
 *
 * An unclaimed vector cannot be resumed: there is no code that knows what the
 * device wanted, and returning would either re-enter the same vector forever or
 * leave a controller waiting for an answer that never comes. The sheet asks for a
 * trace and an EOI. The trace needs the serial port initialised -- which the boot
 * path does before anything can raise an interrupt -- and the EOI needs the local
 * APIC window, which is not mapped until F-030 and has no writer until F-031.
 * Until then the branch records what it saw and parks: a silent return would hide
 * the very bug this is meant to catch, and F-029 replaces the park with the real
 * register dump.
 */
void isr_dispatch(interrupt_frame_t *frame)
{
    uint8_t vector = (uint8_t)frame->vector;

    ++g_isr_count;
    g_isr_last_vector = frame->vector;

    irq_handler_t handler = g_irq_handlers[vector];
    if (handler != 0) {
        handler(frame);

        /* F-031. After the handler, never before: the acknowledgement frees the in
         * service slot, so doing it first would let the same vector be delivered
         * again while the handler is still running -- for a device that interrupts
         * until acknowledged, an unbounded recursion.
         *
         * Only vectors 0x20 and above are acknowledged, and 0xFF never is. Below
         * 0x20 are the processor exceptions, which the local APIC never raised and
         * has nothing in service for; 0xFF is the spurious vector, defined to be
         * delivered without an in service slot, so an EOI for it would free a slot
         * that belongs to another interrupt. */
        if (vector >= 0x20U && vector != LAPIC_SVR_VECTOR) {
            lapic_eoi();
        }
        return;
    }

    /* A page fault taken inside a copy that was written to survive one is not a reason
     * to stop the machine: F-056 publishes the window it faults from and where to
     * resume, and the copy hands GEO_E_FAULT back to its caller. Every other page fault
     * -- including one from the same instruction pair reached some other way -- falls
     * through to the park below, which is the whole point of keeping the window exact. */
    if (uaccess_pf_recover(frame) != GEO_FALSE) {
        return;
    }

    g_isr_unhandled_vector = frame->vector;
    isr_panic(frame);
}

geos_status_t isr_register(uint8_t vector, irq_handler_t handler)
{
    /* checked before the busy test on purpose: a null handler is a caller bug
     * whatever the state of the vector, and reporting BUSY for it would send the
     * caller looking for the other driver */
    if (handler == 0) {
        return GEO_E_INVAL;
    }

    if (g_irq_handlers[vector] != 0) {
        return GEO_E_BUSY;
    }

    g_irq_handlers[vector] = handler;
    return GEO_OK;
}

/* one line per field. A dump that groups four registers on a line reads better on
 * paper and worse in a terminal that wraps, and this text is read by a human on the
 * other end of a serial cable: the line is the unit that survives. */
static void panic_field(const char *name, uint64_t value)
{
    serial_write(name);
    serial_write(" ");
    serial_write_hex(value);
    serial_write("\r\n");
}

/* The last thing the kernel prints. Everything here is chosen for the one property
 * that matters -- that it terminates: no allocation, no lock, no formatting buffer,
 * and no call that could fault on the same cause a second time. serial_write polls
 * LSR, so it cannot be lost to an interrupt that will never be acknowledged.
 *
 * The register dump is read from the frame, not from the live registers, because
 * SAVE_ALL already copied them and the frame is what the faulting code left behind;
 * reading the live ones would print the handler's own values.
 *
 * CR2 is printed only for vector 14. The register keeps the address of the last page
 * fault and is stale for every other vector, and a stale number presented as
 * evidence is worse than no number.
 *
 * Two obligations of the sheet are not met here, and both are waiting for a later
 * unit rather than forgotten: the log ring is F-039 (log_push), so serial_panic_dump
 * writes an empty ring today; and stopping the other CPUs needs lapic_send_ipi
 * (F-033), which needs the LAPIC window of F-030. Until then this stops the CPU it
 * runs on, which on the single CPU this kernel boots is all of them.
 */
void isr_panic(interrupt_frame_t *frame)
{
    serial_write("\r\n*** GEOS PANIC ***\r\n");
    panic_field("vector", frame->vector);
    panic_field("error", frame->error_code);

    panic_field("rax", frame->rax);
    panic_field("rbx", frame->rbx);
    panic_field("rcx", frame->rcx);
    panic_field("rdx", frame->rdx);
    panic_field("rsi", frame->rsi);
    panic_field("rdi", frame->rdi);
    panic_field("rbp", frame->rbp);
    panic_field("r8", frame->r8);
    panic_field("r9", frame->r9);
    panic_field("r10", frame->r10);
    panic_field("r11", frame->r11);
    panic_field("r12", frame->r12);
    panic_field("r13", frame->r13);
    panic_field("r14", frame->r14);
    panic_field("r15", frame->r15);

    panic_field("rip", frame->rip);
    panic_field("cs", frame->cs);
    panic_field("rflags", frame->rflags);
    panic_field("rsp", frame->rsp);
    panic_field("ss", frame->ss);

    if (frame->vector == 14U) {
        panic_field("cr2", read_cr2());
    }

    /* whatever the ring holds, oldest first; empty until F-039 fills it */
    serial_panic_dump();

    for (;;) {
        __asm__ __volatile__("cli; hlt");
    }
}
