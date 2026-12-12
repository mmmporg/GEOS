/* F-027: the registry of who owns which vector.
 *
 * A table of 256 pointers, written by one function. Nothing here masks an
 * interrupt, allocates, or takes a lock: claiming a vector happens while the
 * driver initialises, before the vector is unmasked, so the slot is written once
 * and read afterwards -- and a lock on a path an interrupt can interrupt is a
 * deadlock waiting for the first reentrant registration.
 */

#include "isr.h"

/* the table the section names, and the reason GEO_E_BUSY exists */
irq_handler_t g_irq_handlers[IDT_VECTOR_COUNT];

_Static_assert(sizeof(g_irq_handlers) == 2048, "256 handlers of 8 bytes");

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
