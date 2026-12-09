/* F-015 serial_init.
 * A 16550 comes out of reset in an unknown frame format, with a divisor nobody
 * chose and possibly a pending interrupt. The order below is the one the part
 * requires: interrupts off, DLAB on, divisor, DLAB off with the frame format,
 * FIFO, modem control. Getting the last two steps wrong leaves the line at
 * whatever the divisor latch happened to be, or leaves DLAB set so that every
 * later write to the data register lands in the divisor latch instead. */

#include "io.h"
#include "serial.h"

serial_port_t g_serial;

void serial_init(uint16_t base)
{
    /* the guard is the whole of the idempotence: after a first call the port is
     * programmed and any further write could only put it back into a transient
     * state, DLAB set or FIFO cleared, while the trace is being written */
    if (g_serial.initialized != 0 && g_serial.base == base) {
        return;
    }

    outb((uint16_t)(base + SERIAL_REG_IER), 0x00);

    /* with DLAB set, registers 0 and 1 are the low and high halves of the
     * divisor, and the frame format cannot be written at the same time */
    outb((uint16_t)(base + SERIAL_REG_LCR), (uint8_t)(SERIAL_LCR_DLAB | SERIAL_LCR_8N1));
    outb((uint16_t)(base + SERIAL_REG_DATA), (uint8_t)(SERIAL_DIVISOR & 0xFF));
    outb((uint16_t)(base + SERIAL_REG_IER), (uint8_t)((SERIAL_DIVISOR >> 8) & 0xFF));

    /* DLAB off, and 8N1 is what the register keeps */
    outb((uint16_t)(base + SERIAL_REG_LCR), SERIAL_LCR_8N1);
    outb((uint16_t)(base + SERIAL_REG_FCR), SERIAL_FCR_INIT);
    outb((uint16_t)(base + SERIAL_REG_MCR), SERIAL_MCR_INIT);

    g_serial.base = base;
    g_serial.initialized = 1;
}