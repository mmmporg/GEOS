/* GEOS PCI/PCIe, F-094 to F-099.
 *
 * Every access here goes through ECAM, which is physical memory in the eyes of the CPU.
 * The direct map covers RAM and not the MMIO hole the window sits in, so pci_init maps
 * the 256 MiB window itself, uncached, and g_pci_mcfg_base holds the address the CPU
 * will use. That is why the accessors below add nothing: the base they start from is
 * already a virtual address.
 *
 * Uncached is not an optimization here but the requirement: configuration space must
 * not be served from a cache line that a previous life of the machine left behind. */

#include "pci.h"

#include <stdint.h>

#include "cpu_local.h"
#include "kernel/assert.h"
#include "kernel/port.h"
#include "vmm.h"

uint64_t g_pci_mcfg_base;

pci_device_t g_pci_devices[MAX_PCI_DEVICES];
uint32_t g_pci_count;

/* the capability walk is a linked list inside configuration space. Its length is not
 * stated anywhere, so the walk is bounded: a corrupt list that pointed at itself would
 * otherwise loop forever inside a kernel with interrupts off. */
#define PCI_CAP_WALK_LIMIT 48U

/* one function's configuration space, as the CPU sees it */
static volatile uint8_t *pci_cfg(uint8_t bus, uint8_t dev, uint8_t func, uint16_t off)
{
    return (volatile uint8_t *)(uintptr_t)PCI_ECAM_ADDR(bus, dev, func, off);
}

/* The 32 bit access is the only real one. The two narrower widths are an aligned 32 bit
 * read, a shift and a mask: configuration space has no byte enables that would let a
 * smaller access reach the bus as itself, and the PCIe specification says exactly that
 * -- a 16 bit register is the upper or lower half of a 32 bit word. */
static uint32_t pci_cfg_read32(uint8_t bus, uint8_t dev, uint8_t func, uint16_t off)
{
    volatile uint32_t *word = (volatile uint32_t *)pci_cfg(bus, dev, func, (uint16_t)(off & 0xFFCU));

    return *word;
}

static void pci_cfg_write32(uint8_t bus, uint8_t dev, uint8_t func, uint16_t off, uint32_t value)
{
    volatile uint32_t *word = (volatile uint32_t *)pci_cfg(bus, dev, func, (uint16_t)(off & 0xFFCU));

    *word = value;
}

static uint16_t pci_cfg_read16(uint8_t bus, uint8_t dev, uint8_t func, uint16_t off)
{
    uint32_t word = pci_cfg_read32(bus, dev, func, off);
    uint32_t shift = (uint32_t)(off & 2U) * 8U;

    return (uint16_t)((word >> shift) & 0xFFFFU);
}

static void pci_cfg_write16(uint8_t bus, uint8_t dev, uint8_t func, uint16_t off, uint16_t value)
{
    uint32_t shift = (uint32_t)(off & 2U) * 8U;
    uint32_t word = pci_cfg_read32(bus, dev, func, off);

    word &= ~(0xFFFFU << shift);
    word |= (uint32_t)value << shift;
    pci_cfg_write32(bus, dev, func, off, word);
}

static uint8_t pci_cfg_read8(uint8_t bus, uint8_t dev, uint8_t func, uint16_t off)
{
    uint32_t word = pci_cfg_read32(bus, dev, func, off);
    uint32_t shift = (uint32_t)(off & 3U) * 8U;

    return (uint8_t)((word >> shift) & 0xFFU);
}

/* F-094.
 *
 * The one place a physical address becomes an address the CPU can use: the window is
 * mapped uncached over the address space, and the base this file works from is the
 * virtual one. A mapping that fails leaves g_pci_mcfg_base at 0, which is the state
 * every later unit already knows how to refuse.
 *
 * q35 answers at 0xB0000000 and older firmware at 0xE0000000; the caller passes whichever
 * the MCFG table named, and this function does not guess. */
void pci_init(uint64_t mcfg_base)
{
    if (mcfg_base == 0) {
        g_pci_mcfg_base = 0;
        return;
    }

    if (vmm_map_mmio(PCI_ECAM_VIRT, mcfg_base, PCI_ECAM_SIZE, GEO_FALSE) != GEO_OK) {
        /* one window, one owner: a second init over a live mapping is refused here
         * rather than silently rewiring every later access */
        g_pci_mcfg_base = 0;
        return;
    }

    g_pci_mcfg_base = PCI_ECAM_VIRT;
}

/* F-097's probe, and the only place in this file that writes to an address register.
 *
 * Memory decoding is switched off around the probe because a BAR holding all ones is a
 * function claiming 4 GiB at an address it does not own, which on a real bus is a
 * conflict rather than a read. The command register is read once, the two bits are
 * cleared, and the original word is restored afterwards whatever happened in between.
 *
 * A register that reads back zero implements nothing and is refused; a register whose
 * low bits read as zero after a write of ones taught us the size, and the span is the
 * bits that survived, complemented and incremented. */
geos_status_t pci_bar_read(pci_device_t *device, uint8_t idx, pci_bar_t *out)
{
    if (device == 0 || out == 0 || idx >= PCI_BAR_COUNT) {
        return GEO_E_INVAL;
    }

    GEOS_ASSERT(g_pci_mcfg_base != 0);

    if (g_pci_mcfg_base == 0) {
        return GEO_E_NODEV;
    }

    uint16_t bar_off = (uint16_t)(PCI_BAR0 + idx * 4U);
    uint32_t low = pci_cfg_read32(device->bus, device->dev, device->func, bar_off);

    if ((low & 0xFFFFU) == 0U) {
        /* unimplemented: the register reads as zero, and reporting it as a zero sized
         * BAR would hand a driver a base of 0 that looks usable */
        return GEO_E_INVAL;
    }

    int is_mmio = (low & 0x1U) == 0U;
    int is_64 = is_mmio && ((low & 0x4U) != 0U);

    uint16_t command = pci_cfg_read16(device->bus, device->dev, device->func, PCI_COMMAND);

    pci_cfg_write16(device->bus, device->dev, device->func, PCI_COMMAND,
                    (uint16_t)(command & ~PCI_CMD_MEM));

    uint32_t saved_low = low;
    uint32_t saved_high = 0;
    uint32_t high = 0;

    if (is_64) {
        saved_high = pci_cfg_read32(device->bus, device->dev, device->func, (uint16_t)(bar_off + 4U));
        pci_cfg_write32(device->bus, device->dev, device->func, (uint16_t)(bar_off + 4U),
                        0xFFFFFFFFU);
    }

    pci_cfg_write32(device->bus, device->dev, device->func, bar_off, 0xFFFFFFFFU);

    low = pci_cfg_read32(device->bus, device->dev, device->func, bar_off);

    if (is_64) {
        high = pci_cfg_read32(device->bus, device->dev, device->func, (uint16_t)(bar_off + 4U));
    }

    /* restore before anything else can look: from here on the function is enumerable
     * again whatever the size turned out to be */
    pci_cfg_write32(device->bus, device->dev, device->func, bar_off, saved_low);

    if (is_64) {
        pci_cfg_write32(device->bus, device->dev, device->func, (uint16_t)(bar_off + 4U),
                        saved_high);
    }

    pci_cfg_write16(device->bus, device->dev, device->func, PCI_COMMAND, command);

    /* an I/O register keeps its low two bits as type, a memory register its low four as
     * type and prefetchability; neither takes part in the size. The masked word is a
     * map of the bits the function implements, so the span is its complement plus one.
     *
     * The map is widened before the complement, never after: a 32 bit BAR complemented
     * in 64 bit arithmetic would produce a span of 0xFFFFFFFF00000000 plus its own,
     * which is what a function with high bits set nowhere actually reported the first
     * time this ran. */
    uint32_t low_mask = is_mmio ? (low & ~0xFULL) : (low & ~0x3ULL);

    uint64_t size;

    if (is_64) {
        uint64_t implement = (uint64_t)low_mask | ((uint64_t)high << 32);

        size = ~implement + 1ULL;
    } else {
        /* A 32 bit register encodes a 32 bit span, so the complement has to wrap in 32
         * bits. Widening first and complementing after produces a span with every high
         * bit set -- which is exactly the wrong answer this produced the first time: a
         * 16 MiB BAR reported as 0xFFFFFFFF01000000. */
        uint32_t span = ~low_mask + 1U;

        size = (uint64_t)span;
    }

    device->bar[idx].base = is_mmio ? (uint64_t)(saved_low & ~0xFULL) : (uint64_t)(saved_low & ~0x3ULL);
    device->bar[idx].size = size;
    device->bar[idx].is_mmio = is_mmio ? 1U : 0U;
    device->bar[idx].is_64 = is_64 ? 1U : 0U;
    device->bar[idx].index = idx;

    if (is_64) {
        device->bar[idx].base |= (uint64_t)saved_high << 32;
        if ((uint32_t)(idx + 1U) < PCI_BAR_COUNT) {
            /* the upper half is not a register of its own: a driver that walked the six
             * registers would otherwise see one BAR twice */
            device->bar[idx + 1U].base = 0;
            device->bar[idx + 1U].size = 0;
            device->bar[idx + 1U].is_mmio = 0;
            device->bar[idx + 1U].is_64 = 0;
            device->bar[idx + 1U].index = (uint8_t)(idx + 1U);
        }
    }

    *out = device->bar[idx];

    return GEO_OK;
}

/* F-095.
 *
 * Two nested walks and a third for functions. Function 0 always exists; the rest exist
 * only if the header type says so, and asking on a single function device gets 0xFFFF
 * for a reason that reads like an empty slot -- so the bit is checked rather than the
 * answer. Vendor 0xFFFF is "no function here", vendor 0x0000 is a broken response from
 * something that is there; neither is recorded.
 *
 * The registry is reset first: enumeration is a scan of the machine, not an append, and
 * a second call must produce the same table as the first. */
void pci_enumerate(pci_enum_cb_t cb, void *ctx)
{
    g_pci_count = 0;

    GEOS_ASSERT(g_pci_mcfg_base != 0);

    if (g_pci_mcfg_base == 0) {
        return;
    }

    for (uint32_t bus = 0; bus < 256U; bus++) {
        for (uint32_t dev = 0; dev < 32U; dev++) {
            uint32_t functions = 1U;

            uint32_t id = pci_cfg_read32((uint8_t)bus, (uint8_t)dev, 0, PCI_VENDOR_ID);

            if ((id & 0xFFFFU) == 0xFFFFU || (id & 0xFFFFU) == 0x0000U) {
                continue;
            }

            if ((pci_cfg_read8((uint8_t)bus, (uint8_t)dev, 0, PCI_HEADER_TYPE) &
                 PCI_HEADER_MULTI) != 0U) {
                functions = 8U;
            }

            for (uint32_t func = 0; func < functions; func++) {
                id = pci_cfg_read32((uint8_t)bus, (uint8_t)dev, (uint8_t)func, PCI_VENDOR_ID);

                uint16_t vendor = (uint16_t)(id & 0xFFFFU);

                if (vendor == 0xFFFFU || vendor == 0x0000U) {
                    continue;
                }

                if (g_pci_count >= MAX_PCI_DEVICES) {
                    /* the table is the sheet's 32; a machine with more functions loses
                     * the tail and the count says so */
                    continue;
                }

                pci_device_t *entry = &g_pci_devices[g_pci_count];

                for (uint32_t i = 0; i < sizeof(*entry); i++) {
                    ((volatile uint8_t *)entry)[i] = 0U;
                }

                entry->bus = (uint8_t)bus;
                entry->dev = (uint8_t)dev;
                entry->func = (uint8_t)func;
                entry->vendor = vendor;
                entry->device = (uint16_t)((id >> 16) & 0xFFFFU);

                uint32_t class_word = pci_cfg_read32((uint8_t)bus, (uint8_t)dev, (uint8_t)func,
                                                     PCI_REVISION);

                entry->prog_if = (uint8_t)((class_word >> 8) & 0xFFU);
                entry->subclass = (uint8_t)((class_word >> 16) & 0xFFU);
                entry->class_code = (uint8_t)((class_word >> 24) & 0xFFU);

                entry->irq_line = pci_cfg_read8((uint8_t)bus, (uint8_t)dev, (uint8_t)func,
                                                PCI_IRQ_LINE);

                /* the capability bit lives in the status half of the command word: a
                 * function without it has no list to walk and says so before we try */
                entry->caps = (pci_cfg_read32((uint8_t)bus, (uint8_t)dev, (uint8_t)func,
                                              PCI_COMMAND) & 0x00100000U) != 0U ? 1U : 0U;

                for (uint32_t b = 0; b < PCI_BAR_COUNT; b++) {
                    pci_bar_t probed;

                    if (pci_bar_read(entry, (uint8_t)b, &probed) == GEO_OK) {
                        /* the register was already written back by the probe; the copy
                         * in the entry is what a driver reads */
                        entry->bar[b] = probed;

                        if (probed.is_64) {
                            b++;
                        }
                    }
                }

                g_pci_count++;

                if (cb != 0) {
                    cb(entry, ctx);
                }
            }
        }
    }
}

/* F-096. */
pci_device_t *pci_find_class(uint8_t class_code, uint8_t subclass)
{
    for (uint32_t i = 0; i < g_pci_count; i++) {
        if (g_pci_devices[i].class_code == class_code && g_pci_devices[i].subclass == subclass) {
            return &g_pci_devices[i];
        }
    }

    return 0;
}

/* F-098.
 *
 * Memory and BusMaster together: memory because a function whose registers cannot be
 * reached has no driver, and bus master because a function that cannot read its own
 * work queues has no purpose (ET-06). The read-back is the point of the function --
 * a set bit that did not stick is a machine where the write went nowhere, and that is
 * worth knowing before a driver maps a BAR over nothing. */
geos_status_t pci_enable_device(pci_device_t *device)
{
    if (device == 0) {
        return GEO_E_INVAL;
    }

    GEOS_ASSERT(g_pci_mcfg_base != 0);

    if (g_pci_mcfg_base == 0) {
        return GEO_E_NODEV;
    }

    uint16_t command = pci_cfg_read16(device->bus, device->dev, device->func, PCI_COMMAND);

    command = (uint16_t)(command | PCI_CMD_MEM | PCI_CMD_BUSMASTER);

    pci_cfg_write16(device->bus, device->dev, device->func, PCI_COMMAND, command);

    uint16_t readback = pci_cfg_read16(device->bus, device->dev, device->func, PCI_COMMAND);

    if ((readback & (PCI_CMD_MEM | PCI_CMD_BUSMASTER)) != (PCI_CMD_MEM | PCI_CMD_BUSMASTER)) {
        return GEO_E_NODEV;
    }

    return GEO_OK;
}

/* F-099.
 *
 * The capability list is a chain of 8 bit nodes: id, next, then a body whose layout
 * depends on the id. MSI's body is a control word then the message address, then the
 * data, with the high address half present only if bit 7 of the control word says the
 * function can address above 4 GiB.
 *
 * Delivery mode and trigger mode are cleared rather than written: an MSI is an edge
 * message by definition and a fixed delivery is the only one that does not depend on
 * what the LAPIC did before. The enable bit is set last, after the address and the
 * data are in place, so that the function cannot deliver to a half-written target. */
geos_status_t pci_msi_enable(pci_device_t *device, uint8_t vector)
{
    if (device == 0) {
        return GEO_E_INVAL;
    }

    GEOS_ASSERT(g_pci_mcfg_base != 0);

    if (g_pci_mcfg_base == 0) {
        return GEO_E_NODEV;
    }

    uint8_t ptr = (uint8_t)(pci_cfg_read8(device->bus, device->dev, device->func, PCI_CAP_PTR) &
                            0xFCU);

    uint32_t walked = 0;

    while (ptr != 0U && ptr >= 0x40U && walked < PCI_CAP_WALK_LIMIT) {
        uint8_t id = pci_cfg_read8(device->bus, device->dev, device->func, ptr);

        if (id == PCI_CAP_ID_MSI) {
            break;
        }

        ptr = (uint8_t)(pci_cfg_read8(device->bus, device->dev, device->func,
                                      (uint16_t)(ptr + 1U)) & 0xFCU);
        walked++;
    }

    if (ptr == 0U || ptr < 0x40U || walked >= PCI_CAP_WALK_LIMIT ||
        pci_cfg_read8(device->bus, device->dev, device->func, ptr) != PCI_CAP_ID_MSI) {
        return GEO_E_NODEV;
    }

    uint16_t control = pci_cfg_read16(device->bus, device->dev, device->func,
                                      (uint16_t)(ptr + 2U));

    uint32_t lapic_id = cpu_current()->lapic_id;

    uint64_t address = PCI_MSI_ADDR_BASE | ((uint64_t)lapic_id << PCI_MSI_ADDR_SHIFT);

    pci_cfg_write32(device->bus, device->dev, device->func, (uint16_t)(ptr + 4U),
                    (uint32_t)address);

    uint16_t data_off = (uint16_t)(ptr + 8U);

    if ((control & 0x0080U) != 0U) {
        pci_cfg_write32(device->bus, device->dev, device->func, (uint16_t)(ptr + 8U),
                        (uint32_t)(address >> 32));
        data_off = (uint16_t)(ptr + 12U);
    }

    pci_cfg_write16(device->bus, device->dev, device->func, data_off, (uint16_t)vector);

    uint16_t written = (uint16_t)((control & (uint16_t)~(0x0400U | 0x0800U)) | 0x0001U);

    pci_cfg_write16(device->bus, device->dev, device->func, (uint16_t)(ptr + 2U), written);

    /* three read-backs, because an MSI that looks programmed and delivers nowhere is a
     * device whose interrupts are silently lost: the address proves the target, the data
     * proves the vector, and the enable bit proves the function accepted the rewrite */
    uint32_t address_read = pci_cfg_read32(device->bus, device->dev, device->func,
                                           (uint16_t)(ptr + 4U));

    if (address_read != (uint32_t)address) {
        return GEO_E_IO;
    }

    if (pci_cfg_read16(device->bus, device->dev, device->func, data_off) != (uint16_t)vector) {
        return GEO_E_IO;
    }

    if ((pci_cfg_read16(device->bus, device->dev, device->func, (uint16_t)(ptr + 2U)) & 0x0001U) ==
        0U) {
        return GEO_E_IO;
    }

    return GEO_OK;
}
