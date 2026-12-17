/* F-034: bring the I/O APIC up quiet.
 *
 * The unit is the second half of the interrupt controller and the first device the
 * kernel drives that is not inside the CPU. It has no probe: the MADT says where the
 * window is and which GSI range it owns, and both are passed in rather than found,
 * because a kernel that guesses a physical address is a kernel that works on one
 * machine.
 *
 * The state it leaves behind is deliberate silence: every redirection entry present
 * and masked, no vector, destination zero. An entry that names a vector before the
 * handler for that vector exists takes the machine down the first time a pin
 * asserts, and a pin is asserted by hardware the kernel does not control.
 */

#include "ioapic.h"

#include "cpu_local.h"
#include "kernel/kernel_main.h"
#include "kernel/assert.h"

/* Where the window sits in the address space the kernel runs in. The physical page
 * was mapped at boot through the direct map -- see the I/O APIC block of
 * build_page_tables -- and this is the only offset the accessors add. */
#define DIRECT_MAP_BASE 0xFFFF800000000000ULL

/* One override record, narrow on purpose: the ACPI structure carries the entry type
 * and length, which matter to the parser and to nothing here. */
typedef struct {
    uint8_t bus;
    uint8_t source;
    uint32_t gsi;
    uint16_t flags;
} ioapic_iso_t;

static ioapic_iso_t g_iso[IOAPIC_ISO_MAX];
static uint32_t g_iso_count;

static volatile uint32_t *g_ioapic_window;
static uint32_t g_ioapic_base;
static uint32_t g_ioapic_gsi_base;
static uint32_t g_ioapic_entries;
static uint32_t g_ioapic_id;

uint32_t ioapic_read(uint8_t reg)
{
    volatile uint32_t *sel = g_ioapic_window + (IOAPIC_IOREGSEL / 4U);
    volatile uint32_t *win = g_ioapic_window + (IOAPIC_IOWIN / 4U);

    /* Two accesses to the same page, and the order between them is the interface:
     * the window register answers for whatever the selector holds, so the selector
     * write must be visible to the unit before the read of the window is issued.
     * Writes to device memory on x86 are not reordered against each other, and a
     * read is not reordered before a write to the same page, so no barrier is
     * needed and none is inserted. */
    *sel = reg;
    return *win;
}

void ioapic_write(uint8_t reg, uint32_t value)
{
    volatile uint32_t *sel = g_ioapic_window + (IOAPIC_IOREGSEL / 4U);
    volatile uint32_t *win = g_ioapic_window + (IOAPIC_IOWIN / 4U);

    *sel = reg;
    *win = value;
}

uint32_t ioapic_base(void)
{
    return g_ioapic_base;
}

uint32_t ioapic_gsi_base(void)
{
    return g_ioapic_gsi_base;
}

uint32_t ioapic_entries(void)
{
    return g_ioapic_entries;
}

uint32_t ioapic_id(void)
{
    return g_ioapic_id;
}

void ioapic_add_iso(uint8_t bus, uint8_t source, uint32_t gsi, uint16_t flags)
{
    /* A machine with more overrides than the table holds is a machine whose tables
     * are not what this kernel expects; the extra ones are dropped rather than
     * overwriting a live record, and the count stops at the cap. */
    if (g_iso_count >= IOAPIC_ISO_MAX) {
        return;
    }

    g_iso[g_iso_count].bus = bus;
    g_iso[g_iso_count].source = source;
    g_iso[g_iso_count].gsi = gsi;
    g_iso[g_iso_count].flags = flags;
    g_iso_count++;
}

uint32_t ioapic_gsi_of(uint8_t irq)
{
    for (uint32_t i = 0; i < g_iso_count; i++) {
        if (g_iso[i].bus == 0U && g_iso[i].source == irq) {
            return g_iso[i].gsi;
        }
    }

    /* No override: the identity mapping, offset by the unit's own base. On a
     * machine with one I/O APIC and a base of zero this is the IRQ number itself,
     * which is why every driver that forgets the overrides still works there and
     * fails on a laptop. */
    return g_ioapic_gsi_base + (uint32_t)irq;
}

/* Polarity and trigger for one GSI: the override's flags if there is one, otherwise
 * the ISA default the specification states -- active high, edge triggered. */
static uint32_t redir_shape(uint8_t irq)
{
    for (uint32_t i = 0; i < g_iso_count; i++) {
        if (g_iso[i].bus == 0U && g_iso[i].source == irq) {
            uint16_t flags = g_iso[i].flags;
            uint32_t shape = 0U;

            /* bits 1:0 polarity: 0 default, 1 active high, 3 active low */
            if ((flags & 0x3U) == 3U) {
                shape |= IOAPIC_REDIR_POLARITY_LOW;
            }
            /* bits 3:2 trigger: 0 default, 1 edge, 3 level */
            if (((flags >> 2) & 0x3U) == 3U) {
                shape |= IOAPIC_REDIR_TRIGGER_LEVEL;
            }
            return shape;
        }
    }

    return 0U;
}

void ioapic_route(uint8_t irq, uint8_t vec, cpu_id_t target)
{
    GEOS_ASSERT((uint32_t)target < (uint32_t)MAX_CPUS);
    GEOS_ASSERT(g_ioapic_entries != 0U);

    uint32_t gsi = ioapic_gsi_of(irq);

    /* Inside the chip: an index past the count the unit reported is a register the
     * unit discards, so the route would silently not exist. */
    GEOS_ASSERT(gsi >= g_ioapic_gsi_base);
    GEOS_ASSERT((gsi - g_ioapic_gsi_base) < g_ioapic_entries);

    uint32_t index = gsi - g_ioapic_gsi_base;
    uint8_t low_reg = (uint8_t)(IOAPIC_REDTBL + index * 2U);
    uint8_t high_reg = (uint8_t)(low_reg + 1U);

    uint32_t dest = g_cpu_locals[target].lapic_id;

    uint32_t low = (uint32_t)vec |
                   IOAPIC_REDIR_DELIVERY_MASK_FIXED |
                   redir_shape(irq);

    /* Masked first: the vector is in the entry but the pin cannot deliver. */
    ioapic_write(low_reg, low | IOAPIC_REDIR_MASKED);

    /* Then the destination, which is the APIC id of the target CPU in the top
     * byte. Written while masked so that an entry with a stale destination cannot
     * deliver to the wrong processor in between. */
    ioapic_write(high_reg, dest << 24);

    /* Last, the same low half without the mask: this is the write that arms the
     * pin, and it is the reason the two above can be in any order. */
    ioapic_write(low_reg, low);
}

void ioapic_init(uint32_t mmio, uint32_t gsi_base)
{
    g_ioapic_base = mmio;
    g_ioapic_gsi_base = gsi_base;
    g_ioapic_window = (volatile uint32_t *)(uintptr_t)(DIRECT_MAP_BASE + (uint64_t)mmio);

    /* Identity and size come from the unit, not from a constant: the number of
     * redirection entries is a property of the chip, and writing past the last one
     * is a write the unit discards while the mask never lands on a real pin. */
    uint32_t id_reg = ioapic_read(IOAPIC_ID);
    uint32_t ver_reg = ioapic_read(IOAPIC_VER);

    g_ioapic_id = (id_reg >> IOAPIC_ID_SHIFT) & IOAPIC_ID_MASK;
    g_ioapic_entries =
        ((ver_reg >> IOAPIC_VER_MAX_REDIR_SHIFT) & IOAPIC_VER_MAX_REDIR_MASK) + 1U;

    /* Every entry, low half then high half. The low half carries the mask bit, and
     * writing it is what silences the pin; the high half is the destination APIC id
     * and is zeroed so that a stale destination cannot survive from the firmware's
     * own routing. A masked entry's vector and destination do not matter, but an
     * unmasked one's do, and F-035 will write both halves before clearing the mask. */
    for (uint32_t i = 0; i < g_ioapic_entries; i++) {
        uint32_t low = IOAPIC_REDTBL + i * 2U;
        ioapic_write((uint8_t)low, IOAPIC_REDIR_MASKED);
        ioapic_write((uint8_t)(low + 1U), 0U);
    }
}
