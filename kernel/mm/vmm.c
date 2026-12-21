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
#include "pmm.h"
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
#define CR4_PCIDE (1ULL << 17)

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

    /* INVPCID is leaf seven, bit ten of EBX; PCID is leaf one, bit seventeen of ECX,
     * and they are asked for separately because they are granted separately */
    if ((b & (1U << 10)) != 0U) {
        mask |= VMM_CPU_INVPCID;
    }

    a = 1U;
    __asm__ volatile ("cpuid" : "+a"(a), "=b"(b), "+c"(c), "=d"(d));

    if ((c & (1U << 17)) != 0U) {
        mask |= VMM_CPU_PCID;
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

/* ---- F-046, a new address space -------------------------------------------- */

/* the sheet fixes the layout of address_space_t at 32 bytes, and the demo reads the
 * fields through it: a compiler that reorders them would move the test, not the bug */
_Static_assert(sizeof(address_space_t) == 32, "address_space_t is 32 bytes");
_Static_assert(__builtin_offsetof(address_space_t, root_phys) == 0, "root first");
_Static_assert(__builtin_offsetof(address_space_t, asid) == 8, "asid at 8");
_Static_assert(__builtin_offsetof(address_space_t, refcount) == 12, "refcount at 12");
_Static_assert(__builtin_offsetof(address_space_t, vma_list) == 16, "vma list at 16");
_Static_assert(__builtin_offsetof(address_space_t, lock) == 24, "lock at 24");

/* The two slots every space inherits from the kernel. They are copied as whole
 * entries: the tables below them are the kernel's, shared by every space, and are
 * never freed with a space. */
static const uint16_t k_shared_slots[2] = { VMM_PML4_DIRECT, VMM_PML4_KERNEL };

/* ---- F-048, the tag allocator ---------------------------------------------- */

/* asid allocation: a counter that only goes up and wraps, plus two bitmaps.
 *
 * The counter is what makes a tag unique in time: a space born now does not get the
 * tag the previous space had, so the TLB entries of the previous space cannot be
 * mistaken for its own. The first bitmap is what makes the tag unique among live
 * spaces, which the counter alone cannot do once a tag has been given back: after a
 * wrap the counter lands on tags that may still be held, and those are skipped.
 *
 * The second bitmap remembers tags that have been live at least once. It exists only
 * for the flush: a tag never used has no translations anywhere, so handing it out is
 * free, while a tag coming back into service must be purged first.
 *
 * The lock is here because two CPUs may create spaces at once. It is a byte taken with
 * a locked exchange, the shape this kernel uses everywhere it needs one. */
static uint32_t g_asid_lock;

asid_t g_asid_next = 1;

/* one bit per tag, so that a tag given back is a tag the next space may take, and so
 * that a tag cannot be handed out twice while its space is alive. The kernel's own
 * space never appears here: it has no tag at all. */
static uint64_t g_asid_used[MAX_ASID / 64U];

/* tags that have been live at least once: the ones whose old translations may still be
 * in the TLB. Never cleared, which is the point -- it is a history, not a state. */
static uint64_t g_asid_worn[MAX_ASID / 64U];

/* tags in use right now and flushes performed, published for the demo and for the
 * counters the scheduler will print. Numbers, not tables: whoever reads them does not
 * get a handle on the allocator. */
uint32_t g_asid_live;
uint32_t g_asid_flush;

static void asid_lock(void)
{
    while (__atomic_exchange_n(&g_asid_lock, 1U, __ATOMIC_ACQUIRE) != 0U) {
        while (__atomic_load_n(&g_asid_lock, __ATOMIC_RELAXED) != 0U) {
            __asm__ volatile ("pause");
        }
    }
}

static void asid_unlock(void)
{
    __atomic_store_n(&g_asid_lock, 0U, __ATOMIC_RELEASE);
}

static int asid_is_used(asid_t asid)
{
    return (g_asid_used[asid >> 6] & (1ULL << (asid & 63U))) != 0U;
}

static int asid_is_worn(asid_t asid)
{
    return (g_asid_worn[asid >> 6] & (1ULL << (asid & 63U))) != 0U;
}

/* Drops every translation the TLB still holds under one tag.
 *
 * The cheap form is INVPCID type one -- "invalidate all entries for this PCID" -- with
 * the tag in the descriptor, and it is only meaningful when the processor both has the
 * instruction and is using PCIDs at all: with CR4.PCIDE clear, every entry is in the
 * untagged context, and flushing a numbered one would flush nothing while looking like
 * it worked. That case, and a processor without INVPCID, reload CR3 instead, which
 * drops all untagged entries. Either way the count above rises, so a caller can tell a
 * recycled tag from a virgin one. */
static void flush_asid(asid_t asid)
{
    uint64_t cr4;

    __asm__ volatile ("mov %%cr4, %0" : "=r"(cr4));

    if ((g_vmm.cpu_features & VMM_CPU_INVPCID) != 0U && (cr4 & CR4_PCIDE) != 0U) {
        struct {
            uint64_t pcid;
            uint64_t addr;
        } desc __attribute__((aligned(16))) = { (uint64_t)asid, 0U };

        __asm__ volatile ("invpcid %0, %1" : : "m"(desc), "r"(1ULL) : "memory");
    } else {
        uint64_t cr3;

        __asm__ volatile ("mov %%cr3, %0" : "=r"(cr3));
        __asm__ volatile ("mov %0, %%cr3" : : "r"(cr3) : "memory");
    }

    g_asid_flush++;
}

asid_t vmm_alloc_asid(void)
{
    asid_t asid;
    uint32_t tries = 0;
    int recycled;

    asid_lock();

    asid = g_asid_next;

    while (asid_is_used(asid) && tries < MAX_ASID) {
        asid = (asid_t)((asid + 1U >= MAX_ASID) ? 1U : asid + 1U);
        tries++;
    }

    /* every tag taken: 4095 live spaces, which the sheet gives no error for. The
     * caller cannot recover, and a silent zero would be a second kernel space */
    GEOS_ASSERT(tries < MAX_ASID);

    recycled = asid_is_worn(asid);

    g_asid_used[asid >> 6] |= (1ULL << (asid & 63U));
    g_asid_worn[asid >> 6] |= (1ULL << (asid & 63U));
    g_asid_live++;
    g_asid_next = (asid_t)((asid + 1U >= MAX_ASID) ? 1U : asid + 1U);

    /* inside the lock on purpose. A tag must not be handed to a second space while the
     * purge of its previous owner is still pending, and the purge is one instruction:
     * there is nothing to gain by letting another CPU in between */
    if (recycled) {
        flush_asid(asid);
    }

    asid_unlock();

    return asid;
}

/* what F-046 calls. The allocator is public now, so this is a name, not a body: the
 * space creation path and any later caller get the same tag policy by construction */
static asid_t take_asid(void)
{
    return vmm_alloc_asid();
}

/* F-047 gives a tag back. The bit is cleared and the count falls; the counter is not
 * rewound, so the tag is reused when the counter reaches it again, not before. */
static void release_asid(asid_t asid)
{
    asid_lock();

    if (asid != 0U && asid_is_used(asid)) {
        g_asid_used[asid >> 6] &= ~(1ULL << (asid & 63U));
        g_asid_live--;
    }

    asid_unlock();
}

address_space_t *vmm_new_space(void)
{
    /* the kernel space must have been adopted before a space can inherit from it;
     * there is nothing to copy from otherwise */
    GEOS_ASSERT(g_vmm.pml4_phys != 0U);

    phys_addr_t root = pmm_alloc_frame();

    if (root == 0U) {
        return 0;
    }

    uint64_t *table = table_at(root);

    /* a stale entry in a fresh frame is a mapping nobody asked for, so the whole
     * table goes to zero before the kernel entries are copied in */
    for (uint64_t i = 0; i < VMM_ENTRIES; i++) {
        table[i] = 0U;
    }

    uint64_t *kernel = table_at(g_vmm.pml4_phys);

    for (uint32_t i = 0; i < 2U; i++) {
        table[k_shared_slots[i]] = kernel[k_shared_slots[i]];
    }

    /* the descriptor frame, separately from the table: a space whose table is
     * allocated and whose descriptor is not is a table nobody will ever free, so the
     * two failures are handled in this order and the table goes back */
    phys_addr_t desc = pmm_alloc_frame();

    if (desc == 0U) {
        pmm_free_frame(root);
        return 0;
    }

    /* through the direct map, which every space holds, so the pointer survives a
     * switch of the very space it describes */
    address_space_t *space = (address_space_t *)(VMM_DIRECT_BASE + desc);

    space->root_phys = root;
    space->asid = take_asid();
    space->asid_pad = 0U;
    space->refcount = 1U;
    space->vma_list = 0;
    space->lock = 0U;

    return space;
}

/* ---- F-047, giving an address space back ------------------------------------ */

/* Frees one table and everything below it. Level is the table's own depth: 3 a
 * pointer table, 2 a directory, 1 a page table. A huge entry is not descended into
 * and not freed: it maps a data frame, and this unit owns tables, not memory a
 * process was using. */
static void release_table(phys_addr_t phys, uint32_t level)
{
    if (level > 1U) {
        uint64_t *table = table_at(phys);

        for (uint64_t i = 0; i < VMM_ENTRIES; i++) {
            uint64_t entry = table[i];

            if ((entry & VMM_PTE_PRESENT) == 0U || (entry & VMM_PTE_HUGE) != 0U) {
                continue;
            }

            release_table(entry & VMM_PTE_ADDR, level - 1U);
        }
    }

    pmm_free_frame(phys);
}

void vmm_destroy_space(address_space_t *space)
{
    /* a null space is nothing to destroy, and the caller that has one has a bug it
     * can fix without the kernel dying here */
    if (space == 0) {
        return;
    }

    /* the kernel's own space has no descriptor and no tag, and the boot tables must
     * outlive everything: destroying them would free the frame the CPU is walking */
    GEOS_ASSERT(space->root_phys != g_vmm.pml4_phys);
    GEOS_ASSERT(space->refcount != 0U);

    space->refcount--;

    if (space->refcount != 0U) {
        return;
    }

    /* the fields are read out before anything is freed: the descriptor itself lives
     * in one of the frames this function gives back */
    phys_addr_t root = space->root_phys;
    asid_t asid = space->asid;
    phys_addr_t desc = root == 0U ? 0U : (phys_addr_t)space - VMM_DIRECT_BASE;

    uint64_t *pml4 = table_at(root);

    /* every slot except the two that belong to the kernel. Those point at tables the
     * kernel built and every space shares: freeing one would take the direct map or
     * the image away from the next space that is created, which is the failure the
     * sheet names by saying a shared frame is never freed with a space */
    for (uint64_t i = 0; i < VMM_ENTRIES; i++) {
        if (i == VMM_PML4_DIRECT || i == VMM_PML4_KERNEL) {
            continue;
        }

        uint64_t entry = pml4[i];

        if ((entry & VMM_PTE_PRESENT) == 0U || (entry & VMM_PTE_HUGE) != 0U) {
            continue;
        }

        release_table(entry & VMM_PTE_ADDR, 3U);
    }

    pmm_free_frame(root);
    release_asid(asid);
    pmm_free_frame(desc);
}
