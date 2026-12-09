/* 16550 UART, polling side.
 * The serial port is the boot trace channel and the panic dump: it exists before
 * the framebuffer, before the GPU, and it survives them. Only the parts the
 * trace needs are here; interrupts are never enabled, every write polls. */

#ifndef GEOS_DRIVERS_IO_SERIAL_H
#define GEOS_DRIVERS_IO_SERIAL_H

#include <stdint.h>

/* first port of the 16550, the only one the kernel uses */
#define SERIAL_COM1 0x3F8

/* register offsets, added to the base of the port */
#define SERIAL_REG_DATA 0  /* THR on write, RBR on read, DLL with DLAB */
#define SERIAL_REG_IER  1  /* interrupt enable, DLM with DLAB */
#define SERIAL_REG_FCR  2  /* FIFO control on write, IIR on read */
#define SERIAL_REG_LCR  3  /* line control */
#define SERIAL_REG_MCR  4  /* modem control */
#define SERIAL_REG_LSR  5  /* line status, bit 5 is transmitter empty */
#define SERIAL_REG_MSR  6  /* modem status */
#define SERIAL_REG_SCR  7  /* scratch, unused */

/* LCR: 8 bits, no parity, one stop bit, and the divisor latch access bit */
#define SERIAL_LCR_8N1  0x03
#define SERIAL_LCR_DLAB 0x80

/* FCR: enable the FIFO, clear both queues, trigger at 14 bytes */
#define SERIAL_FCR_INIT 0xC7

/* MCR: data terminal ready, request to send, OUT2 which gates the interrupt
 * line. Interrupts stay disabled by IER, OUT2 is set anyway so that a later
 * unit can arm them without touching the wiring. */
#define SERIAL_MCR_INIT 0x0B

/* LSR bits used by the polling writer */
#define SERIAL_LSR_DATA_READY 0x01
#define SERIAL_LSR_THR_EMPTY  0x20

/* 115200 baud from a 1.8432 MHz reference: 1843200 / (16 * 115200) = 1 */
#define SERIAL_DIVISOR 1

typedef struct {
    uint16_t base;          /* data register of the port, 0x3F8 for COM1 */
    uint8_t  initialized;   /* set once the divisor and the frame format are in */
    uint8_t  reserved0[5];  /* pads base and initialized to eight bytes */
    uint64_t lock;          /* unused in v1: one CPU, F-016 writes without a lock */
    uint8_t  reserved1[16]; /* keeps the size the contract froze, room for v2 SMP */
} serial_port_t;

_Static_assert(sizeof(serial_port_t) == 32, "serial_port_t is frozen at 32 bytes");

extern serial_port_t g_serial;

/* Program the port: 115200 8N1, FIFO on, interrupts off, polling only.
 * Idempotent: a second call for the same base returns without touching a
 * register, so a driver that opens the port defensively cannot disturb a
 * configuration already in use. */
void serial_init(uint16_t base);

/* Write a NUL-terminated string, byte by byte, waiting on LSR.5 before each one.
 * Blocking: the trace is never dropped, only delayed. Safe from any context,
 * including an interrupt handler and a panic, because it takes no lock and
 * touches no memory the interrupted code could be halfway through.
 * The bytes are written as given: the caller emits the carriage return. */
void serial_write(const char *s);

#endif /* GEOS_DRIVERS_IO_SERIAL_H */