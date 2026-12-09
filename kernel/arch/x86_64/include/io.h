/* Port I/O for x86_64.
 * The only way the kernel talks to a legacy device: two instructions and an
 * inline wrapper around each. No locking, no serialisation, no bookkeeping: a
 * driver that needs any of that builds it above these. */

#ifndef GEOS_ARCH_X86_64_IO_H
#define GEOS_ARCH_X86_64_IO_H

#include <stdint.h>

static inline void outb(uint16_t port, uint8_t value)
{
    __asm__ volatile ("outb %0, %1" : : "a"(value), "Nd"(port));
}

static inline uint8_t inb(uint16_t port)
{
    uint8_t value;

    __asm__ volatile ("inb %1, %0" : "=a"(value) : "Nd"(port));

    return value;
}

/* A write to an unused port, four to five bus cycles on the ISA bridge. The
 * 16550 needs it between two configuration writes that must not overlap. */
static inline void io_wait(void)
{
    outb(0x80, 0);
}

#endif /* GEOS_ARCH_X86_64_IO_H */