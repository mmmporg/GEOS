/* F-045, vmm_init: adopt the boot tables and settle the two windows.
 *
 * The unit does three things, in this order, and the order is the contract.
 *
 * It walks the tables CR3 already holds and refuses to go on if either window is
 * missing, because every later unit reads physical memory through DIRECT_MAP_BASE
 * and runs through KERNEL_BASE, and discovering that at the first access means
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

uint32_t g_mmio_pages;

/* the kernel's own space, sheet section 7. Not a process: the boot path handed this
 * kernel the tables it runs on and nothing described them until here. Published so a
 * caller can name the kernel's space instead of comparing roots, and refused by
 * is_own_space like any other space a caller may not map into. Its tag is zero, the
 * one the allocator never hands out. */
static address_space_t g_kernel_desc;
address_space_t *g_kernel_space;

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
static uint64_t *phys_to_virt(uint64_t phys)
{
    return (uint64_t *)(DIRECT_MAP_BASE + phys);
}

/* the entry that maps `virt`, or 0 when the walk meets an entry that is not
 * present. Stops at the last level that carries an address: a 2 MiB entry is a
 * leaf, and so is a 1 GiB one */
static uint64_t *walk_leaf(uint64_t pml4_phys, uint64_t virt, int *is_huge)
{
    uint64_t *table = phys_to_virt(pml4_phys);

    for (int level = 39; level >= 12; level -= 9) {
        uint64_t index = (virt >> level) & (PML4E_COUNT - 1U);
        uint64_t entry = table[index];

        if ((entry & PG_PRESENT) == 0U) {
            return 0;
        }

        if (level == 12 || (entry & PG_HUGE) != 0U) {
            if (is_huge != 0) {
                *is_huge = (level != 12);
            }
            return &table[index];
        }

        table = phys_to_virt(entry & PG_ADDR_MASK);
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
        uint64_t *leaf = walk_leaf(pml4_phys, DIRECT_MAP_BASE + page, &is_huge);

        if (leaf == 0) {
            continue;
        }

        *leaf |= PG_PCD | PG_PWT;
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
    if (window_is_mapped(pml4_phys, DIRECT_MAP_BASE) == 0) {
        return GEO_E_NOMEM;
    }
    if (window_is_mapped(pml4_phys, KERNEL_BASE) == 0) {
        return GEO_E_NOMEM;
    }

    /* and that the direct map really starts at physical zero: a window into the
     * middle of memory would pass the check above and then hand every caller the
     * wrong page for a frame number */
    {
        int is_huge = 0;
        uint64_t *leaf = walk_leaf(pml4_phys, DIRECT_MAP_BASE, &is_huge);

        if (leaf == 0 || (*leaf & PG_ADDR_MASK) != 0U) {
            return GEO_E_NOMEM;
        }
    }

    g_kernel_desc.root_phys = pml4_phys;
    g_kernel_desc.asid = 0U;
    g_kernel_desc.asid_pad = 0U;
    g_kernel_desc.refcount = 1U;
    g_kernel_desc.vma_list = 0;
    g_kernel_desc.lock = 0U;
    g_kernel_space = &g_kernel_desc;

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
_Static_assert(HUGE_2M == (1ULL << 21), "2 MiB leaf is the directory level");
_Static_assert(HUGE_1G == (1ULL << 30), "1 GiB leaf is the pointer table level");
_Static_assert(sizeof(address_space_t) == 32, "address_space_t is 32 bytes");
_Static_assert(__builtin_offsetof(address_space_t, root_phys) == 0, "root first");
_Static_assert(__builtin_offsetof(address_space_t, asid) == 8, "asid at 8");
_Static_assert(__builtin_offsetof(address_space_t, refcount) == 12, "refcount at 12");
_Static_assert(__builtin_offsetof(address_space_t, vma_list) == 16, "vma list at 16");
_Static_assert(__builtin_offsetof(address_space_t, lock) == 24, "lock at 24");

/* The kernel half, inherited whole. Originally two slots -- the direct map and the
 * image -- and that was wrong for a reason F-088 found: a driver's MMIO window is
 * mapped in a slot of its own (NVME_BAR_VIRT, and one for each device after it), so a
 * process space that inherited only two slots could reach the kernel stack and the
 * direct map but not a doorbell. The first read issued from a user space faulted on
 * the bell rather than on anything to do with the read.
 *
 * So every entry from VMM_PML4_DIRECT up is copied, as whole entries: the tables below
 * them are the kernel's, one set shared by every space, and never freed with a space.
 * The leaves stay supervisor only, so a process reaches none of it -- what the copy
 * buys is that the kernel reaches all of it whichever space is loaded.
 *
 * This is the invariant a macrokernel wants: the kernel half is the same in every
 * space, and a mapping added to it later appears everywhere without a second copy. */
static const uint16_t k_shared_first = VMM_PML4_DIRECT;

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

asid_t g_next_asid = 1;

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

    asid = g_next_asid;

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
    g_next_asid = (asid_t)((asid + 1U >= MAX_ASID) ? 1U : asid + 1U);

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

/* defined with F-049 below, used by the destroy path above it */
static void vma_release_all(address_space_t *space);

address_space_t *vmm_new_space(void)
{
    /* the kernel space must have been adopted before a space can inherit from it;
     * there is nothing to copy from otherwise */
    GEOS_ASSERT(g_vmm.pml4_phys != 0U);

    phys_addr_t root = pmm_alloc_frame();

    if (root == 0U) {
        return 0;
    }

    uint64_t *table = phys_to_virt(root);

    /* a stale entry in a fresh frame is a mapping nobody asked for, so the whole
     * table goes to zero before the kernel entries are copied in */
    for (uint64_t i = 0; i < PML4E_COUNT; i++) {
        table[i] = 0U;
    }

    uint64_t *kernel = phys_to_virt(g_vmm.pml4_phys);

    for (uint32_t i = k_shared_first; i < PML4E_COUNT; i++) {
        table[i] = kernel[i];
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
    address_space_t *space = (address_space_t *)(DIRECT_MAP_BASE + desc);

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
        uint64_t *table = phys_to_virt(phys);

        for (uint64_t i = 0; i < PML4E_COUNT; i++) {
            uint64_t entry = table[i];

            if ((entry & PG_PRESENT) == 0U || (entry & PG_HUGE) != 0U) {
                continue;
            }

            release_table(entry & PG_ADDR_MASK, level - 1U);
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
    phys_addr_t desc = root == 0U ? 0U : (phys_addr_t)space - DIRECT_MAP_BASE;

    uint64_t *pml4 = phys_to_virt(root);

    /* every slot except the two that belong to the kernel. Those point at tables the
     * kernel built and every space shares: freeing one would take the direct map or
     * the image away from the next space that is created, which is the failure the
     * sheet names by saying a shared frame is never freed with a space */
    for (uint64_t i = 0; i < PML4E_COUNT; i++) {
        if (i == VMM_PML4_DIRECT || i == VMM_PML4_KERNEL) {
            continue;
        }

        uint64_t entry = pml4[i];

        if ((entry & PG_PRESENT) == 0U || (entry & PG_HUGE) != 0U) {
            continue;
        }

        release_table(entry & PG_ADDR_MASK, 3U);
    }

    vma_release_all(space);

    pmm_free_frame(root);
    release_asid(asid);
    pmm_free_frame(desc);
}

/* ---- F-049, mapping one page ------------------------------------------------ */

/* the sheet fixes vma_t at 40 bytes and this file is where that is checked */
_Static_assert(sizeof(map_request_t) == 32, "map_request_t is 32 bytes");
_Static_assert(__builtin_offsetof(map_request_t, virt) == 0, "virt first");
_Static_assert(__builtin_offsetof(map_request_t, phys) == 8, "phys at 8");
_Static_assert(__builtin_offsetof(map_request_t, pages) == 16, "pages at 16");
_Static_assert(__builtin_offsetof(map_request_t, flags) == 20, "flags at 20");
_Static_assert(sizeof(vma_t) == 40, "vma_t is 40 bytes");
_Static_assert(__builtin_offsetof(vma_t, start) == 0, "start first");
_Static_assert(__builtin_offsetof(vma_t, end) == 8, "end at 8");
_Static_assert(__builtin_offsetof(vma_t, flags) == 16, "flags at 16");
_Static_assert(__builtin_offsetof(vma_t, next) == 24, "next at 24");

/* The list has no heap to grow in yet (F-058), so the nodes are a fixed pool with a
 * bit map of what is taken. Sixty four regions is more than a process needs before
 * the heap exists, and a range mapped page by page costs one node, not one per page,
 * because neighbours with the same rights merge. */
static vma_t g_vma_pool[VMM_VMA_POOL];
static uint64_t g_vma_taken;

uint32_t g_vma_live;

static vma_t *vma_alloc(void)
{
    for (uint32_t i = 0U; i < VMM_VMA_POOL; i++) {
        uint64_t bit = 1ULL << (i & 63U);

        if ((g_vma_taken & bit) != 0U) {
            continue;
        }

        g_vma_taken |= bit;
        g_vma_live++;

        vma_t *node = &g_vma_pool[i];
        node->start = 0U;
        node->end = 0U;
        node->flags = 0U;
        node->pad = 0U;
        node->next = 0;
        node->reserved = 0U;

        return node;
    }

    return 0;
}

static void vma_release(vma_t *node)
{
    if (node == 0) {
        return;
    }

    uint32_t index = (uint32_t)(node - &g_vma_pool[0]);

    if (index < VMM_VMA_POOL && (g_vma_taken & (1ULL << (index & 63U))) != 0U) {
        g_vma_taken &= ~(1ULL << (index & 63U));
        g_vma_live--;
    }
}

/* the kernel's own space is not a process's: it is the one CR3 starts with and the
 * one every other space copies its two slots from */
static geo_bool_t is_own_space(address_space_t *space)
{
    return (space == 0 || space == g_kernel_space || space->root_phys == 0U ||
            space->root_phys == g_vmm.pml4_phys)
               ? GEO_TRUE
               : GEO_FALSE;
}

/* A virtual address is canonical when bits 63:48 are copies of bit 47. Shifting the
 * sign out and back is the cheapest way to say that, and it is the check the CPU
 * itself makes before it faults: doing it here means the caller gets a status, not a
 * #GP in the middle of a mapping. */
static geo_bool_t is_canonical(virt_addr_t virt)
{
    int64_t sign_extended = (int64_t)(virt << 16) >> 16;

    return (sign_extended == (int64_t)virt) ? GEO_TRUE : GEO_FALSE;
}

page_entry_t vmm_flags_to_entry(page_flags_t flags)
{
    /* a page nobody may read is not a page, and write without read is the one
     * combination the sheet names as refused */
    if ((flags & VMM_READ) == 0U) {
        return 0U;
    }

    page_entry_t entry = PG_PRESENT;

    if ((flags & VMM_WRITE) != 0U) {
        entry |= PG_RW;
    }
    if ((flags & VMM_USER) != 0U) {
        entry |= PG_USER;
    }
    if ((flags & VMM_GLOBAL) != 0U) {
        entry |= PG_GLOBAL;
    }

    /* NX is the default: a page is executable only when the caller says so, so that
     * a data page cannot be turned into code by a bug elsewhere */
    if ((flags & VMM_EXEC) == 0U) {
        entry |= PG_NX;
    }

    return entry;
}

/* Sheet section 4. The inverse of vmm_flags_to_entry, for F-053 and for anyone
 * reading a leaf back: what this entry allows, in the vocabulary the callers use. */
page_flags_t entry_to_flags(page_entry_t entry)
{
    if ((entry & PG_PRESENT) == 0U) {
        return 0U;
    }

    page_flags_t flags = VMM_READ;

    if ((entry & PG_RW) != 0U) {
        flags |= VMM_WRITE;
    }
    if ((entry & PG_USER) != 0U) {
        flags |= VMM_USER;
    }
    if ((entry & PG_GLOBAL) != 0U) {
        flags |= VMM_GLOBAL;
    }
    if ((entry & PG_NX) == 0U) {
        flags |= VMM_EXEC;
    }

    return flags;
}

/* Fails when [start, end) touches a region that already exists. Touching means
 * overlapping, not adjoining: a neighbour with the same rights is what a range
 * mapping produces, and that merges instead of failing. */
static geos_status_t vma_probe(address_space_t *space, virt_addr_t start, virt_addr_t end)
{
    vma_t *node = space->vma_list;

    while (node != 0 && node->start < end) {
        if (node->end > start) {
            return GEO_E_INVAL;
        }
        node = node->next;
    }

    return GEO_OK;
}

/* Inserts [start, end) with `flags`, reusing `node` when a node is needed at all.
 * The node is handed in by the caller so that the failure to get one happens before
 * any table is touched. */
static void vma_insert(address_space_t *space, vma_t *node, virt_addr_t start,
                       virt_addr_t end, page_flags_t flags)
{
    vma_t *prev = 0;
    vma_t *next = space->vma_list;

    while (next != 0 && next->start < end) {
        prev = next;
        next = next->next;
    }

    if (prev != 0 && prev->end == start && prev->flags == flags) {
        prev->end = end;

        if (next != 0 && next->start == end && next->flags == flags) {
            prev->end = next->end;
            prev->next = next->next;
            vma_release(next);
        }

        vma_release(node);
        return;
    }

    if (next != 0 && next->start == end && next->flags == flags) {
        next->start = start;
        vma_release(node);
        return;
    }

    node->start = start;
    node->end = end;
    node->flags = flags;
    node->pad = 0U;
    node->reserved = 0U;
    node->next = next;

    if (prev == 0) {
        space->vma_list = node;
    } else {
        prev->next = node;
    }
}

/* Cuts [start, end) out of the region list. `spare` is the node a run that sits
 * inside one region needs for the right half, taken before any entry was cleared so
 * that a full pool cannot leave the tables and the list disagreeing. */
static void vma_trim(address_space_t *space, virt_addr_t start, virt_addr_t end, vma_t *spare)
{
    vma_t *prev = 0;
    vma_t *node = space->vma_list;

    while (node != 0 && node->start < end) {
        vma_t *next = node->next;

        if (node->end <= start) {
            prev = node;
            node = next;
            continue;
        }

        if (node->start >= start && node->end <= end) {
            /* the whole region goes */
            if (prev == 0) {
                space->vma_list = next;
            } else {
                prev->next = next;
            }
            vma_release(node);
        } else if (node->start < start && node->end > end) {
            /* the run sits inside one region: it keeps the left, spare takes the right */
            spare->start = end;
            spare->end = node->end;
            spare->flags = node->flags;
            spare->pad = 0U;
            spare->reserved = 0U;
            spare->next = next;

            node->end = start;
            node->next = spare;
            prev = spare;
        } else if (node->start < start) {
            node->end = start;
            prev = node;
        } else {
            node->start = end;
            prev = node;
        }

        node = next;
    }
}

geos_status_t vmm_map(address_space_t *space, virt_addr_t virt, phys_addr_t phys,
                      page_flags_t flags)
{
    if (is_own_space(space) != GEO_FALSE) {
        return GEO_E_INVAL;
    }

    if ((virt & (PAGE_SIZE - 1ULL)) != 0U || (phys & (PAGE_SIZE - 1ULL)) != 0U) {
        return GEO_E_INVAL;
    }

    if (is_canonical(virt) == GEO_FALSE) {
        return GEO_E_INVAL;
    }

    /* the kernel half is not a process's to map: the direct map and the image are
     * shared through the two slots every space copies, not through this call */
    if (virt > USER_ADDR_MAX) {
        return GEO_E_INVAL;
    }

    /* F-050 owns the large pages; a level byte arriving here is a caller bug */
    if ((flags & VMM_HUGE) != 0U) {
        return GEO_E_INVAL;
    }

    page_entry_t leaf = vmm_flags_to_entry(flags);

    if (leaf == 0U) {
        return GEO_E_INVAL;
    }

    geos_status_t status = vma_probe(space, virt, virt + PAGE_SIZE);

    if (status != GEO_OK) {
        return status;
    }

    /* the node is taken before the walk so that a full pool cannot leave a page
     * mapped and unrecorded; vma_insert gives it back when the range merges */
    vma_t *node = vma_alloc();

    if (node == 0) {
        return GEO_E_NOMEM;
    }

    /* every level above the leaf must allow what the leaf allows: a user page behind
     * a supervisor pointer table is unreachable, and the failure would look like a
     * protection fault with nothing wrong in the leaf */
    page_entry_t link = PG_PRESENT | PG_RW;

    if ((leaf & PG_USER) != 0U) {
        link |= PG_USER;
    }

    uint64_t *table = phys_to_virt(space->root_phys);

    for (int level = 39; level > 12; level -= 9) {
        uint64_t index = (virt >> level) & (PML4E_COUNT - 1ULL);
        page_entry_t entry = table[index];

        if ((entry & PG_PRESENT) == 0U) {
            phys_addr_t frame = pmm_alloc_frame();

            if (frame == 0U) {
                vma_release(node);
                return GEO_E_NOMEM;
            }

            uint64_t *fresh = phys_to_virt(frame);

            for (uint64_t i = 0U; i < PML4E_COUNT; i++) {
                fresh[i] = 0U;
            }

            table[index] = (page_entry_t)frame | link;
            table = fresh;
        } else {
            /* a large page in the path is a mapping this call did not make and must
             * not silently replace */
            if ((entry & PG_HUGE) != 0U) {
                vma_release(node);
                return GEO_E_INVAL;
            }

            table = phys_to_virt(entry & PG_ADDR_MASK);
        }
    }

    table[(virt >> 12) & (PML4E_COUNT - 1ULL)] = (page_entry_t)phys | leaf;

    vma_insert(space, node, virt, virt + PAGE_SIZE, flags);

    return GEO_OK;
}

geos_status_t vmm_map_huge(address_space_t *space, virt_addr_t virt, phys_addr_t phys,
                           page_flags_t flags, uint8_t level)
{
    /* the two levels that carry an address in the upper half of a walk, sheet ET-08.
     * A 4 KiB mapping is vmm_map's, and a level byte it does not know is a caller bug
     * rather than a request to round */
    if (level != 2U && level != 3U) {
        return GEO_E_INVAL;
    }

    uint64_t shift = (level == 3U) ? 30U : 21U;
    uint64_t size = (level == 3U) ? HUGE_1G : HUGE_2M;
    uint64_t mask = size - 1ULL;

    if (is_own_space(space) != GEO_FALSE) {
        return GEO_E_INVAL;
    }

    /* both sides, because the entry stores the physical address with its low bits
     * gone: an unaligned physical frame would be mapped at the rounded address and
     * nothing downstream would notice */
    if ((virt & mask) != 0U || (phys & mask) != 0U) {
        return GEO_E_INVAL;
    }

    if (is_canonical(virt) == GEO_FALSE) {
        return GEO_E_INVAL;
    }

    if (virt > USER_ADDR_MAX) {
        return GEO_E_INVAL;
    }

    /* v1 keeps the large pages for the kernel's own mappings. A user page of 2 MiB
     * would have to answer what happens when F-053 unmaps half of it, and the answer
     * is a table split this unit does not have. */
    if ((flags & VMM_USER) != 0U) {
        return GEO_E_INVAL;
    }

    page_entry_t leaf = vmm_flags_to_entry(flags);

    if (leaf == 0U) {
        return GEO_E_INVAL;
    }

    leaf |= PG_HUGE;

    geos_status_t status = vma_probe(space, virt, virt + size);

    if (status != GEO_OK) {
        return status;
    }

    vma_t *node = vma_alloc();

    if (node == 0) {
        return GEO_E_NOMEM;
    }

    /* no user bit is possible on the pointer tables here: the request was refused
     * above when it asked for one */
    page_entry_t link = PG_PRESENT | PG_RW;

    uint64_t *table = phys_to_virt(space->root_phys);

    /* the walk stops one level above the leaf, so the last table entered is the one
     * the huge entry belongs to: a 1 GiB page hangs off the pointer table at 30, a
     * 2 MiB page off the directory at 21 */
    for (int at = 39; at > (int)shift; at -= 9) {
        uint64_t index = (virt >> at) & (PML4E_COUNT - 1ULL);
        page_entry_t entry = table[index];

        if ((entry & PG_PRESENT) == 0U) {
            phys_addr_t frame = pmm_alloc_frame();

            if (frame == 0U) {
                vma_release(node);
                return GEO_E_NOMEM;
            }

            uint64_t *fresh = phys_to_virt(frame);

            for (uint64_t i = 0U; i < PML4E_COUNT; i++) {
                fresh[i] = 0U;
            }

            table[index] = (page_entry_t)frame | link;
            table = fresh;
        } else {
            /* a large page in the path covers more than the request does, so it cannot
             * be replaced by a table without losing what it maps */
            if ((entry & PG_HUGE) != 0U) {
                vma_release(node);
                return GEO_E_INVAL;
            }

            table = phys_to_virt(entry & PG_ADDR_MASK);
        }
    }

    uint64_t slot = (virt >> shift) & (PML4E_COUNT - 1ULL);

    /* a leaf already there would be a mapping the region list does not know about,
     * which nothing in this kernel writes today and nothing may overwrite either */
    if ((table[slot] & PG_PRESENT) != 0U) {
        vma_release(node);
        return GEO_E_INVAL;
    }

    table[slot] = (page_entry_t)phys | leaf;

    vma_insert(space, node, virt, virt + size, flags);

    return GEO_OK;
}

/* ---- F-052, a run of pages ------------------------------------------------ */

geos_status_t vmm_map_range(address_space_t *space, const map_request_t *req)
{
    if (req == 0) {
        return GEO_E_INVAL;
    }

    /* the sheet refuses an empty request, and it is right to: a loop over zero pages
     * that returns GEO_OK hides the caller that never set the length */
    if (req->pages == 0U) {
        return GEO_E_INVAL;
    }

    /* the hint is for this function alone. F-049 refuses it outright, because a level
     * byte arriving on the 4 KiB path would mean two calls claiming the same leaf */
    page_flags_t flags = req->flags & ~(page_flags_t)VMM_HUGE;
    geo_bool_t huge_ok = ((req->flags & VMM_HUGE) != 0U && (req->flags & VMM_USER) == 0U)
                             ? GEO_TRUE
                             : GEO_FALSE;
    uint64_t per_leaf = HUGE_2M / PAGE_SIZE;

    virt_addr_t virt = req->virt;
    phys_addr_t phys = req->phys;
    uint64_t left = req->pages;

    while (left > 0U) {
        /* 2 MiB at a time when both sides sit on that boundary and a whole leaf is
         * left: a huge page for all but the last page of a run would be a range whose
         * tail the caller cannot reason about */
        if (huge_ok != GEO_FALSE && left >= per_leaf &&
            ((virt | phys) & (HUGE_2M - 1ULL)) == 0U) {
            geos_status_t status = vmm_map_huge(space, virt, phys, flags, 2U);

            if (status != GEO_OK) {
                return status;
            }

            virt += HUGE_2M;
            phys += HUGE_2M;
            left -= per_leaf;
            continue;
        }

        geos_status_t status = vmm_map(space, virt, phys, flags);

        if (status != GEO_OK) {
            return status;
        }

        virt += PAGE_SIZE;
        phys += PAGE_SIZE;
        left--;
    }

    return GEO_OK;
}

/* ---- F-053, unmapping a run ----------------------------------------------- */

geos_status_t vmm_unmap(address_space_t *space, virt_addr_t virt, uint64_t pages)
{
    if (is_own_space(space) != GEO_FALSE) {
        return GEO_E_INVAL;
    }

    if (pages == 0U) {
        return GEO_E_INVAL;
    }

    if ((virt & (PAGE_SIZE - 1ULL)) != 0U) {
        return GEO_E_INVAL;
    }

    if (is_canonical(virt) == GEO_FALSE) {
        return GEO_E_INVAL;
    }

    /* the kernel half holds the direct map and the image; no caller unmaps those */
    if (virt > USER_ADDR_MAX) {
        return GEO_E_INVAL;
    }

    uint64_t len = pages * PAGE_SIZE;

    if (virt + len < virt || (virt + len - 1ULL) > USER_ADDR_MAX) {
        return GEO_E_INVAL;
    }

    /* pass one: every page has to be there, and none may sit under a large leaf */
    for (uint64_t p = 0U; p < pages; p++) {
        int is_huge = 0;
        uint64_t *leaf = walk_leaf(space->root_phys, virt + p * PAGE_SIZE, &is_huge);

        if (leaf == 0 || (*leaf & PG_PRESENT) == 0U) {
            return GEO_E_FAULT;
        }

        if (is_huge != 0) {
            return GEO_E_INVAL;
        }
    }

    /* and a run that starts and ends inside one region needs a node for the right
     * half, taken here so that the tables are not cleared before the pool says no */
    vma_t *spare = 0;

    for (vma_t *node = space->vma_list; node != 0; node = node->next) {
        if (node->start < virt && node->end > virt + len) {
            spare = vma_alloc();

            if (spare == 0) {
                return GEO_E_NOMEM;
            }
            break;
        }
    }

    /* pass two: the entries. The tables stay with the space even when they end up
     * empty: a later mapping reuses them and F-047 collects them */
    geo_bool_t active = (space->root_phys == CR3_ADDR(read_cr3())) ? GEO_TRUE : GEO_FALSE;

    for (uint64_t p = 0U; p < pages; p++) {
        virt_addr_t at = virt + p * PAGE_SIZE;
        int is_huge = 0;
        uint64_t *leaf = walk_leaf(space->root_phys, at, &is_huge);

        *leaf = 0U;

        /* only the space in CR3 has translations to drop. Another space's entries are
         * read fresh the first time its tables are the ones in use */
        if (active != GEO_FALSE) {
            __asm__ volatile ("invlpg (%0)" : : "r"(at) : "memory");
        }
    }

    vma_trim(space, virt, virt + len, spare);

    return GEO_OK;
}

/* ---- F-054, loading a space ------------------------------------------------ */

/* PCIDE is the one CR4 bit this unit owns, and the order below is not cosmetic: bits
 * 11:0 of CR3 are reserved while PCIDE is clear, so a tag written before the bit is set
 * is a #GP on the mov itself rather than a translation nobody uses. Setting the bit is
 * done once and never undone -- a space loaded without its tag would be a second
 * untagged context sharing translations with the kernel's own, which is the one thing
 * the tag exists to prevent.
 *
 * The current CR3 is stripped of its tag first. The boot path leaves zero there, and
 * this function has not written anything yet the first time it runs, but the strip is a
 * register read and a conditional write, and a CPU that took an exception out of this
 * path over an assumption is not a bug worth the two instructions it saves. */
static geo_bool_t pcid_in_use(void)
{
    uint64_t cr4;

    __asm__ volatile ("mov %%cr4, %0" : "=r"(cr4));

    if ((cr4 & CR4_PCIDE) != 0U) {
        return GEO_TRUE;
    }

    if ((g_vmm.cpu_features & VMM_CPU_PCID) == 0U) {
        return GEO_FALSE;
    }

    uint64_t cr3 = read_cr3();

    if ((cr3 & CR3_PCID_MASK) != 0U) {
        write_cr3(cr3 & CR3_ADDR_MASK);
    }

    cr4 |= CR4_PCIDE;
    __asm__ volatile ("mov %0, %%cr4" : : "r"(cr4) : "memory");

    return GEO_TRUE;
}

void vmm_switch(address_space_t *space)
{
    GEOS_ASSERT(space != 0);

    geo_bool_t pcid = pcid_in_use();
    uint64_t want = space->root_phys & CR3_ADDR_MASK;

    if (pcid != GEO_FALSE) {
        want |= (uint64_t)space->asid;
    }

    uint64_t have = read_cr3();

    /* A write is a serialising instruction, and with tags in service it is also a
     * decision about which translations stay. Asking for the space that is already
     * loaded is therefore nothing to do, twice over: the tag comparison covers the
     * address, and the untagged case masks off bits a #GP would object to. */
    uint64_t now = (pcid != GEO_FALSE) ? have : (have & CR3_ADDR_MASK);

    if (now == want) {
        return;
    }

    /* The space being left, when it is a tagged one and not this same space: its
     * entries have to go, because its tables may be changed while it is away and F-053
     * only invalidates the space that is loaded. That is the price of the tag, and the
     * invariant it buys is what makes the rest of the file's rule true -- no
     * translations exist under a tag that is not in CR3.
     *
     * Tag zero is left alone. It is the kernel's, it is the one context every switch
     * returns to, and keeping its entries is exactly what the kernel window and the
     * direct map need in order not to be rebuilt on every switch. */
    if (pcid != GEO_FALSE) {
        asid_t leaving = (asid_t)(have & CR3_PCID_MASK);

        if ((have & CR3_ADDR_MASK) != 0U && leaving != 0U && leaving != space->asid) {
            flush_tlb(leaving);
        }
    }

    write_cr3(want);
}

/* ---- F-055, dropping the translations of a run ----------------------------- */

/* Above this many pages the per page form stops being the cheap one and one purge of the
 * whole tag wins. The sheet names no such limit, because it is a property of the machine
 * rather than of the interface: an INVPG is a handful of cycles and an INVPCID that
 * empties a context is one instruction plus the walk of whatever it hits, so the crossing
 * sits in the tens -- 32 pages is 128 KiB of mappings rebuilt, which is a bound a frame
 * cannot notice. */
#define VMM_INVLPG_LIMIT 32U

void vmm_invalidate(virt_addr_t virt, uint64_t pages)
{
    if (pages == 0U) {
        return;
    }

    /* the caller's first byte is inside the page that gets dropped, and so is the last
     * one: an unaligned base costs one extra page, never a wrong result */
    virt_addr_t at = virt & ~(PAGE_SIZE - 1ULL);

    if (at != virt) {
        pages++;
    }

    if (is_canonical(at) == GEO_FALSE) {
        return;
    }

    /* one instruction for the whole context, when the context has a number to name it
     * by. Tag zero is the kernel's and is left to the loop below: it holds the window
     * and the direct map, and those are exactly the translations a purge would make the
     * next instruction pay for */
    if (pages > (uint64_t)VMM_INVLPG_LIMIT) {
        asid_t tag = (asid_t)(read_cr3() & CR3_PCID_MASK);

        if (tag != 0U && (g_vmm.cpu_features & VMM_CPU_PCID) != 0U) {
            flush_asid(tag);
            return;
        }
    }

    for (uint64_t p = 0U; p < pages; p++) {
        __asm__ volatile ("invlpg (%0)" : : "r"(at) : "memory");

        /* a run that walks off the end of the canonical space stops there: the addresses
         * past it cannot be named by any mapping, and INVPG would fault on one */
        if (at > UINT64_MAX - PAGE_SIZE) {
            return;
        }

        at += PAGE_SIZE;

        if (is_canonical(at) == GEO_FALSE) {
            return;
        }
    }
}

/* F-051. PA4 of the pattern table, which is the one entry this kernel owns: the
 * processor resets PA0..PA3 to WB, WT, UC- and UC, and the leaves that name those keep
 * naming them through PCD and PWT. Programming it on every call is cheaper than
 * remembering whether it was done, and the write is idempotent. */
static void pat_set_pa4_wc(void)
{
    uint64_t pat = msr_read(MSR_PAT);

    pat &= ~(0xFFULL << 32);
    pat |= ((uint64_t)PAT_WC) << 32;

    msr_write(MSR_PAT, pat);
}

geos_status_t vmm_map_mmio(virt_addr_t virt, phys_addr_t phys, uint64_t len, geo_bool_t wc)
{
    if (len == 0U) {
        return GEO_E_INVAL;
    }

    if ((virt & (PAGE_SIZE - 1ULL)) != 0U || (phys & (PAGE_SIZE - 1ULL)) != 0U) {
        return GEO_E_INVAL;
    }

    if (is_canonical(virt) == GEO_FALSE) {
        return GEO_E_INVAL;
    }

    /* device memory is reached through the kernel half, never through an address a
     * process could name: the leaf is supervisor only, and a user half mapping would
     * put a BAR below USER_ADDR_MAX where the next unit that grows the heap runs */
    if (virt <= USER_ADDR_MAX) {
        return GEO_E_INVAL;
    }

    if (len - 1ULL > (UINT64_MAX - virt) || len - 1ULL > (UINT64_MAX - phys)) {
        return GEO_E_INVAL;
    }

    uint64_t pages = (len + PAGE_SIZE - 1ULL) / PAGE_SIZE;

    page_entry_t leaf = PG_PRESENT | PG_RW | PG_NX;

    if (wc != GEO_FALSE) {
        leaf |= PG_PAT;
    } else {
        leaf |= PG_PCD | PG_PWT;
    }

    /* every page is checked before the first one is written, so a refusal leaves the
     * tables as they were and half a device is never mapped */
    for (uint64_t i = 0U; i < pages; i++) {
        if (walk_leaf(g_vmm.pml4_phys, virt + i * PAGE_SIZE, 0) != 0) {
            return GEO_E_INVAL;
        }
    }

    if (wc != GEO_FALSE) {
        pat_set_pa4_wc();
    }

    page_entry_t link = PG_PRESENT | PG_RW;

    uint64_t *table = phys_to_virt(g_vmm.pml4_phys);

    for (uint64_t i = 0U; i < pages; i++) {
        uint64_t at = virt + i * PAGE_SIZE;

        table = phys_to_virt(g_vmm.pml4_phys);

        for (int level = 39; level > 12; level -= 9) {
            uint64_t index = (at >> level) & (PML4E_COUNT - 1ULL);
            page_entry_t entry = table[index];

            if ((entry & PG_PRESENT) == 0U) {
                phys_addr_t frame = pmm_alloc_frame();

                if (frame == 0U) {
                    return GEO_E_NOMEM;
                }

                uint64_t *fresh = phys_to_virt(frame);

                for (uint64_t n = 0U; n < PML4E_COUNT; n++) {
                    fresh[n] = 0U;
                }

                table[index] = (page_entry_t)frame | link;
                table = fresh;
            } else {
                /* the pages were checked above, so a large entry here covers something
                 * the check could not see: a mapping this call must not split */
                if ((entry & PG_HUGE) != 0U) {
                    return GEO_E_INVAL;
                }

                table = phys_to_virt(entry & PG_ADDR_MASK);
            }
        }

        table[(at >> 12) & (PML4E_COUNT - 1ULL)] = (page_entry_t)(phys + i * PAGE_SIZE) | leaf;
    }

    g_mmio_pages += (uint32_t)pages;

    return GEO_OK;
}

/* Gives back every region the space had. Called by the destroy path, which owns the
 * list for as long as the space exists; nothing else may walk it after this. */
static void vma_release_all(address_space_t *space)
{
    vma_t *node = space->vma_list;

    while (node != 0) {
        vma_t *next = node->next;

        vma_release(node);
        node = next;
    }

    space->vma_list = 0;
}
