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

#endif /* GEOS_DRIVERS_IO_ACPI_H */
