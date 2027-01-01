/* F-036: find the root pointer and validate it.
 *
 * This is the first unit that reads memory the kernel did not put there. The
 * tables live in whatever the firmware left, below one gibibyte, and the boot
 * tables map all of it, so the reads are plain loads through the direct map -- with
 * a volatile on them, because the bytes are not the kernel's and the compiler has
 * no business folding a checksum pass over memory it thinks cannot change.
 *
 * Nothing here trusts the firmware. A pointer that does not say "RSD PTR ", a
 * checksum that does not close, a length that could not be a real table: each is
 * a refusal and not a warning, because a table read from the wrong address is a
 * machine that configures its interrupts from garbage.
 */

#include "acpi.h"

#include "ioapic.h"
#include "types.h"

#define DIRECT_MAP_BASE 0xFFFF800000000000ULL

/* the root pointer lives in one of these two windows */
#define ACPI_EBDA_START   0x000000000009FC00ULL
#define ACPI_EBDA_END     0x00000000000A0000ULL
#define ACPI_BIOS_START   0x00000000000E0000ULL
#define ACPI_BIOS_END     0x0000000000100000ULL

/* One gibibyte: the boot tables map that much below DIRECT_MAP_BASE and nothing
 * above it, so every address this file reads has to be under it. The check is not
 * about trusting the firmware twice -- it is about a caller handing in something
 * that is not a physical address at all, a kernel pointer for instance. Adding the
 * direct map base to one of those gives a non canonical address, and the first read
 * of it would be a page fault where the contract promises a status code. */
#define ACPI_PHYS_LIMIT   0x40000000ULL

/* the pointer is 36 bytes; anything claiming to be longer than a page and shorter
 * than its own header is not a table */
#define ACPI_RSDP_MIN_LEN 36U
#define ACPI_RSDP_MAX_LEN 4096U

/* a root table smaller than its header, or bigger than this, is not one */
#define ACPI_SDT_MIN_LEN  36U
#define ACPI_SDT_MAX_LEN  0x00100000U

static uint64_t g_acpi_root;
static uint32_t g_acpi_entries;
static uint32_t g_acpi_entry_size;
static uint8_t  g_acpi_revision;
static uint8_t  g_acpi_xsdt;
static uint32_t g_acpi_lapic_addr;

static volatile const uint8_t *acpi_bytes(uint64_t phys)
{
    return (volatile const uint8_t *)(uintptr_t)(DIRECT_MAP_BASE + phys);
}

/* Sum of `length` bytes, folded to eight bits. The definition of a valid table is
 * that this sum is zero, so nothing here subtracts the checksum field. */
static uint32_t sum_bytes(uint64_t phys, uint32_t length)
{
    volatile const uint8_t *p = acpi_bytes(phys);
    uint32_t sum = 0;

    for (uint32_t i = 0; i < length; i++) {
        sum += p[i];
    }
    return sum & 0xFFU;
}

static int signature_is_rsdp(uint64_t phys)
{
    if (phys >= ACPI_PHYS_LIMIT) {
        return 0;
    }
    /* Compared against character constants rather than a static array on purpose. The
     * bytes are read through the direct map and the array would live in the kernel
     * window, and gcc folds "window object + i" minus "direct map base" into one 32-bit
     * displacement when it unrolls the loop: the two windows are a terabyte apart in the
     * low end of that difference, so the fold silently wraps and the comparison reads
     * nothing that exists. Two constants and eight compares cannot be folded wrongly. */
    volatile const uint8_t *p = acpi_bytes(phys);

    if (p[0] != (uint8_t)'R' || p[1] != (uint8_t)'S' || p[2] != (uint8_t)'D' ||
        p[3] != (uint8_t)' ' || p[4] != (uint8_t)'P' || p[5] != (uint8_t)'T' ||
        p[6] != (uint8_t)'R' || p[7] != (uint8_t)' ') {
        return 0;
    }
    return 1;
}

uint64_t acpi_root_table(void)
{
    return g_acpi_root;
}

uint32_t acpi_root_entries(void)
{
    return g_acpi_entries;
}

uint32_t acpi_entry_size(void)
{
    return g_acpi_entry_size;
}

uint8_t acpi_revision(void)
{
    return g_acpi_revision;
}

uint8_t acpi_uses_xsdt(void)
{
    return g_acpi_xsdt;
}

geos_status_t acpi_parse_rsdp(uint64_t rsdp_phys)
{
    /* nothing is published until the whole pointer has been accepted: a half
     * validated root is worse than none, because the next unit would use it */
    g_acpi_root = 0;
    g_acpi_entries = 0;
    g_acpi_entry_size = 0;
    g_acpi_revision = 0;
    g_acpi_xsdt = 0;

    if (rsdp_phys == 0 || rsdp_phys >= ACPI_PHYS_LIMIT || !signature_is_rsdp(rsdp_phys)) {
        return GEO_E_INVAL;
    }

    /* the 1.0 checksum covers the first twenty bytes only, and every machine has
     * it whether or not it also has the extended one */
    if (sum_bytes(rsdp_phys, 20U) != 0U) {
        return GEO_E_INVAL;
    }

    volatile const uint8_t *p = acpi_bytes(rsdp_phys);
    uint8_t revision = p[15];
    uint32_t length = (uint32_t)p[20] | ((uint32_t)p[21] << 8) |
                      ((uint32_t)p[22] << 16) | ((uint32_t)p[23] << 24);
    uint64_t xsdt = (uint64_t)p[24] | ((uint64_t)p[25] << 8) |
                    ((uint64_t)p[26] << 16) | ((uint64_t)p[27] << 24) |
                    ((uint64_t)p[28] << 32) | ((uint64_t)p[29] << 40) |
                    ((uint64_t)p[30] << 48) | ((uint64_t)p[31] << 56);
    uint32_t rsdt = (uint32_t)p[16] | ((uint32_t)p[17] << 8) |
                    ((uint32_t)p[18] << 16) | ((uint32_t)p[19] << 24);

    /* revision 2 and later: the extended sum covers the whole structure, and its
     * length has to be one a structure of this kind could have. A revision 1
     * pointer has neither, and demanding them would reject a correct table. */
    if (revision >= 2U) {
        if (length < ACPI_RSDP_MIN_LEN || length > ACPI_RSDP_MAX_LEN) {
            return GEO_E_INVAL;
        }
        if (sum_bytes(rsdp_phys, length) != 0U) {
            return GEO_E_INVAL;
        }
    }

    uint64_t root = 0;
    uint32_t entry_size = 4;

    if (revision >= 2U && xsdt != 0) {
        root = xsdt;
        entry_size = 8;
    } else {
        root = rsdt;
    }

    if (root == 0 || root >= ACPI_PHYS_LIMIT) {
        return GEO_E_INVAL;
    }

    /* The root table's own header says how long it is, and its checksum has to close
     * too: a root pointer that is valid and a root table that is not would send the
     * next unit walking through memory. */
    volatile const uint8_t *h = acpi_bytes(root);
    uint32_t root_length = (uint32_t)h[4] | ((uint32_t)h[5] << 8) |
                           ((uint32_t)h[6] << 16) | ((uint32_t)h[7] << 24);

    if (root_length < ACPI_SDT_MIN_LEN || root_length > ACPI_SDT_MAX_LEN) {
        return GEO_E_INVAL;
    }
    if (sum_bytes(root, root_length) != 0U) {
        return GEO_E_INVAL;
    }

    g_acpi_root = root;
    g_acpi_entry_size = entry_size;
    g_acpi_entries = (root_length - ACPI_SDT_MIN_LEN) / entry_size;
    g_acpi_revision = revision;
    g_acpi_xsdt = (uint8_t)(entry_size == 8U);

    return GEO_OK;
}

/* Resolves an entry of the root table. The width is the one the root table implies:
 * the XSDT carries 64-bit addresses, the RSDT 32-bit ones. */
static uint64_t root_entry(uint32_t index, uint32_t width)
{
    uint64_t at = g_acpi_root + ACPI_SDT_MIN_LEN + (uint64_t)index * width;
    volatile const uint8_t *p = acpi_bytes(at);
    uint64_t value = 0;

    for (uint32_t i = 0; i < width; i++) {
        value |= (uint64_t)p[i] << (8U * i);
    }
    return value;
}

/* Finds a table by signature in the root table, and returns its physical address once
 * its own header has been accepted. Zero when it is absent or does not close. */
static uint64_t find_table(const char sig[4])
{
    if (g_acpi_root == 0) {
        return 0;
    }

    for (uint32_t i = 0; i < g_acpi_entries; i++) {
        uint64_t phys = root_entry(i, g_acpi_entry_size);
        if (phys == 0 || phys >= ACPI_PHYS_LIMIT) {
            continue;
        }

        volatile const uint8_t *h = acpi_bytes(phys);
        if (h[0] != (uint8_t)sig[0] || h[1] != (uint8_t)sig[1] ||
            h[2] != (uint8_t)sig[2] || h[3] != (uint8_t)sig[3]) {
            continue;
        }

        uint32_t length = (uint32_t)h[4] | ((uint32_t)h[5] << 8) |
                          ((uint32_t)h[6] << 16) | ((uint32_t)h[7] << 24);
        if (length < ACPI_SDT_MIN_LEN || length > ACPI_SDT_MAX_LEN) {
            return 0;
        }
        if (sum_bytes(phys, length) != 0U) {
            return 0;
        }
        return phys;
    }

    return 0;
}

uint32_t acpi_madt_lapic_addr(void)
{
    return g_acpi_lapic_addr;
}

void acpi_madt_foreach(acpi_entry_cb_t cb, void *user)
{
    static const char madt_sig[4] = { 'A', 'P', 'I', 'C' };

    g_acpi_lapic_addr = 0;

    if (cb == 0) {
        return;
    }

    uint64_t phys = find_table(madt_sig);
    if (phys == 0) {
        return;
    }

    volatile const uint8_t *h = acpi_bytes(phys);
    uint32_t length = (uint32_t)h[4] | ((uint32_t)h[5] << 8) |
                      ((uint32_t)h[6] << 16) | ((uint32_t)h[7] << 24);

    g_acpi_lapic_addr = (uint32_t)h[36] | ((uint32_t)h[37] << 8) |
                        ((uint32_t)h[38] << 16) | ((uint32_t)h[39] << 24);

    uint32_t offset = sizeof(acpi_madt_t);
    while (offset + 2U <= length) {
        const uint8_t *e = (const uint8_t *)(uintptr_t)(DIRECT_MAP_BASE + phys + offset);
        uint8_t type = e[0];
        uint8_t elen = e[1];

        /* every entry carries its own length, and a zero or oversized one would be a
         * stride through memory: the walk ends here, it does not guess */
        if (elen < 2U || (uint32_t)elen > length - offset) {
            return;
        }

        if (type == ACPI_MADT_LAPIC || type == ACPI_MADT_IOAPIC || type == ACPI_MADT_ISO) {
            cb(e, user);
        }

        offset += elen;
    }
}

uint64_t acpi_find_rsdp(void)
{
    uint64_t ranges[2][2] = {
        { ACPI_EBDA_START, ACPI_EBDA_END },
        { ACPI_BIOS_START, ACPI_BIOS_END },
    };

    for (uint32_t r = 0; r < 2; r++) {
        for (uint64_t addr = ranges[r][0]; addr < ranges[r][1]; addr += 16U) {
            if (signature_is_rsdp(addr) && acpi_parse_rsdp(addr) == GEO_OK) {
                return addr;
            }
        }
    }

    return 0;
}

/* F-170 † -- what the step adopted, kept for the boot trace. Zero is an answer here,
 * not an error: a machine without ACPI or without a MADT is a machine the kernel already
 * has an assumption for. */
static uint64_t g_acpi_rsdp_phys;
static uint32_t g_acpi_ioapic_window;

uint64_t acpi_rsdp_phys(void)
{
    return g_acpi_rsdp_phys;
}

uint32_t acpi_ioapic_window(void)
{
    return g_acpi_ioapic_window;
}

/* The first I/O unit the MADT names. The first and not all of them: a second I/O unit is
 * a machine with more than twenty-four pins, and every route the kernel makes today is on
 * the first one; a unit that is adopted and never routed to would only add a way to be
 * wrong. */
typedef struct {
    uint32_t mmio;
    uint32_t gsi_base;
    uint8_t  found;
} madt_ioapic_pick_t;

static void madt_pick_ioapic(const void *entry, void *user)
{
    madt_ioapic_pick_t *pick = (madt_ioapic_pick_t *)user;
    const madt_ioapic_t *unit = (const madt_ioapic_t *)entry;

    if (pick->found != 0U || unit->length < sizeof(madt_ioapic_t)) {
        return;
    }

    pick->mmio = unit->address;
    pick->gsi_base = unit->gsi_base;
    pick->found = 1;
}

/* Overrides are applied after the unit exists, because an override is a write to one of
 * its redirection entries and there is nothing to write to until then. */
typedef struct {
    uint32_t applied;
} madt_iso_count_t;

static void madt_apply_iso(const void *entry, void *user)
{
    madt_iso_count_t *count = (madt_iso_count_t *)user;
    const madt_iso_t *iso = (const madt_iso_t *)entry;

    if (iso->length < sizeof(madt_iso_t)) {
        return;
    }

    ioapic_add_iso(iso->bus, iso->source, iso->gsi, iso->flags);
    count->applied++;
}

geos_status_t acpi_init(mb2_info_t *info)
{
    uint64_t rsdp = 0;

    g_acpi_rsdp_phys = 0;
    g_acpi_ioapic_window = 0;

    if (info == 0) {
        return GEO_E_INVAL;
    }

    /* revision 2 first: a machine that publishes both publishes the newer one as the
     * authoritative copy, and the 1.0 one as a compatibility view */
    const mb2_tag_t *tag = mb2_find_tag(info, MB2_TAG_ACPI_NEW);
    if (tag == 0) {
        tag = mb2_find_tag(info, MB2_TAG_ACPI_OLD);
    }

    if (tag != 0) {
        /* the payload is the structure itself, in the loader's low block, which the boot
         * tables map identically: the address is the physical address */
        rsdp = (uint64_t)(uintptr_t)((const uint8_t *)tag + sizeof(mb2_tag_t));

        if (rsdp >= ACPI_PHYS_LIMIT) {
            /* a block the direct map cannot reach would fault on the first read, where
             * this contract promises a status */
            return GEO_E_INVAL;
        }
    } else {
        rsdp = acpi_find_rsdp();
    }

    if (rsdp == 0) {
        return GEO_OK;
    }

    geos_status_t status = acpi_parse_rsdp(rsdp);
    if (status != GEO_OK) {
        return status;
    }

    g_acpi_rsdp_phys = rsdp;

    /* pass one: the I/O unit. Both passes publish the local unit's address as a side
     * effect of walking, which lapic_init reads afterwards. */
    madt_ioapic_pick_t pick = { 0, 0, 0 };
    acpi_madt_foreach(madt_pick_ioapic, &pick);

    /* The I/O unit's window is not a table and the table limit does not apply to it: a real
     * machine puts it at 0xFEC00000, above the gigabyte the tables live under, and ioapic_init
     * reaches it through the direct map's huge pages which cover the whole low four gibibytes.
     * Zero is the only address that cannot be right. */
    if (pick.found != 0U && pick.mmio != 0U) {
        ioapic_init(pick.mmio, pick.gsi_base);
        g_acpi_ioapic_window = pick.mmio;

        /* pass two: the ISA overrides, which are what a real machine disagrees with the
         * identity map about. A machine without any is a machine where the identity map
         * is already right. */
        madt_iso_count_t count = { 0 };
        acpi_madt_foreach(madt_apply_iso, &count);
    }

    return GEO_OK;
}
