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

/* Where the window sits in the address space the kernel runs in. The physical page
 * was mapped at boot through the direct map -- see the I/O APIC block of
 * build_page_tables -- and this is the only offset the accessors add. */
#define DIRECT_MAP_BASE 0xFFFF800000000000ULL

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
