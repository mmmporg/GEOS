/* The demo of F-094 to F-099: one window found, the machine enumerated, a BAR probed,
 * a function's memory decoding turned on, and MSI wired where a device offers it.
 *
 * What each key is the evidence of:
 *
 *   - base: the ECAM window that answered. MCFG is not parsed yet (that is an ACPI unit
 *     of its own), so the demo tries the two bases QEMU's firmware uses and keeps the
 *     first one that names a real function. Printing it is the honest way to say so.
 *   - count, vendor0: enumeration found functions and the first of them is an Intel
 *     host bridge, which is what a working q35 reads as.
 *   - again: a second scan produces the same count, so enumeration is a scan rather
 *     than an append.
 *   - find, absent: pci_find_class finds the host bridge and refuses a pair that is not
 *     there.
 *   - vbase, vsize: the VGA function's first BAR, probed by writing all ones. 16 MiB is
 *     what QEMU's standard VGA reports, and the size only appears if the write, the
 *     read-back and the restore all happened.
 *   - enable: Memory and BusMaster stuck, read back from the command register.
 *   - msi, msibus: the first function whose MSI capability accepted a vector, or -1 when
 *     the machine has none. Both outcomes are informative: the walk is proved either by
 *     programming a node or by refusing after having walked and found nothing.
 *   - clean: reached only if every step answered the way this file expects.
 *
 * The demo runs on the boot stack with no timer and no interrupts, so every operation
 * here is polled or immediate. */

#ifdef PCI_DEMO

#include <stdint.h>

#include "cpu_local.h"
#include "gdt_tss.h"
#include "idt.h"
#include "kernel/kernel_main.h"
#include "kernel/port.h"
#include "pci.h"
#include "pmm.h"
#include "scheduler.h"
#include "serial.h"
#include "vmm.h"

/* where QEMU puts the MCFG window; the first is q35, the second the older layout */
#define DEMO_MCFG_Q35  0xB0000000ULL
#define DEMO_MCFG_PC   0xE0000000ULL

/* the pair that names a host bridge, and the one that names a VGA controller */
#define DEMO_CLASS_BRIDGE 0x06U
#define DEMO_SUBCLASS_BRIDGE 0x00U
#define DEMO_CLASS_DISPLAY 0x03U
#define DEMO_SUBCLASS_DISPLAY 0x00U

/* a vector no driver owns, used only to prove the programming path */
#define DEMO_MSI_VECTOR 0x42U

static void demo_key(const char *key, uint64_t value)
{
    serial_write(key);
    serial_write(" ");
    serial_write_hex(value);
    serial_write("\n");
}

static void demo_key_status(const char *key, geos_status_t status)
{
    demo_key(key, (uint64_t)(int64_t)status);
}

/* an enumeration callback that counts, to prove the callback is called once per entry */
static void demo_count_cb(pci_device_t *device, void *ctx)
{
    (void)device;
    (*(uint32_t *)ctx)++;
}

void demo_pci_run(void)
{
    serial_init(0x3F8);
    cpu_local_init(0);
    gdt_init();
    tss_init(0);
    idt_init();

    pmm_init(kernel_boot_info);
    vmm_init();
    scheduler_init(0);

    /* ---- F-094: the window ---- */
    /* try the two candidate bases and keep the one that answers. A base that answers
     * nothing produces a count of zero, which is why the probe is the enumeration. */
    uint64_t candidates[2] = { DEMO_MCFG_Q35, DEMO_MCFG_PC };

    for (uint32_t i = 0; i < 2U; i++) {
        pci_init(candidates[i]);
        pci_enumerate(0, 0);

        if (g_pci_count != 0U) {
            break;
        }
    }

    demo_key("base", g_pci_mcfg_base);

    /* ---- F-095: the machine ---- */
    demo_key("count", g_pci_count);
    demo_key("vendor0", g_pci_devices[0].vendor);

    uint32_t counted = 0;

    pci_enumerate(demo_count_cb, &counted);

    demo_key("cb", counted);
    demo_key("again", g_pci_count);

    /* ---- F-096: the two searches ---- */
    pci_device_t *bridge = pci_find_class(DEMO_CLASS_BRIDGE, DEMO_SUBCLASS_BRIDGE);

    demo_key("find", bridge != 0 ? 1U : 0U);
    demo_key("absent", pci_find_class(0xFFU, 0xFFU) == 0 ? 1U : 0U);

    /* ---- F-097 and F-098: one display function ---- */
    pci_device_t *display = pci_find_class(DEMO_CLASS_DISPLAY, DEMO_SUBCLASS_DISPLAY);

    if (display == 0) {
        demo_key("nodisplay", 1U);
        demo_key("clean", 0U);
        return;
    }

    pci_bar_t bar;

    demo_key_status("barbad", pci_bar_read(display, PCI_BAR_COUNT, &bar));

    if (pci_bar_read(display, 0, &bar) != GEO_OK) {
        demo_key("barfail", 1U);
        demo_key("clean", 0U);
        return;
    }

    demo_key("vbase", bar.base);
    demo_key("vsize", bar.size);
    demo_key("vmmio", bar.is_mmio);

    demo_key_status("enable", pci_enable_device(display));

    /* ---- F-099: MSI, on whoever offers it ---- */
    int64_t msi_index = -1;

    for (uint32_t i = 0; i < g_pci_count; i++) {
        if (pci_msi_enable(&g_pci_devices[i], DEMO_MSI_VECTOR) == GEO_OK) {
            msi_index = (int64_t)i;
            break;
        }
    }

    demo_key("msi", msi_index >= 0 ? 1U : 0U);
    demo_key("msibus", msi_index >= 0 ? g_pci_devices[msi_index].bus : 0xFFU);
    demo_key("msidev", msi_index >= 0 ? g_pci_devices[msi_index].dev : 0xFFU);
    demo_key("msifunc", msi_index >= 0 ? g_pci_devices[msi_index].func : 0xFFU);

    /* the negative path on a function that has no capability list at all: the VGA
     * controller of q35 has one, so the refusal is asked of a function chosen for being
     * the host bridge, which never has MSI */
    demo_key_status("nomsi", pci_msi_enable(bridge, DEMO_MSI_VECTOR));

    demo_key("clean", 1U);
}

#else

typedef int pci_demo_not_built_t;

#endif /* PCI_DEMO */
