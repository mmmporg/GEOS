/* The virtual memory manager: the tables the kernel runs on, and the policy of the
 * two windows they hold.
 *
 * Two windows matter to everything above this unit. The direct map at
 * DIRECT_MAP_BASE aliases physical memory one to one, which is how the kernel
 * touches a page table or a device window without allocating anything. The kernel
 * window at KERNEL_BASE holds the image itself, so that a Ring 3 space can be
 * switched in without the kernel moving.
 *
 * The image of this kernel is linked to run in the kernel window, but the boot
 * tables also carry the identity map F-003 built, and everything before this unit
 * runs through it. vmm_init adopts the tables as they are rather than rebuilding
 * them: rebuilding would have to copy the running code somewhere first, and the
 * identity map costs one 2 MiB entry per gibibyte. */

#ifndef GEOS_MM_VMM_H
#define GEOS_MM_VMM_H

#include <stdint.h>

#include "status.h"
#include "types.h"
#include "pmm.h"

/* the two windows, fixed by the reference sheet section 3.2 and by boot/asm/mem.inc */
#define DIRECT_MAP_BASE 0xFFFF800000000000ULL
#define KERNEL_BASE 0xFFFFFFFF80000000ULL

/* their slots in the top level table. The kernel window is the last slot, and its
 * pointer table is entered at 510 because 0xFFFFFFFF80000000 is the 510th gibibyte
 * of that slot, not the first */
#define VMM_PML4_DIRECT 256
#define VMM_PML4_KERNEL 511
#define VMM_PDPT_KERNEL 510

/* page table entry bits, sheet section 3.3, under the sheet's own names. Two of
 * them share bit 7: on a table entry the bit says the entry is a leaf, and in a
 * 4 KiB leaf it selects PA4 of the pattern table instead of the memory type that
 * PCD and PWT name */
#define PG_PRESENT   (1ULL << 0)
#define PG_RW        (1ULL << 1)
#define PG_USER      (1ULL << 2)
#define PG_PWT       (1ULL << 3)
#define PG_PCD       (1ULL << 4)
#define PG_ACCESSED  (1ULL << 5)
#define PG_DIRTY     (1ULL << 6)
#define PG_HUGE      (1ULL << 7)   /* table entry: this entry is a leaf */
#define PG_PAT       (1ULL << 7)   /* 4 KiB leaf: PA4 of the pattern table */
#define PG_PAT_PDE   (1ULL << 12)  /* the same selector in a huge leaf, bit 12 */
#define PG_GLOBAL    (1ULL << 8)
#define PG_ADDR_MASK 0x000FFFFFFFFFF000ULL

/* no execute is the one entry bit above the address: bit 63 set means the page may
 * not be fetched from, which is the default this kernel wants for anything that is
 * not code */
#define PG_NX        (1ULL << 63)

/* v1 sets PG_PAT only on the leaves vmm_map_mmio builds, where the memory type is the
 * caller's decision and nothing can read the bit as a huge marker */

/* the rights a caller asks for, sheet section 3.3. They are not entry bits: the
 * translation to bits happens in exactly one place, vmm_flags_to_entry, so that a
 * policy change touches one function and not every caller. */
typedef uint32_t page_flags_t;
#define VMM_READ   (1U << 0)
#define VMM_WRITE  (1U << 1)
#define VMM_EXEC   (1U << 2)
#define VMM_USER   (1U << 3)
#define VMM_GLOBAL (1U << 4)
#define VMM_MMIO   (1U << 5)
#define VMM_WC     (1U << 6)
#define VMM_HUGE   (1U << 7)

/* the highest address a process may be given: the canonical half below the kernel.
 * Anything above is the kernel window or the direct map, and a process that could
 * name them would not need a system call to read the kernel. */
#define USER_ADDR_MAX 0x00007FFFFFFFFFFFULL

/* the two leaf sizes a walk can end on, sheet section 3.3: a gibibyte at the pointer
 * table level, two mebibytes at the directory level. Not a free choice -- a walk
 * shifts nine bits per level, so a big leaf covers 512 entries of the level below */
#define HUGE_2M 0x200000ULL
#define HUGE_1G 0x40000000ULL

/* slots per table: the walk shifts nine bits per level, so every level has 512 of
 * them. The low twelve bits of an entry are flags and bits 51:12 the frame; anything
 * above 51 is reserved and must read as zero */
#define PML4E_COUNT 512ULL

/* what the CPU said it could do, so a caller can tell "not enabled" from "not
 * available": a machine without SMAP is not a failure of this kernel */
#define VMM_CPU_SMEP 0x1U
#define VMM_CPU_SMAP 0x2U
#define VMM_CPU_UMIP 0x4U
/* INVPCID and PCID are separate: a processor may have PCIDs (a tag in CR3 that the
 * TLB keeps apart) without the instruction that flushes one of those tags alone.
 * F-048 needs both for the cheap flush, and reloads CR3 when either is missing. */
#define VMM_CPU_INVPCID 0x8U
#define VMM_CPU_PCID   0x10U

/* Twelve bits of CR3 carry the tag, so an address space is identified by a number
 * between 1 and 4095. Zero is the kernel's own space, the one the boot path left in
 * CR3 without a tag at all, and is never handed out. */
#define MAX_ASID 4096U

/* The virtual address space of one process, sheet section 4. root_phys is the
 * physical address of its top level table, four byte aligned by construction because
 * it is a whole frame. Only entries the space owns are reachable through it: the
 * direct map and the kernel window point at the tables of the kernel, which every
 * space shares, so a process cannot see the image change underneath it and the
 * kernel does not have to be remapped on every switch. */
/* A region of virtual memory with one set of rights, sheet section 2.2. The sheet
 * fixes the size at 40 bytes; the four fields it lists need 32, so the remaining
 * eight are declared rather than left to the compiler, and the static assertion in
 * vmm.c holds the sheet's number.
 *
 * The list on a space is sorted by start and never overlaps: a mapping that would
 * land inside a region is refused instead of silently replacing it, because the
 * second write is the one that looks like a bug somewhere else later. */
typedef struct vma {
    virt_addr_t start;     /* first byte of the region */
    virt_addr_t end;       /* one past the last byte, page aligned */
    uint32_t flags;        /* the page_flags_t the whole region carries */
    uint32_t pad;          /* keeps next word aligned */
    struct vma *next;      /* next region by ascending start, or null */
    uint64_t reserved;     /* the sheet's 40 bytes, declared rather than implied */
} vma_t;

typedef struct address_space {
    phys_addr_t root_phys;   /* the PML4 of this space, a frame of its own */
    asid_t asid;             /* 1..4095, unique among live spaces */
    uint16_t asid_pad;       /* keeps refcount word aligned, as the sheet lays it out */
    uint32_t refcount;       /* threads and shared mappings holding this space */
    struct vma *vma_list;    /* F-049 owns the list; nothing here touches it yet */
    uint32_t lock;           /* one byte owned at a time by a CPU */
} address_space_t;

/* A run of pages to map, sheet section 2.2: the parameter of F-052, so that a
 * caller with a range does not have to walk it page by page. The sheet fixes the size
 * at 32 bytes; the four fields it lists take 24, so the last word is declared rather
 * than left to the compiler, the same way vma_t carries its own. */
typedef struct {
    virt_addr_t virt;     /* first virtual page, 4 KiB aligned */
    phys_addr_t phys;     /* first physical page, 4 KiB aligned */
    uint32_t pages;       /* how many 4 KiB pages; zero is refused */
    page_flags_t flags;   /* VMM_HUGE asks for large leaves where the run allows */
    uint64_t reserved;    /* the sheet's 32 bytes, declared rather than implied */
} map_request_t;

/* Unique state of the VMM. Read by the units above; written once, here. */
typedef struct {
    uint64_t pml4_phys;    /* root of the adopted tables, as CR3 held it */
    uint32_t uc_pages;     /* device pages whose cache bits this unit settled */
    uint32_t cpu_features; /* VMM_CPU_* the processor reports */
} vmm_state_t;

extern vmm_state_t g_vmm;

/* The kernel's own address space, sheet section 7: the tables the boot path left in
 * CR3, described at last. Written by vmm_init, read only afterwards. */
extern address_space_t *g_kernel_space;

/* F-045.
 *
 * Adopts the tables the boot path built, settles the cache policy of the device
 * windows, and turns on the protections the rest of the kernel assumes: CR0.WP so
 * that a read only kernel page is read only for the kernel too, and CR4.SMEP, SMAP
 * and UMIP where the processor reports them.
 *
 * GEO_E_NOMEM when the tables in CR3 are not the shape this kernel can run on: no
 * direct map, or no kernel window, or a window whose first frame is not mapped.
 * There is no recovery from that at this point -- the caller is already running on
 * them -- so the status exists for the boot sequence to stop with a name rather
 * than fault somewhere later with no explanation. */
geos_status_t vmm_init(void);

/* F-046.
 *
 * A new address space: one frame for a top level table, zeroed, with the two entries
 * of the kernel copied in -- the direct map and the kernel window -- and nothing
 * else. Entry zero, the identity map the boot path built, is deliberately not copied:
 * a process that could reach the low gibibyte through it would read the kernel image
 * at its load address while the kernel window also maps it, which is exactly the hole
 * SMEP and SMAP exist to close.
 *
 * The space comes back with asid unique among live spaces and refcount one. Returns
 * null when the frame allocator is exhausted; there is no other failure, because a
 * space with no mappings cannot be malformed. */
address_space_t *vmm_new_space(void);

/* F-047.
 *
 * Gives the space back. The count falls first, and a space another holder still
 * references survives: a mapping shared with a second thread outlives the first one
 * letting go, which is the whole reason the count exists.
 *
 * At zero, every table the space owns goes back to the allocator, then the root frame,
 * then the tag, then the descriptor. The two kernel slots are never touched, and a
 * huge entry is skipped rather than freed: it maps memory, not a table. A null space is
 * a no-op. */
void vmm_destroy_space(address_space_t *space);

/* F-048.
 *
 * Hands out one address space tag: the lowest one at or after the counter that no live
 * space holds, wrapping to one when the counter runs off the top. Zero is never handed
 * out, because zero is the kernel's own space.
 *
 * A tag that has been used before still has the translations of its previous owner in
 * the TLB under that number, so it goes back into service only after those are gone:
 * INVPCID type one with that tag when the processor has PCID and INVPCID, a CR3 reload
 * otherwise, which drops every untagged entry. A tag that is being used for the first
 * time has nothing to flush and is handed out as it stands.
 *
 * There is no error return: with all MAX_ASID-1 tags live the allocator asserts, because
 * a silent zero would be a second kernel space and a tag nobody owns. */
asid_t vmm_alloc_asid(void);

/* tags in use. Read by the demo and later by whatever prints a summary; written only
 * by the two units that hand tags out and take them back */
extern uint32_t g_asid_live;

/* how many times a recycled tag was flushed before being handed out. A count rather
 * than a total, so that "virgin tags are not flushed" and "recycled ones are" are two
 * readings of this number and not one */
extern uint32_t g_asid_flush;

/* the counter itself, published because the demo has to start it at the top to watch
 * the wrap, which no amount of allocating from below would reach in reasonable time.
 * Written here, and by the demo; no other unit touches it. */
extern asid_t g_next_asid;

/* F-049.
 *
 * The only place that turns rights into entry bits, sheet section 4. Returns zero
 * for a combination the kernel refuses to map: write without read, or no read at
 * all. Zero is the sentinel because a mapping without present is not a mapping, so
 * every real answer has at least the present bit. */
page_entry_t vmm_flags_to_entry(page_flags_t flags);

/* F-049.
 *
 * Maps one 4 KiB page of `phys` at `virt` inside `space`, with the rights `flags`.
 *
 * Refused, each with GEO_E_INVAL before anything is written: a null space, the
 * kernel's own space, a non canonical address, an unaligned address on either side,
 * an address in the kernel half, a rights combination the translator rejects, a
 * VMM_HUGE request (F-050 owns those), and a range that overlaps a region the space
 * already has.
 *
 * GEO_E_NOMEM when a table frame or a VMA node is not available. Table frames are
 * allocated as the walk descends and stay with the space, so a failure part way
 * leaves tables a later call reuses; a mapping is either fully installed or not
 * installed at all, and a refusal leaves the page tables and the VMA list as they
 * were.
 *
 * The mapping is not made visible to any CPU: this space may not be the one in CR3,
 * and installing it is not the same as switching to it. F-054/F-055 own that. */
geos_status_t vmm_map(address_space_t *space, virt_addr_t virt, phys_addr_t phys,
                      page_flags_t flags);

/* VMA nodes in use, published for the demo. There is no heap yet (F-058), so the
 * list lives in a fixed pool of VMM_VMA_POOL nodes; a range mapped page by page
 * merges into one node, which is what keeps that pool from being the first thing to
 * run out. */
#define VMM_VMA_POOL 64U
extern uint32_t g_vma_live;

/* F-050.
 *
 * Maps one large page: `level` 2 for 2 MiB, 3 for 1 GiB, sheet ET-08. The entry lands
 * in the last table of the walk instead of the one below it, which is what makes the
 * page large: one entry, no page table, and the physical address stored with twenty
 * one or thirty low bits gone.
 *
 * Both addresses must be aligned to the size, and a level other than two or three is
 * a caller bug rather than something to round. VMM_USER is refused in v1: a user page
 * of 2 MiB would have to answer what F-053 does when it unmaps half of it.
 *
 * Everything else is vmm_map's contract: kernel half, non canonical, own space, a
 * rights combination the translator rejects, and a range overlapping a region the
 * space already has. GEO_E_NOMEM when a table frame or the region node is missing.
 * The page is not made visible to any CPU; F-054 and F-055 own that. */
geos_status_t vmm_map_huge(address_space_t *space, virt_addr_t virt, phys_addr_t phys,
                           page_flags_t flags, uint8_t level);

/* F-051.
 *
 * Maps device memory into the kernel's own tables: `len` bytes of `phys` at `virt`,
 * page by page, with the cache behaviour sheet ET-06 asks for. Without `wc` the pages
 * are uncached, PCD and PWT both set; with it they are write combining, which is PA4
 * of the pattern table, so the call programs MSR_PAT entry four to PAT_WC and sets the
 * pattern bit in each leaf. The entry is never user accessible and never executable.
 *
 * Refused with GEO_E_INVAL, before any table is written: a zero length, an unaligned
 * address on either side, a non canonical or user half address, a range that wraps, and
 * a page that already has a leaf. That last one is the important refusal: the direct
 * map covers memory, vmm_init settled the cache bits of the two device windows, and a
 * mapping that quietly re-attributed either of them would change what every other unit
 * sees through an address it already holds.
 *
 * GEO_E_NOMEM when a table frame is not available. Tables built by a failed call stay
 * with the kernel, as they do for vmm_map: a later call reuses them. */
geos_status_t vmm_map_mmio(virt_addr_t virt, phys_addr_t phys, uint64_t len, geo_bool_t wc);

/* device pages mapped with an explicit cache policy, published for the demo */
extern uint32_t g_mmio_pages;

/* F-052.
 *
 * Maps a run of pages in one call, which is the loop every loader would write by hand
 * plus the choice of leaf size. `pages` counts 4 KiB pages and zero is refused: a
 * request that maps nothing is a caller bug, not an empty range.
 *
 * With VMM_HUGE in `flags` the aligned part of the run goes through F-050: every
 * 2 MiB whose virtual and physical addresses both start on a 2 MiB boundary becomes
 * one leaf, and a head or tail that does not fit stays 4 KiB. Without the hint the
 * whole run is vmm_map, one page at a time. A VMM_USER request ignores the hint,
 * because F-050 refuses a user leaf in v1 and a run that is half huge and half not is
 * worse than one that is uniform.
 *
 * Errors are the two callees': GEO_E_INVAL for a bad argument or a region already
 * there, GEO_E_NOMEM for a missing table frame or region node. The pages mapped before
 * a failure stay mapped -- undoing them is F-053's job, and a caller that wants all or
 * nothing maps a scratch space first. */
geos_status_t vmm_map_range(address_space_t *space, const map_request_t *req);

/* Sheet section 4, the other direction: what a leaf says it allows. VMM_HUGE is not
 * here, it is a request and not an entry bit, and a page that is not present
 * translates to zero, which is what makes "is this mapped" a single call.
 *
 * MMIO and WC do not survive the round trip: a write combining leaf names entry four of
 * the pattern table, and a leaf that sets neither cache bit may be either uncached
 * device memory or plain memory the caller asked for. A caller that needs to know kept
 * the request it mapped with. */
page_flags_t entry_to_flags(page_entry_t entry);

/* F-053.
 *
 * Unmaps `pages` 4 KiB pages, sheet section 5.3: the entries go to zero, the region
 * list shrinks to match, and a space that is the one in CR3 drops its translations as
 * it goes. Exactly the inverse of F-052's loop, with the same unit of count.
 *
 * Everything is checked before anything is written: an unaligned base, a range that
 * runs past USER_ADDR_MAX, the kernel's own space, and the kernel half are GEO_E_INVAL
 * as they are for a mapping. A page that is not mapped is GEO_E_FAULT and leaves the
 * run untouched -- a partial unmap of a range that was never fully there would leave
 * the caller with a region it cannot name.
 *
 * A page that sits under a 2 MiB leaf is refused: clearing the leaf would unmap 511
 * pages the caller did not ask about, and splitting it is a walk this unit does not do.
 * The tables stay with the space even when they become empty; a later mapping reuses
 * them and F-047 collects them with the space. GEO_E_NOMEM only when the run splits a
 * region and the node pool is exhausted, decided before a single entry is cleared. */
geos_status_t vmm_unmap(address_space_t *space, virt_addr_t virt, uint64_t pages);

/* F-054.
 *
 * Loads a space: CR3 becomes its root, plus its tag in the low twelve bits where the
 * processor has PCIDs. The kernel's own space is a space like any other here, with the
 * tag zero the allocator never hands out, so switching back to the kernel is this same
 * call and not a special case.
 *
 * Two things the caller owns, and neither is checked. Preemption must be off, because
 * between the CR3 write and the first instruction fetched through it the stack the
 * caller is running on has to be one the new space maps -- for a space built by
 * vmm_new_space that is the kernel window, which every space shares, but a caller that
 * switches from a handler has to have thought about it. And the space must outlive the
 * call, since CR3 will name it until something else does.
 *
 * PCID is enabled here, once, the first time a switch finds the processor reports it.
 * With tags in service the non global entries of a space survive its being switched
 * out, which is the whole point of the feature -- and also the reason this function
 * purges the tag it is leaving. A space whose tables are changed while it is not the
 * one in CR3 cannot invalidate anything (F-053 only invalidates the active space), so
 * the invariant that makes that safe is kept here: a tagged space left behind has no
 * translations by the time the next one is loaded. The kernel's own tag is zero and is
 * never purged, which is what keeps the kernel window and the direct map warm across
 * every switch without marking their leaves global. */
void vmm_switch(address_space_t *space);

/* F-055.
 *
 * Drops the translations of `pages` pages starting at `virt`, in the space that is in
 * CR3. The sheet allows two forms and this unit uses both: one INVPG per page while the
 * run is short, and one INVPCID that empties the whole tag once the run is long enough
 * that the per page form becomes the expensive one. The bulk form over invalidates --
 * translations outside the range go too -- which is invisible to the caller and is the
 * reason it is only worth taking when the range is wide.
 *
 * Tag zero is never dropped that way: it holds the kernel window and the direct map, the
 * two mappings whose cost is paid on every switch, and page by page is cheap enough
 * there that the wide form buys nothing but a wider blast radius.
 *
 * This function cannot fail and cannot be asked to try: an unaligned base is pulled down
 * to the start of its page and the run grows by the one page the caller's tail lands in,
 * a run that leaves the canonical space stops at the edge, and a count of zero does
 * nothing at all. None of those is an error to report, and the sheet gives this unit no
 * error to report with.
 *
 * What it does not do is change a translation. Callers that write entries are the ones
 * that must call this, and they must do it on the CPU that holds the space in CR3; a
 * translation another processor cached is that processor's to drop. */
void vmm_invalidate(virt_addr_t virt, uint64_t pages);

#endif /* GEOS_MM_VMM_H */
