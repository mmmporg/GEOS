/* The virtual memory manager: the tables the kernel runs on, and the policy of the
 * two windows they hold.
 *
 * Two windows matter to everything above this unit. The direct map at
 * VMM_DIRECT_BASE aliases physical memory one to one, which is how the kernel
 * touches a page table or a device window without allocating anything. The kernel
 * window at VMM_KERNEL_BASE holds the image itself, so that a Ring 3 space can be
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

/* the two windows, fixed by the reference sheet section 3.2 and by boot/asm/mem.inc */
#define VMM_DIRECT_BASE 0xFFFF800000000000ULL
#define VMM_KERNEL_BASE 0xFFFFFFFF80000000ULL

/* their slots in the top level table. The kernel window is the last slot, and its
 * pointer table is entered at 510 because 0xFFFFFFFF80000000 is the 510th gibibyte
 * of that slot, not the first */
#define VMM_PML4_DIRECT 256
#define VMM_PML4_KERNEL 511
#define VMM_PDPT_KERNEL 510

/* page table entry bits, sheet section 3.3, the ones this unit reads or writes */
#define VMM_PTE_PRESENT  (1ULL << 0)
#define VMM_PTE_WRITE    (1ULL << 1)
#define VMM_PTE_USER     (1ULL << 2)
#define VMM_PTE_PWT      (1ULL << 3)
#define VMM_PTE_PCD      (1ULL << 4)
#define VMM_PTE_ACCESSED (1ULL << 5)
#define VMM_PTE_DIRTY    (1ULL << 6)
#define VMM_PTE_HUGE     (1ULL << 7)
#define VMM_PTE_GLOBAL   (1ULL << 8)
#define VMM_PTE_ADDR     0x000FFFFFFFFFF000ULL

/* bytes a table entry addresses: the low twelve bits are flags, and bits 51:12 the
 * frame. Everything above 51 is reserved and must read as zero */
#define VMM_ENTRIES 512ULL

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
struct vma;

typedef struct address_space {
    phys_addr_t root_phys;   /* the PML4 of this space, a frame of its own */
    asid_t asid;             /* 1..4095, unique among live spaces */
    uint16_t asid_pad;       /* keeps refcount word aligned, as the sheet lays it out */
    uint32_t refcount;       /* threads and shared mappings holding this space */
    struct vma *vma_list;    /* F-049 owns the list; nothing here touches it yet */
    uint32_t lock;           /* one byte owned at a time by a CPU */
} address_space_t;

/* Unique state of the VMM. Read by the units above; written once, here. */
typedef struct {
    uint64_t pml4_phys;    /* root of the adopted tables, as CR3 held it */
    uint32_t uc_pages;     /* device pages whose cache bits this unit settled */
    uint32_t cpu_features; /* VMM_CPU_* the processor reports */
} vmm_state_t;

extern vmm_state_t g_vmm;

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
extern asid_t g_asid_next;

#endif /* GEOS_MM_VMM_H */
