/* GEOS PS/2 keyboard.
 * F-100 and F-101: the controller brought up so that it raises one interrupt line, and
 * a scan code taken out of a bounded ring. Between them sits the handler that no unit
 * number owns -- the sheet says the buffer of `ps2_state_t` is "rempli par IRQ 1/12",
 * and a ring nothing fills would make F-101 a function that always answers empty.
 *
 * The 8042 is two ports one byte wide: a data port, and a port that is a status
 * register when read and a command register when written. Nothing here is MMIO, so no
 * mapping is involved; the controller answers at 0x60/0x64 from the first instruction
 * the kernel executes and keeps answering after init.
 *
 * The structure is section 2.4 of the sheet: `buffer[8]`, `head`, `tail`, `enabled`,
 * sixteen bytes. Eight bytes of ring and three single byte indices make eleven; the
 * last five are padding, so that the size the sheet quotes is the size the structure
 * actually has and a later field lands inside a frame already known.
 *
 * Sheet section 3.5 names no vector for the keyboard: it stops at `VEC_AUDIO 0x43` and
 * jumps to the IPIs at 0x50. The next free vector is taken here and the deviation is
 * recorded rather than hidden. */

#ifndef GEOS_PS2_H
#define GEOS_PS2_H

#include <stdint.h>

#include "kernel/port.h"
#include "status.h"

/* the two ports. The second one answers twice: read gives the status, write takes a
 * command, and both live at the same address because the 8042 has one register file
 * and no separate command latch. */
#define PS2_DATA_PORT    0x60U
#define PS2_STATUS_PORT  0x64U
#define PS2_COMMAND_PORT 0x64U

/* the two status bits this driver tests. Bit 0 set means a byte waits in the data
 * port and reading it will not block; bit 1 set means the controller has not yet
 * taken the byte that was written to it, and a second write would be lost. */
#define PS2_STATUS_OUTPUT_FULL (1U << 0)
#define PS2_STATUS_INPUT_FULL  (1U << 1)

/* the controller commands. The four port commands take the two device ports out of and
 * back into service; the configuration pair reads and writes the one byte that holds
 * both devices' interrupt enables and clock bits. */
#define PS2_CMD_READ_CONFIG  0x20U
#define PS2_CMD_WRITE_CONFIG 0x60U
#define PS2_CMD_DISABLE_AUX  0xA7U
#define PS2_CMD_ENABLE_AUX   0xA8U
#define PS2_CMD_DISABLE_KB   0xADU
#define PS2_CMD_ENABLE_KB    0xAEU
/* puts the next data byte into the output buffer as though the device had sent it.
 * Used by the demo to manufacture a scan code on a machine nobody is typing on; the
 * path it exercises is the real one, from the controller into the handler. */
#define PS2_CMD_WRITE_OUTPUT 0xD2U

/* configuration byte bits. Bit 0 gates the keyboard's interrupt line and bit 1 the
 * auxiliary device's; bit 4 is the keyboard clock, and it is inverted: set means the
 * clock is held low, which is a controller that will never raise IRQ1. */
#define PS2_CONFIG_KB_IRQ       (1U << 0)
#define PS2_CONFIG_AUX_IRQ      (1U << 1)
#define PS2_CONFIG_KB_CLOCK_OFF (1U << 4)
#define PS2_CONFIG_TRANSLATE    (1U << 6)

/* the two interrupt lines of the controller, and the vector F-100 routes the keyboard
 * to. A vector below 0x20 is a processor exception and 0xFF is the spurious one, so
 * the keyboard sits above the four device vectors the sheet already names. */
#define PS2_IRQ_KEYBOARD 1U
#define PS2_IRQ_AUX      12U
#define VEC_PS2          0x44U

/* the ring is eight slots, seven of them usable. `head == tail` is the empty state and
 * there is no separate count, so one slot always stays free: the byte offered while the
 * ring holds seven is the one the handler drops rather than wait for room. */
#define PS2_BUFFER_SIZE 8U
#define PS2_MASK        (PS2_BUFFER_SIZE - 1U)

/* bounded polls of the status register. A controller that never clears its input
 * buffer has to make the boot fail rather than hang it, and no real 8042 takes more
 * than a few hundred microseconds to take a byte. */
#define PS2_POLL_LIMIT 0x10000U

/* section 2.4: the ring, its two indices, and the flag that says the controller is
 * live. Twelve bytes of content, sixteen as the sheet states. */
typedef struct {
    uint8_t buffer[PS2_BUFFER_SIZE];
    uint8_t head;
    uint8_t tail;
    uint8_t enabled;
    uint8_t pad[5];
} ps2_state_t;

GEOS_STATIC_ASSERT(sizeof(ps2_state_t) == 16, "ps2_state_t is 16 bytes");

extern ps2_state_t g_ps2;

/* F-100. Takes both device ports out of service, flushes whatever the firmware left in
 * the output buffer, turns the keyboard's interrupt bit on in the configuration byte,
 * registers the handler, routes IRQ1 to VEC_PS2 and only then puts the keyboard port
 * back in service.
 *
 * The order is the point: the pin is armed after the handler exists, and the port is
 * enabled after the pin is armed, so no byte can arrive at a vector nobody answers.
 *
 * Pre: the I/O APIC has been brought up by ioapic_init, and the local unit by
 * lapic_init; interrupts may still be masked, and must be unmasked by the caller once
 * it is ready to take them. */
void ps2_init(void);

/* F-101. Pops one scan code. Answers GEO_FALSE with the ring empty and with a null
 * output pointer, so a caller can spin on the answer without a separate length test.
 * Never blocks, never loops, and is safe from a handler as well as from the kernel. */
geo_bool_t ps2_poll(uint8_t *scancode);

#endif /* GEOS_PS2_H */
