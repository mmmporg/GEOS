/* ACPI tables, F-036 onward.
 *
 * The kernel is told nothing by the firmware directly: there is one root pointer,
 * and from it a tree of tables. This unit finds and validates that pointer and
 * resolves the root table it names; F-037 walks the MADT inside it.
 *
 * Both structures are the wire format, so both are packed and both are checked
 * against the sizes the reference sheet froze. Field order is the specification's,
 * not a choice.
 */

#ifndef GEOS_DRIVERS_IO_ACPI_H
#define GEOS_DRIVERS_IO_ACPI_H

#include <stdint.h>

#include "multiboot2.h"
#include "status.h"

/* The root pointer. Thirty-six bytes: the twenty of revision 1, then the length,
 * the 64-bit root address and the extended checksum that revision 2 added, then
 * three reserved bytes the specification carries to the end of the structure. */
typedef struct __attribute__((packed)) {
    char     signature[8];   /* "RSD PTR " */
    uint8_t  checksum;       /* sum of the first 20 bytes is zero */
    char     oem_id[6];
    uint8_t  revision;       /* 0 or 1 for ACPI 1.0 tables, 2 or more for 2.0+ */
    uint32_t rsdt_addr;      /* physical, 32 bits: the 1.0 root table */
    uint32_t length;         /* the whole structure, in bytes */
    uint64_t xsdt_addr;      /* physical, 64 bits: the 2.0+ root table */
    uint8_t  ext_checksum;   /* sum of `length` bytes is zero */
    uint8_t  reserved[3];
} acpi_rsdp_t;

_Static_assert(sizeof(acpi_rsdp_t) == 36, "acpi_rsdp_t is frozen at 36 bytes");

/* Every other table starts with this header: four bytes of signature, the length of
 * the table including the header, and one checksum byte that makes the sum of the
 * whole table zero. */
typedef struct __attribute__((packed)) {
    char     signature[4];
    uint32_t length;
    uint8_t  revision;
    uint8_t  checksum;
    char     oem_id[6];
    char     oem_table_id[8];
    uint32_t oem_revision;
    uint32_t creator_id;
    uint32_t creator_revision;
} acpi_sdt_header_t;

_Static_assert(sizeof(acpi_sdt_header_t) == 36, "acpi_sdt_header_t is frozen at 36");

/* Validates the pointer at a physical address and resolves the root table.
 *
 * Both checksums are checked, and the second one only when the revision calls for
 * it: revision 1 has no length worth trusting and no extended sum, so asking for it
 * there would reject a table that is correct. The root table chosen is the XSDT when
 * the revision is 2 or more and its address is set, the RSDT otherwise -- a machine
 * that reports revision 2 but leaves XSDT empty is one where the 32-bit table is
 * still the only one there.
 *
 * GEO_E_INVAL for a signature that is not "RSD PTR ", for either checksum failing,
 * and for a length outside the range a root pointer can have. The address must be
 * reachable: it comes from the firmware, below one gibibyte, which the boot tables
 * map.
 *
 * Worth knowing before calling it: the root pointer must be where the firmware put
 * it, and nothing here searches for it -- acpi_find_rsdp does that separately, so
 * that a caller with the MultiBoot2 tag in hand can skip the scan. */
geos_status_t acpi_parse_rsdp(uint64_t rsdp_phys);

/* Scans the two regions the specification reserves for the root pointer -- the first
 * kilobyte of the extended BIOS data area and the last 64 KiB below 1 MiB -- on 16
 * byte boundaries, and validates what it finds with the same checks as above.
 * Returns the physical address of the first pointer that parses, or zero. */
uint64_t acpi_find_rsdp(void);

/* What acpi_parse_rsdp resolved. Zero before it succeeds, and never valid after it
 * returns an error. */
uint64_t acpi_root_table(void);
uint32_t acpi_root_entries(void);   /* (root length - 36) / entry size */
uint32_t acpi_entry_size(void);     /* 8 for the XSDT, 4 for the RSDT */
uint8_t  acpi_revision(void);
uint8_t  acpi_uses_xsdt(void);

/* The MADT: the one table the kernel actually reads entry by entry, because it is
 * where the machine says how many local units it has, where the I/O units are, and
 * which ISA lines are not their own GSI. Header of 36, then the address of the local
 * unit, then a flags word, then a run of variable-length entries. */
typedef struct __attribute__((packed)) {
    acpi_sdt_header_t header;
    uint32_t lapic_addr;
    uint32_t flags;
    uint8_t  entries[];
} acpi_madt_t;

_Static_assert(sizeof(acpi_madt_t) == 44, "acpi_madt_t header is 44 bytes before entries");

/* type 0: a local unit, which is one CPU. flags bit 0 set means it may be started. */
typedef struct __attribute__((packed)) {
    uint8_t  type;
    uint8_t  length;
    uint8_t  acpi_id;
    uint8_t  apic_id;
    uint32_t flags;
} madt_lapic_t;

_Static_assert(sizeof(madt_lapic_t) == 8, "madt_lapic_t is frozen at 8 bytes");

/* type 1: an I/O unit. `id` is the unit's own register value, `address` its window. */
typedef struct __attribute__((packed)) {
    uint8_t  type;
    uint8_t  length;
    uint8_t  id;
    uint8_t  reserved;
    uint32_t address;
    uint32_t gsi_base;
} madt_ioapic_t;

_Static_assert(sizeof(madt_ioapic_t) == 12, "madt_ioapic_t is frozen at 12 bytes");

/* type 2: an override. `source` is the ISA line, `gsi` what it really is, `flags`
 * carries polarity in bits 1:0 and trigger in bits 3:2. This is the structure F-035
 * already knows how to apply and had no source for. */
typedef struct __attribute__((packed)) {
    uint8_t  type;
    uint8_t  length;
    uint8_t  bus;
    uint8_t  source;
    uint32_t gsi;
    uint16_t flags;
} madt_iso_t;

_Static_assert(sizeof(madt_iso_t) == 10, "madt_iso_t is frozen at 10 bytes");

#define ACPI_MADT_LAPIC 0U
#define ACPI_MADT_IOAPIC 1U
#define ACPI_MADT_ISO 2U

/* Called once per entry the iterator keeps. `entry` is a pointer the kernel can
 * dereference -- the direct map, not a bare physical address -- and it is only valid
 * for the duration of the call. */
typedef void (*acpi_entry_cb_t)(const void *entry, void *user);

/* Walks the MADT and calls back for the entries of type 0, 1 and 2 only.
 *
 * The table is located by signature in the root table acpi_parse_rsdp resolved, so
 * that call has to have succeeded. Its own checksum is checked before a single entry
 * is read: a table that does not close is a table whose lengths cannot be trusted,
 * and every length in it is a stride through memory. Entries of other types are
 * skipped by their length, never by their contents, and an entry whose length would
 * step past the table ends the walk rather than reading past it.
 *
 * Does nothing when no MADT is present or the root pointer was never parsed -- a
 * machine without one is a machine with one CPU and an identity IRQ map, which is
 * what the kernel already assumes. */
void acpi_madt_foreach(acpi_entry_cb_t cb, void *user);

/* The local unit address the MADT names, or zero. */
uint32_t acpi_madt_lapic_addr(void);

/* F-170 †.
 *
 * The boot sequence's fifth step: adopt the firmware's tables from the block the boot
 * loader handed over, then configure the two interrupt units the MADT describes.
 *
 * The root pointer arrives as a multiboot2 tag (type 15 for revision 2 and up, 14 for
 * the older one) whose payload *is* the thirty-six byte structure, sitting in the low
 * block GRUB allocated. That block is identity mapped at boot, so the payload's address
 * is also its physical address -- which is what this file reads through. When neither
 * tag is present the firmware's own windows are scanned instead (acpi_find_rsdp), which
 * is the case for a loader that was not asked for ACPI tags.
 *
 * Then the MADT is walked twice: once for the first I/O unit, because ioapic_init has to
 * exist before any override can be applied to it, and once for the ISA overrides, which
 * are exactly the pins a real machine disagrees with the identity map about. The local
 * unit needs no call: its address is published by acpi_madt_foreach, and lapic_init
 * reads it from there.
 *
 * GEO_OK with nothing adopted is a machine with no ACPI: one CPU and an identity IRQ
 * map, which is what the kernel assumes before this step runs, so there is nothing to
 * report as a failure.
 *
 * Refused with GEO_E_INVAL: a null block, or a root pointer that the direct map cannot
 * reach (a kernel pointer handed in by mistake reads as a non canonical address and
 * would fault where this contract promises a status). Any refusal of the root pointer's
 * own checksum or of the root table is propagated as it comes. */
geos_status_t acpi_init(mb2_info_t *info);

/* What the step adopted, for the boot trace: the root pointer's physical address, and
 * the first I/O unit's window. Zero means "not found", which is an answer and not an
 * error -- see acpi_init. */
uint64_t acpi_rsdp_phys(void);
uint32_t acpi_ioapic_window(void);

#endif /* GEOS_DRIVERS_IO_ACPI_H */
