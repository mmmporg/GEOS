/* F-015 serial_init, F-016 serial_write, F-017 serial_write_hex/dec.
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

/* F-016 serial_write.
 * A trace line that is dropped is worse than a trace line that is late, so the
 * writer waits for the transmitter instead of choosing to skip the byte. LSR.5
 * says the holding register is empty; on a 16550 that is the only condition
 * that matters for a polling writer, since the shift register empties before
 * the next byte can be handed over at 115200.
 *
 * No lock: one CPU in v1, and a writer that cannot be preempted out of its own
 * critical section needs none. That is what makes the call legal from a panic
 * and from an interrupt handler, where taking a lock could deadlock against the
 * code it interrupted.
 *
 * An unprogrammed port is opened rather than written to: a panic that happens
 * before the boot sequence reaches serial_init still has to be readable, and
 * polling register 0 of a port nobody configured would spin forever. */
void serial_write(const char *s)
{
    if (s == 0) {
        return;
    }

    if (g_serial.initialized == 0) {
        serial_init(SERIAL_COM1);
    }

    uint16_t base = g_serial.base;
    for (; *s != '\0'; ++s) {
        while ((inb((uint16_t)(base + SERIAL_REG_LSR)) & SERIAL_LSR_THR_EMPTY) == 0) {
            /* spin: the alternative is losing the byte */
        }
        outb((uint16_t)(base + SERIAL_REG_DATA), (uint8_t)*s);
    }
}

/* F-017 serial_write_hex, serial_write_dec.
 * The trace has to be readable at the moment it is read: an address, a status
 * code, a size. Both functions format into a buffer on the stack and hand the
 * whole string to serial_write, so there is one place that knows how to talk to
 * the port and neither function can be caught halfway through a number by an
 * interrupt that also formats one.
 *
 * No padding. A dump is read by a person looking at a register in the monitor,
 * and leading zeros cost attention without adding information. The caller that
 * wants columns writes the columns. */

void serial_write_hex(uint64_t v)
{
    static const char digits[] = "0123456789abcdef";
    /* "0x" and sixteen digits and the terminator: the widest this can be */
    char buf[19];
    int i = 18;

    buf[i] = '\0';
    buf[--i] = digits[(unsigned)(v & 0xF)];
    v >>= 4;
    while (v != 0) {
        buf[--i] = digits[(unsigned)(v & 0xF)];
        v >>= 4;
    }
    buf[--i] = 'x';
    buf[--i] = '0';

    serial_write(&buf[i]);
}

void serial_write_dec(uint64_t v)
{
    /* twenty digits and the terminator */
    char buf[21];
    int i = 20;

    buf[i] = '\0';
    do {
        buf[--i] = (char)('0' + (int)(v % 10U));
        v /= 10U;
    } while (v != 0);

    serial_write(&buf[i]);
}