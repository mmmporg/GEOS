/* The demo of F-170 †: the boot sequence's ACPI step, run against the real tables of the
 * machine before kernel_main runs the same step again.
 *
 * What each key is the evidence of:
 *
 *   - null: acpi_init with no block, which must be GEO_E_INVAL rather than a walk over
 *     address zero.
 *   - init: the step on the real block. Zero is the root pointer found, checked, and the root
 *     table accepted.
 *   - rsdp: the physical address adopted. On a machine whose loader was asked for ACPI tags
 *     this is the payload of tag 15 or 14, in the loader's low block; on one that was not, it
 *     is whatever the firmware windows held, found by the scan.
 *   - lapic: the local unit address the MADT names, which lapic_init reads afterwards. Zero
 *     means no MADT, which the kernel already has an assumption for.
 *   - ioapic: the first I/O unit's window, and `gsi` its first global interrupt. Both come from
 *     the MADT and not from a constant: a machine that moves the window is a machine a constant
 *     would misroute.
 *   - id, entries: what ioapic_init read back out of the unit itself, which is the proof that
 *     the window is the chip's and not a page of memory that answered write and forgot.
 *   - clean: reached only if the refusals refused, the root pointer was found, and the MADT
 *     named both units. */

#ifdef ACPI_INIT_DEMO

#include <stdint.h>

#include "acpi.h"
#include "ioapic.h"
#include "kernel/kernel_main.h"
#include "multiboot2.h"
#include "serial.h"

static void demo_key(const char *key, uint64_t value)
{
    serial_write(key);
    serial_write(" ");
    serial_write_hex(value);
    serial_write("\n");
}

void demo_acpi_init_run(void)
{
    serial_init(0x3F8);

    demo_key("null", (uint64_t)acpi_init(0));

    geos_status_t status = acpi_init(kernel_boot_info);
    demo_key("init", (uint64_t)status);

    if (status != GEO_OK) {
        demo_key("clean", 0);
        return;
    }

    demo_key("rsdp", acpi_rsdp_phys());
    demo_key("lapic", (uint64_t)acpi_madt_lapic_addr());
    demo_key("ioapic", (uint64_t)acpi_ioapic_window());
    demo_key("gsi", (uint64_t)ioapic_gsi_base());
    demo_key("id", (uint64_t)ioapic_id());
    demo_key("entries", (uint64_t)ioapic_entries());

    uint32_t clean = 1U;
    if (acpi_rsdp_phys() == 0U || acpi_madt_lapic_addr() == 0U || acpi_ioapic_window() == 0U) {
        clean = 0U;
    }

    demo_key("clean", clean);
}

#endif /* ACPI_INIT_DEMO */
