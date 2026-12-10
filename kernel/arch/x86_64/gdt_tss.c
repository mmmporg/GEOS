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

#include "gdt_tss.h"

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