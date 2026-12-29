/* GEOS PS/2 keyboard, F-100 and F-101.
 *
 * The controller is a single register file behind two ports and it is polled by
 * contract: every write waits for the input buffer to clear, every read happens only
 * when the status says a byte is there. That is why the two wait helpers below exist
 * and why they are bounded -- a controller that stops answering must turn into a boot
 * failure, not a machine that hangs before it can print why.
 *
 * The handler reads exactly one byte per interrupt. The controller raises the line once
 * per byte it puts in its output buffer, so reading twice would either block on an
 * empty buffer or steal a byte the second read was not for; and it pushes into a ring
 * that drops when full, because a handler has no way to wait.
 *
 * `ps2_init` arms the system in the one order that has no window: handler, then route,
 * then port. Each step is what makes the next one safe. */

#include "ps2.h"

#include <stdint.h>

#include "io.h"
#include "ioapic.h"
#include "isr.h"

ps2_state_t g_ps2;

/* waits until the controller has taken the last byte written to it. Bounded: an 8042
 * that never clears this bit is broken, and the caller decides what that means. */
static geo_bool_t ps2_wait_input_clear(void)
{
    for (uint32_t i = 0; i < PS2_POLL_LIMIT; ++i) {
        if ((inb(PS2_STATUS_PORT) & PS2_STATUS_INPUT_FULL) == 0U) {
            return GEO_TRUE;
        }
    }

    return GEO_FALSE;
}

/* waits until the controller has a byte for the CPU. Same bound, same reason. */
static geo_bool_t ps2_wait_output_full(void)
{
    for (uint32_t i = 0; i < PS2_POLL_LIMIT; ++i) {
        if ((inb(PS2_STATUS_PORT) & PS2_STATUS_OUTPUT_FULL) != 0U) {
            return GEO_TRUE;
        }
    }

    return GEO_FALSE;
}

static geo_bool_t ps2_write_command(uint8_t command)
{
    if (ps2_wait_input_clear() == GEO_FALSE) {
        return GEO_FALSE;
    }

    outb(PS2_COMMAND_PORT, command);

    return GEO_TRUE;
}

static geo_bool_t ps2_write_data(uint8_t value)
{
    if (ps2_wait_input_clear() == GEO_FALSE) {
        return GEO_FALSE;
    }

    outb(PS2_DATA_PORT, value);

    return GEO_TRUE;
}

/* discards whatever the firmware left in the output buffer. At most one ring's worth of
 * reads: a loop that drains until empty would follow a device that keeps talking, and
 * the point here is a clean start rather than an empty controller. */
static void ps2_flush_output(void)
{
    for (uint32_t i = 0; i < PS2_BUFFER_SIZE; ++i) {
        if ((inb(PS2_STATUS_PORT) & PS2_STATUS_OUTPUT_FULL) == 0U) {
            return;
        }

        (void)inb(PS2_DATA_PORT);
    }
}

/* the handler between the two units: one byte, into the ring, never blocking. The frame
 * is unused -- the byte is in a port, not in the frame -- and the acknowledgement is
 * F-028's, done after this returns. */
static void ps2_irq(interrupt_frame_t *frame)
{
    (void)frame;

    if (g_ps2.enabled == 0U) {
        /* a byte arriving before the port is in service is firmware residue or a stray;
         * taking it out is the only useful thing to do with it */
        ps2_flush_output();
        return;
    }

    if ((inb(PS2_STATUS_PORT) & PS2_STATUS_OUTPUT_FULL) == 0U) {
        return;
    }

    uint8_t scancode = inb(PS2_DATA_PORT);
    uint8_t next = (uint8_t)((g_ps2.head + 1U) & PS2_MASK);

    if (next == g_ps2.tail) {
        /* full: the byte is dropped, and the count of what was dropped is not kept
         * because nothing in v1 reads it */
        return;
    }

    g_ps2.buffer[g_ps2.head] = scancode;
    g_ps2.head = next;
}

void ps2_init(void)
{
    g_ps2.head = 0U;
    g_ps2.tail = 0U;
    g_ps2.enabled = 0U;

    /* both ports out of service while the controller is configured. A port still live
     * during the configuration delivers into a handler that does not exist yet. */
    (void)ps2_write_command(PS2_CMD_DISABLE_KB);
    (void)ps2_write_command(PS2_CMD_DISABLE_AUX);
    ps2_flush_output();

    /* the configuration byte: interrupt on, clock running. The clock bit is inverted,
     * so it is cleared rather than set -- a keyboard whose clock is held low is a
     * keyboard that never raises a line, and this is the failure that looks like a
     * dead driver. */
    if (ps2_write_command(PS2_CMD_READ_CONFIG) != GEO_FALSE
        && ps2_wait_output_full() != GEO_FALSE) {
        uint8_t config = inb(PS2_DATA_PORT);

        config = (uint8_t)(config | PS2_CONFIG_KB_IRQ);
        config = (uint8_t)(config & (uint8_t)~PS2_CONFIG_KB_CLOCK_OFF);

        if (ps2_write_command(PS2_CMD_WRITE_CONFIG) != GEO_FALSE) {
            (void)ps2_write_data(config);
        }
    }

    /* handler first: a vector with no handler is a panic, and the pin is about to be
     * able to deliver. A refusal here means the vector is taken, so nothing is armed
     * and the controller stays out of service. */
    if (isr_register(VEC_PS2, ps2_irq) != GEO_OK) {
        return;
    }

    /* then the pin. From this write on, a byte in the controller's output buffer
     * reaches ps2_irq. Interrupts may still be masked at the CPU; that is the caller's
     * decision and not part of the route. */
    ioapic_route(PS2_IRQ_KEYBOARD, VEC_PS2, 0U);

    /* and only now the port. The flag is raised first so that the handler's first byte
     * finds a live ring rather than the flush path. */
    g_ps2.enabled = 1U;
    (void)ps2_write_command(PS2_CMD_ENABLE_KB);
}

geo_bool_t ps2_poll(uint8_t *scancode)
{
    if (scancode == 0) {
        return GEO_FALSE;
    }

    if (g_ps2.head == g_ps2.tail) {
        return GEO_FALSE;
    }

    *scancode = g_ps2.buffer[g_ps2.tail];
    g_ps2.tail = (uint8_t)((g_ps2.tail + 1U) & PS2_MASK);

    return GEO_TRUE;
}
