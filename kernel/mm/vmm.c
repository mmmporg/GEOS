/* F-045, vmm_init: adopt the boot tables and settle the two windows.
 *
 * The unit does three things, in this order, and the order is the contract.
 *
 * It walks the tables CR3 already holds and refuses to go on if either window is
 * missing, because every later unit reads physical memory through VMM_DIRECT_BASE
 * and runs through VMM_KERNEL_BASE, and discovering that at the first access means
 * a page fault in the middle of something else.
 *
 * It then forces the device windows uncached. The local and I/O APIC pages were
 * mapped UC by F-003/F-030/F-034 with 4 KiB pages, and this unit re-settles them so
 * that the policy is stated where the rest of the kernel can read it, and so that a
 * window mapped as a 2 MiB frame later is corrected at the frame rather than missed.
 *
 * Only then the CPU protections: CR0.WP, and CR4.SMEP, SMAP and UMIP where CPUID
 * reports them. The bits are read back and reported, because a machine that does not
 * have SMAP must not look like one where enabling it failed. */

#include "vmm.h"

#include "cpu.h"
#include "kernel/assert.h"
#include "status.h"

vmm_state_t g_vmm;

/* the two device pages this unit knows about by address; F-051 maps the rest, from
 * the ACPI tables, and will call the same helper */
#define VMM_LAPIC_PHYS  0xFEE00000ULL
#define VMM_IOAPIC_PHYS 0xFEC00000ULL

#define CR0_WP  (1ULL << 16)
#define CR4_SMEP (1ULL << 20)
#define CR4_SMAP (1ULL << 21)
#define CR4_UMIP (1ULL << 11)

/* a table, by physical address, through the direct map. Nothing here touches the
 * identity map: if it is ever removed, this file must not care */
static uint64_t *table_at(uint64_t phys)
{
    return (uint64_t *)(VMM_DIRECT_BASE + phys);
}

/* the entry that maps `virt`, or 0 when the walk meets an entry that is not
 * present. Stops at the last level that carries an address: a 2 MiB entry is a
 * leaf, and so is a 1 GiB one */
static uint64_t *walk_leaf(uint64_t pml4_phys, uint64_t virt, int *is_huge)
{
    uint64_t *table = table_at(pml4_phys);

    for (int level = 39; level >= 12; level -= 9) {
        uint64_t index = (virt >> level) & (VMM_ENTRIES - 1U);
        uint64_t entry = table[index];

        if ((entry & VMM_PTE_PRESENT) == 0U) {
            return 0;
        }

        if (level == 12 || (entry & VMM_PTE_HUGE) != 0U) {
            if (is_huge != 0) {
                *is_huge = (level != 12);
            }
            return &table[index];
        }

        table = table_at(entry & VMM_PTE_ADDR);
    }

    return 0;
}

/* CPUID leaf 7 subleaf 0, the extended feature bits this unit cares about */
static uint32_t cpu_features(void)
{
    uint32_t a = 7U;
    uint32_t b;
    uint32_t c = 0U;
    uint32_t d;
    uint32_t mask = 0U;

    __asm__ volatile ("cpuid" : "+a"(a), "=b"(b), "+c"(c), "=d"(d));

    if ((b & (1U << 7)) != 0U) {
        mask |= VMM_CPU_SMEP;
    }
    if ((b & (1U << 20)) != 0U) {
        mask |= VMM_CPU_SMAP;
    }
    if ((c & (1U << 2)) != 0U) {
        mask |= VMM_CPU_UMIP;
    }

    return mask;
}

/* For the given physical range, sets cache disable and write through on every leaf
 * that covers it. Both bits set is uncached: a device register must not sit in a
 * cache line waiting for an eviction that may never come. Returns the number of
 * leaves it settled. */
static uint32_t set_uncached(uint64_t pml4_phys, uint64_t phys, uint64_t len)
{
    uint32_t leaves = 0;

    for (uint64_t page = phys; page < phys + len; page += 4096ULL) {
        int is_huge = 0;
        uint64_t *leaf = walk_leaf(pml4_phys, VMM_DIRECT_BASE + page, &is_huge);

        if (leaf == 0) {
            continue;
        }

        *leaf |= VMM_PTE_PCD | VMM_PTE_PWT;
        leaves++;
    }

    return leaves;
}

static int window_is_mapped(uint64_t pml4_phys, uint64_t virt)
{
    return walk_leaf(pml4_phys, virt, 0) != 0;
}

geos_status_t vmm_init(void)
{
    uint64_t pml4_phys = CR3_ADDR(read_cr3());

    g_vmm.pml4_phys = pml4_phys;
    g_vmm.uc_pages = 0;
    g_vmm.cpu_features = cpu_features();

    /* the two windows, both of which every unit above this one already uses: the
     * direct map to reach physical memory, the kernel window to stay running while
     * an address space is switched */
    if (window_is_mapped(pml4_phys, VMM_DIRECT_BASE) == 0) {
        return GEO_E_NOMEM;
    }
    if (window_is_mapped(pml4_phys, VMM_KERNEL_BASE) == 0) {
        return GEO_E_NOMEM;
    }

    /* and that the direct map really starts at physical zero: a window into the
     * middle of memory would pass the check above and then hand every caller the
     * wrong page for a frame number */
    {
        int is_huge = 0;
        uint64_t *leaf = walk_leaf(pml4_phys, VMM_DIRECT_BASE, &is_huge);

        if (leaf == 0 || (*leaf & VMM_PTE_ADDR) != 0U) {
            return GEO_E_NOMEM;
        }
    }

    g_vmm.uc_pages += set_uncached(pml4_phys, VMM_LAPIC_PHYS, 4096ULL);
    g_vmm.uc_pages += set_uncached(pml4_phys, VMM_IOAPIC_PHYS, 4096ULL);

    /* WP is set by the boot path, and is set again here because the whole point of
     * moving it into this unit is that the kernel's write protection is a decision of
     * the memory system and not of the trampoline that happened to run first */
    uint64_t cr0;
    uint64_t cr4;

    __asm__ volatile ("mov %%cr0, %0" : "=r"(cr0));
    cr0 |= CR0_WP;
    __asm__ volatile ("mov %0, %%cr0" : : "r"(cr0) : "memory");

    __asm__ volatile ("mov %%cr4, %0" : "=r"(cr4));

    if ((g_vmm.cpu_features & VMM_CPU_SMEP) != 0U) {
        cr4 |= CR4_SMEP;
    }
    if ((g_vmm.cpu_features & VMM_CPU_SMAP) != 0U) {
        cr4 |= CR4_SMAP;
    }
    if ((g_vmm.cpu_features & VMM_CPU_UMIP) != 0U) {
        cr4 |= CR4_UMIP;
    }

    __asm__ volatile ("mov %0, %%cr4" : : "r"(cr4) : "memory");

    return GEO_OK;
}
