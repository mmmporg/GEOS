/* F-027: the registry of who owns which vector.
 *
 * A table of 256 pointers, written by one function. Nothing here masks an
 * interrupt, allocates, or takes a lock: claiming a vector happens while the
 * driver initialises, before the vector is unmasked, so the slot is written once
 * and read afterwards -- and a lock on a path an interrupt can interrupt is a
 * deadlock waiting for the first reentrant registration.
 */

#include "isr.h"

#include "serial.h"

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
        return;
    }

    g_isr_unhandled_vector = frame->vector;
    serial_write("GEOS: unclaimed vector ");
    serial_write_hex(frame->vector);
    serial_write("\r\n");

    for (;;) {
        __asm__ __volatile__("cli; hlt");
    }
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
