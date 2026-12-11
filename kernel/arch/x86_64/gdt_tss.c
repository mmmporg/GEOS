/* F-021 gdt_init.
 * One table, six descriptors, loaded from C. The boot path already built and
 * loaded a table in assembly, because the 32-bit stage cannot wait for C; this
 * function is the runtime authority and rewrites the same storage, so there is
 * only ever one table in the image and no second copy to drift.
 *
 * The descriptors are hardcoded, as the reference sheet asks, and they are
 * written as whole 8-byte values rather than assembled bit field by bit field:
 * a descriptor is a constant of the architecture, and a field-by-field builder
 * would obscure exactly the bytes one wants to be able to read off the page.
 *
 * Values come from ET-02 of the cahier des charges:
 *   0x08 KERNEL_CS  access 0x9A flags 0x20  L=1, DPL=0, code execute/read
 *   0x10 KERNEL_DS  access 0x92 flags 0x00  DPL=0, data read/write
 *   0x18 USER_DS    access 0xF2 flags 0x00  DPL=3, data read/write
 *   0x20 USER_CS    access 0xFA flags 0x20  L=1, DPL=3, code execute/read
 *   0x28 TSS        access 0x89, 16 bytes, owned by F-022
 * The order is not decoration: sysret and iretq both derive the SS selector from
 * the CS selector by adding 8, so USER_DS must sit before USER_CS. */

#include "cpu_local.h"
#include "gdt_tss.h"
#include "kernel/kernel_main.h"
#include "kernel/assert.h"

/* limit 0xFFFF with G=0: the limit is not consulted in 64-bit mode, the value is
 * the one ET-02 fixes, and keeping it identical across the four static entries
 * means any difference visible in a dump is a difference in access or flags */

#define GDT_NULL 0x0000000000000000ULL

/* present, DPL 0, code, readable: 0x9A. Flags 0x20 is L=1, the long mode bit,
 * which is what makes the descriptor a 64-bit code segment at all */
#define GDT_KERNEL_CS 0x00A09A000000FFFFULL

/* present, DPL 0, data, writable: 0x92. Flags 0x00: G=0, D/B is ignored for data
 * in 64-bit mode */
#define GDT_KERNEL_DS 0x000092000000FFFFULL

/* the same with DPL 3: 0xF2 */
#define GDT_USER_DS 0x0000F2000000FFFFULL

/* present, DPL 3, code, readable, L=1: 0xFA with flags 0x20 */
#define GDT_USER_CS 0x00A0FA000000FFFFULL

void gdt_init(void)
{
    gdt64[0] = GDT_NULL;
    gdt64[1] = GDT_KERNEL_CS;
    gdt64[2] = GDT_KERNEL_DS;
    gdt64[3] = GDT_USER_DS;
    gdt64[4] = GDT_USER_CS;

    /* slots 5 and 6 are the 16-byte TSS descriptor. They are deliberately not
     * written here: tss_init (F-022) owns them per CPU, and the table already
     * carries a valid descriptor pointing at tss64 from the boot path. Rewriting
     * it here with a link time base would only be undone one step later. */

    gdtr_t descriptor;

    /* seven entries, so 56 bytes, and the limit is the last valid byte */
    descriptor.limit = (uint16_t)(sizeof(uint64_t) * GDT_ENTRY_COUNT - 1U);

    /* the address C uses for the symbol, which is the identity alias of the
     * table. Absolute references in this kernel resolve there, the RIP-relative
     * ones resolve in the kernel window, and both reach the same bytes; taking
     * the alias that the very next store used keeps the descriptor honest about
     * what it points at. */
    descriptor.base = (uint64_t)(uintptr_t)gdt64;

    load_gdt(&descriptor);
}
/* F-022 tss_init.
 *
 * One TSS per CPU, in .bss. It is not a structure the kernel reads: the CPU reads
 * it, on the way from Ring 3 to Ring 0, to find the stack to switch to and the
 * IST slot of the fault it is delivering. Everything the kernel cares about in it
 * is rsp0, which changes on every context switch, and the IST entries, which
 * never change after boot.
 *
 * The segment is zeroed first and then given the one field that is not allowed to
 * be zero: iopb_offset. Pointing it at the end of the structure is how the
 * architecture is told there is no I/O bitmap at all, and a zeroed TSS would
 * otherwise claim a bitmap starting at offset 0 -- the bitmap would be the TSS
 * itself, every port would be granted, and Ring 3 could touch the hardware
 * directly. Zero then 104, in that order, on purpose. */

/* The one field that must be right before any C runs. The boot path loads the task
 * register pointing at this array long before tss_init is reached, and a segment
 * whose iopb_offset is zero claims an I/O bitmap starting at offset 0: the bitmap
 * would be the TSS itself, every port granted, Ring 3 free to touch the hardware.
 * So the offset is part of the image, not of the initialisation, and tss_init only
 * has to preserve it when it clears the rest. */
tss64_t tss64[MAX_CPUS] __attribute__((aligned(16))) = {
    [0 ... MAX_CPUS - 1] = { .iopb_offset = (uint16_t)sizeof(tss64_t) },
};

void tss_init(cpu_id_t cpu_id)
{
    /* an index past the table is a mistake in the code that brought this CPU up,
     * and it is the same contract as cpu_local_init: nothing to return, nothing
     * touched */
    if ((uint32_t)cpu_id >= (uint32_t)MAX_CPUS) {
        return;
    }

    tss64_t *tss = &tss64[cpu_id];

    /* byte by byte, the way cpu_local_init clears its block: no memset in a
     * kernel that does not link a library yet */
    uint8_t *bytes = (uint8_t *)tss;
    for (uint32_t i = 0; i < sizeof(tss64_t); ++i) {
        bytes[i] = 0;
    }

    /* no bitmap: in and out from Ring 3 fault, which is the behaviour a game
     * engine wants and the one the sheet fixes */
    tss->iopb_offset = (uint16_t)sizeof(tss64_t);

    /* the descriptor, written through the field layout of section 2.1 rather than
     * by shifting bits: the six base fields are exactly the six places the
     * architecture splits a 64-bit address into */
    tss_descriptor_t *descriptor = (tss_descriptor_t *)&gdt64[GDT_TSS_OFFSET / sizeof(uint64_t)];
    uint64_t base = (uint64_t)(uintptr_t)tss;

    descriptor->limit_low = (uint16_t)(sizeof(tss64_t) - 1U); /* 0x67, 104 bytes */
    descriptor->base_low = (uint16_t)(base & 0xFFFFU);
    descriptor->base_mid = (uint8_t)((base >> 16) & 0xFFU);
    descriptor->access = 0x89U; /* present, DPL 0, type 9: available 64-bit TSS */
    descriptor->granularity = 0x00U; /* byte granularity, the limit is a byte count */
    descriptor->base_high = (uint8_t)((base >> 24) & 0xFFU);
    descriptor->base_upper = (uint32_t)(base >> 32);
    descriptor->reserved = 0U;

    /* ltr refuses a descriptor whose busy bit is set, so the 0x89 written just
     * above is what makes this legal even when the task register already points
     * at this slot; after it, the processor sets the bit to 0x8b itself */
    load_tr();

    /* the block of F-019 keeps the address, so that a later path that needs the
     * TSS of the running CPU does not have to recompute an index */
    cpu_current()->tss = (uint64_t)(uintptr_t)tss;
}

void tss_set_rsp0(cpu_id_t cpu_id, uint64_t rsp0)
{
    /* the same contract as tss_init, and for the same reason: an index past the
     * table is a mistake in the code that brought this CPU up, and a write into
     * whatever follows the array would be worse than no write at all */
    if ((uint32_t)cpu_id >= (uint32_t)MAX_CPUS) {
        return;
    }

    /* One store, and that is the whole function. rsp0 sits at offset 4 of a
     * packed hardware structure, so the store is unaligned; every TSS is 16-byte
     * aligned and the field ends at offset 11, so the eight bytes never straddle
     * a cache line and the write is a single store the processor cannot split.
     * No assembly, no barrier, no lock: switch_to is the only caller and it is
     * not preemptible, which is exactly what PC-13 asks for. */
    tss64[cpu_id].rsp0 = rsp0;
}

void tss_set_ist(uint8_t idx, uint64_t top)
{
    /* IST0 does not exist: zero in a gate's IST field means "no stack switch", so
     * slot 0 of the array is IST1. A number outside 1..7 would index past the
     * seven entries and rewrite rsp0 or the reserved words, which is why the sheet
     * makes it an assertion rather than a silent return: it is a constant written
     * by the code that installs the gate, never a value from the outside. */
    GEOS_ASSERT(idx >= 1U && idx <= 7U);

    /* no cpu_id in the signature, unlike tss_init: this is called from the boot
     * path of the CPU that is running, and the block already names its segment
     * since tss_init. A null block means the order of the boot sequence was
     * broken, which is what the second assertion says out loud. */
    tss64_t *tss = (tss64_t *)(uintptr_t)cpu_current()->tss;
    GEOS_ASSERT(tss != 0);

    tss->ist[idx - 1U] = top;
}
