/* The I/O APIC, F-034 onward.
 *
 * One device, two registers, and everything behind them is indirect: a register
 * number written to IOREGSEL, then the value read or written through IOWIN. That
 * indirection is the whole interface, and it is why every function here takes a
 * register index rather than an offset -- the window is sixteen bytes wide and
 * nothing else in the page means anything.
 *
 * The unit is not optional. The local unit can deliver what the CPU raises itself,
 * a timer or an IPI, but every interrupt that comes from outside -- the keyboard,
 * the disk, the network, the audio codec the engine will care about -- arrives on
 * one of this unit's pins and reaches a vector only because a redirection entry
 * names it. With every entry masked the machine runs with no external interrupt at
 * all, which is the state F-034 leaves it in on purpose: a pin that starts
 * delivering before its driver exists delivers a vector nobody answers.
 */

#ifndef GEOS_X86_64_IOAPIC_H
#define GEOS_X86_64_IOAPIC_H

#include <stdint.h>

#include "types.h"

/* the two registers, as bytes from the window base */
#define IOAPIC_IOREGSEL  0x00U
#define IOAPIC_IOWIN     0x10U

/* the indirect register numbers. ID and VER are read only and answer before any
 * entry is touched, which is how the table size is found: VER's bits 23:16 hold the
 * index of the last entry, so the count is that plus one and it is 24 on this
 * machine rather than the 16 an older chip had. */
#define IOAPIC_ID        0x00U
#define IOAPIC_VER       0x01U
#define IOAPIC_ARB       0x02U
#define IOAPIC_REDTBL    0x10U   /* two registers per entry, low then high */

/* low half of a redirection entry. Bits 10:8 delivery mode (000 fixed), bit 11
 * destination mode (0 physical), bit 13 polarity (0 active high), bit 15 trigger
 * (0 edge), bit 16 mask. Level and active low are what the MADT overrides say for
 * a given pin, and applying them is F-035's job; F-034 writes entries that are
 * masked and otherwise default, so no pin can deliver before its route exists. */
#define IOAPIC_REDIR_MASKED       (1U << 16)
#define IOAPIC_REDIR_TRIGGER_LEVEL (1U << 15)
#define IOAPIC_REDIR_POLARITY_LOW  (1U << 13)
#define IOAPIC_REDIR_DELIVERY_MASK       (7U << 8)
#define IOAPIC_REDIR_DELIVERY_MASK_FIXED (0U << 8)

/* VER bits 23:16: the index of the last entry, so the count is this plus one */
#define IOAPIC_VER_MAX_REDIR_SHIFT 16U
#define IOAPIC_VER_MAX_REDIR_MASK  0xFFU

/* ID bits 27:24. Not the same number as the local unit's id, and nothing requires
 * them to agree: one names the chip that raises interrupt vectors, the other the
 * chip that receives them. */
#define IOAPIC_ID_SHIFT 24U
#define IOAPIC_ID_MASK  0x0FU

/* Brings the unit up at a physical window: reads its identity and size, then writes
 * every redirection entry masked with a zero vector and destination, and records the
 * window and the GSI base for F-035.
 *
 * `mmio` must be a page the kernel can reach -- on this platform 0xFEC00000, mapped
 * read write, cache off, by the boot tables. `gsi_base` is the first global system
 * interrupt number this unit owns; the MADT says what it is, and a machine with two
 * I/O APICs gives the second one a non zero base, which is why the entry index and
 * the GSI are not the same number and never assumed to be.
 *
 * Idempotent in the sense that matters: running it twice leaves the same state, all
 * entries masked. It does not clear a route that F-035 wrote, because masking is
 * what it writes, so a rerun is a reset to silence, not a restore. */
void ioapic_init(uint32_t mmio, uint32_t gsi_base);

/* Reads and writes one indirect register of the unit brought up by ioapic_init. The
 * index is the register number of the table above, not a byte offset. A read of an
 * unimplemented index answers zero on this hardware rather than faulting, so nothing
 * here guards the range; a write to one is discarded by the unit. */
uint32_t ioapic_read(uint8_t reg);
void ioapic_write(uint8_t reg, uint32_t value);

/* What ioapic_init found: the window, the first GSI, the number of entries and the
 * id. Valid after ioapic_init; before it the values are zero and must not be used. */
uint32_t ioapic_base(void);
uint32_t ioapic_gsi_base(void);
uint32_t ioapic_entries(void);
uint32_t ioapic_id(void);

/* An override from the bus's own interrupt number to a GSI, as the MADT states it.
 * Only the fields routing needs: the flags carry polarity in bits 1:0 and trigger
 * mode in bits 3:2, with 0 meaning "whatever the bus does by default", which for
 * ISA is active high and edge.
 *
 * F-036 and F-037 will fill these from the ACPI tables. Until then the table is
 * empty and an IRQ maps to the GSI of the same number, which is the identity
 * mapping the specification says a machine without an override has. */
#define IOAPIC_ISO_MAX 16

void ioapic_add_iso(uint8_t bus, uint8_t source, uint32_t gsi, uint16_t flags);

/* Routes an interrupt to a vector on a CPU: resolves the IRQ to a GSI through the
 * overrides, writes the destination and the vector into that entry, and clears the
 * mask last.
 *
 * The order is the point. An entry that names a vector while unmasked is a pin that
 * can deliver into a handler that is not installed yet, and a pin is asserted by
 * hardware the kernel does not control. So the entry is written masked with its
 * vector and polarity, then its destination, and only then is the mask cleared --
 * three writes, and the last one is the one that arms it.
 *
 * The GSI must fall inside this unit's range: an entry index past the count the
 * unit reported is outside the chip, so it is refused by an assertion rather than
 * written and lost. */
void ioapic_route(uint8_t irq, uint8_t vec, cpu_id_t target);

/* The GSI an IRQ resolves to, overrides applied. Exposed because the driver that
 * asks for a route usually wants to know which line it is talking about. */
uint32_t ioapic_gsi_of(uint8_t irq);

#endif /* GEOS_X86_64_IOAPIC_H */
