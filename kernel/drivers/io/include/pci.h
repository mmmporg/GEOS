/* GEOS PCI/PCIe.
 * F-094 to F-099: the substrate every other driver needs. Nothing here touches a
 * device's own registers; this file only knows how to find a function, how big its
 * BARs are, how to turn its memory decoding on, and how to point its MSI at a vector.
 *
 * Configuration space is reached through ECAM, so the only address arithmetic in the
 * whole driver is the sheet's PCI_ECAM_ADDR. The base comes from the ACPI MCFG table
 * and is stored once by pci_init; every later access is that base plus
 * (bus << 20 | dev << 15 | func << 12 | offset).
 *
 * The structure sizes of sheet section 2.4 do not add up: `pci_device_t` is quoted at
 * 96 bytes while `bar[6]` alone is six `pci_bar_t` of 24, 144 bytes. Six BAR entries
 * are what the hardware has and what section 5.6 enumerates over, so the bars stay and
 * the device grows: 164 bytes of fields, 168 after the round. `pci_bar_t` is exactly
 * the sheet's 24 and is asserted. The deviation is recorded rather than hidden. */

#ifndef GEOS_PCI_H
#define GEOS_PCI_H

#include <stdint.h>

#include "status.h"

/* the registry is the sheet's: an entry per function, 32 of them, boot context */
#define MAX_PCI_DEVICES 32U

/* the six address registers of a function, and the one register that decides whether
 * they are even decoded */
#define PCI_BAR_COUNT 6U

/* section 3.7: the three command bits any driver cares about */
#define PCI_CMD_MEM      0x0002U
#define PCI_CMD_BUSMASTER 0x0004U
#define PCI_CMD_INTX     0x0400U

/* offsets inside one function's 4 KiB of configuration space, named so that no bare
 * number appears at a call site */
#define PCI_VENDOR_ID  0x00U
#define PCI_DEVICE_ID  0x02U
#define PCI_COMMAND    0x04U
#define PCI_STATUS     0x06U
#define PCI_REVISION   0x08U
#define PCI_PROG_IF    0x09U
#define PCI_SUBCLASS   0x0AU
#define PCI_CLASS_CODE 0x0BU
#define PCI_BAR0       0x10U
#define PCI_CAP_PTR    0x34U
#define PCI_IRQ_LINE   0x3CU

/* the header type: bit 7 says the function is one of several on the device, and a
 * single function device answers 0xFFFF to any higher function number */
#define PCI_HEADER_TYPE 0x0EU
#define PCI_HEADER_MULTI 0x80U

/* capabilities: MSI is the only one this milestone programs, and the message address
 * of every LAPIC is the same window with the target's id in bits 19:12 */
#define PCI_CAP_ID_MSI      0x05U
#define PCI_MSI_ADDR_BASE   0xFEE00000ULL
#define PCI_MSI_ADDR_SHIFT  12U

/* one function's address register, as probed. `size` comes from writing all ones and
 * reading back, which is the only method that works without a datasheet: whatever bits
 * the function implements survive the write, and the size is the span they encode. */
typedef struct pci_bar {
    uint64_t base;
    uint64_t size;
    uint8_t is_mmio;
    uint8_t is_64;
    uint8_t index;
    uint8_t pad[5];
} pci_bar_t;

_Static_assert(sizeof(pci_bar_t) == 24, "pci_bar_t is the sheet's 24 bytes");

/* one entry per discovered function */
typedef struct pci_device {
    uint8_t bus;
    uint8_t dev;
    uint8_t func;
    uint8_t pad0;
    uint16_t vendor;
    uint16_t device;
    uint8_t class_code;
    uint8_t subclass;
    uint8_t prog_if;
    uint8_t pad1;
    pci_bar_t bar[PCI_BAR_COUNT];
    uint32_t caps;
    uint8_t irq_line;
    uint8_t pad2[3];
} pci_device_t;

_Static_assert(sizeof(pci_device_t) == 168,
               "pci_device_t is six 24 byte bars plus twelve bytes of identity");

/* called once per function found, in enumeration order; `ctx` is the caller's */
typedef void (*pci_enum_cb_t)(pci_device_t *device, void *ctx);

/* the base of the ECAM window as the CPU sees it, published because PCI_ECAM_ADDR is
 * written in terms of it and because a demo has to be able to say which window it used */
extern uint64_t g_pci_mcfg_base;

/* Where the window lives in the kernel half. The whole ECAM is 256 MiB — one megabyte
 * per bus, 256 buses — and it is mapped once, uncached, by pci_init. A fixed address is
 * right here: there is exactly one PCI host bridge in this kernel's world, and a
 * dynamic allocator for one window would be a subsystem invented for a single user. */
#define PCI_ECAM_VIRT 0xFFFF900000000000ULL
#define PCI_ECAM_SIZE 0x10000000ULL

/* address of one function's configuration space inside the mapped window */
#define PCI_ECAM_ADDR(b, d, f, o) \
    (g_pci_mcfg_base + (((uint64_t)(b) << 20) | ((uint64_t)(d) << 15) | \
                        ((uint64_t)(f) << 12) | ((uint64_t)(o) & 0xFFFU)))

/* F-094. Boot context. Takes the ECAM base from the ACPI MCFG table, maps the 256 MiB
 * window at PCI_ECAM_VIRT uncached, and remembers the address the CPU will use.
 *
 * Mapping is part of this unit and not of its caller, and the reason is in what the
 * other five units do: they read configuration space, and the direct map covers RAM,
 * not the MMIO hole the window sits in. A driver that stored a base it could not reach
 * would be a driver whose first read faults. Uncached is the memory type the PCIe
 * specification asks for, and vmm_map_mmio is the one call that sets it.
 *
 * A base of 0 means "no window"; then nothing is mapped, and every later unit refuses
 * instead of reading address 0. A mapping that the address space already covers is also
 * a refusal: one window, one owner. */
void pci_init(uint64_t mcfg_base);

/* F-095. Boot context. Walks bus 0..255, every device 0..31, every function 0..7, and
 * records each function whose vendor is neither 0xFFFF (nothing there) nor 0x0000.
 *
 * Function 0 is read first: a multi function header bit says whether the remaining
 * seven exist, and reading them on a single function device returns 0xFFFF for a
 * reason that would look like an empty slot. The registry is emptied first, so a second
 * call rescans rather than appends. `cb` may be null.
 *
 * The registry stops at MAX_PCI_DEVICES: a machine with more functions than that loses
 * the tail rather than the table, and the count says how many were kept. */
void pci_enumerate(pci_enum_cb_t cb, void *ctx);

/* F-096. Kernel context. Linear search over the kept functions, class then subclass;
 * the first match wins, because a class with two functions of the same pair is a
 * machine where the choice needs a policy this function does not have. */
pci_device_t *pci_find_class(uint8_t class_code, uint8_t subclass);

/* F-097. Kernel context. Fills `out` from the function's `idx` register.
 *
 * Memory decoding is turned off for the duration and restored after: while a BAR holds
 * all ones the function answers at an address it does not own, and on real hardware
 * that is a bus conflict, not a probe. The original value is read once and written back
 * once, so a failure to read cannot corrupt the register.
 *
 * A register that reads back zero is unimplemented and is refused, not reported as a
 * zero sized BAR. An I/O register is reported with is_mmio clear and a 32 bit size: the
 * span is computed from the bits that survive, with the low two masked since they are
 * the type and not the address. A 64 bit memory register takes the next register as its
 * high half, so `idx` advances by two and the high half must be in range. */
geos_status_t pci_bar_read(pci_device_t *device, uint8_t idx, pci_bar_t *out);

/* F-098. Kernel context. Sets Memory and BusMaster, then reads the command register
 * back: a write that did not take is a function that will not answer, and finding that
 * out here is finding it out with a device name in hand. */
geos_status_t pci_enable_device(pci_device_t *device);

/* F-099. Kernel context. Walks the capability list for MSI and programs it.
 *
 * The vector goes in the data register, the target LAPIC's id in bits 19:12 of the
 * message address, and delivery mode and level are cleared so that the message is a
 * fixed, edge, one-shot interrupt. No MSI capability is GEO_E_NODEV: the function
 * exists but cannot be wired this way, which is a different answer from I/O error. */
geos_status_t pci_msi_enable(pci_device_t *device, uint8_t vector);

/* the registry, sheet section 7: written by pci_enumerate, read by everyone */
extern pci_device_t g_pci_devices[MAX_PCI_DEVICES];
extern uint32_t g_pci_count;

#endif /* GEOS_PCI_H */
