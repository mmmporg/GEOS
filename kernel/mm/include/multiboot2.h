/* The MultiBoot2 information block, as GRUB2 hands it over.
 *
 * The block is a header and a list of tags; each tag says what it is and how long
 * it is, so a tag the kernel does not know is skipped rather than misread. That is
 * the whole reason this format is used: the boot loader can tell the kernel more
 * than the kernel asked for without the kernel having to be rebuilt.
 *
 * Only the tags F-040 needs are given a shape here: the memory map (type 6) and the
 * modules (type 9). The rest are numbers, and a number is enough to skip them.
 *
 * Every structure is the wire layout: packed, with a static check on the size,
 * because the memory map entry has two 64-bit fields and a compiler that decides to
 * align them would silently shift the whole table. */

#ifndef GEOS_MM_MULTIBOOT2_H
#define GEOS_MM_MULTIBOOT2_H

#include <stdint.h>

/* what EAX holds on entry, and what the boot assembly already checked */
#define MB2_BOOTLOADER_MAGIC 0x36D76289U

/* tag types the kernel reads, for the rest of the list see the specification */
#define MB2_TAG_END            0U
#define MB2_TAG_MMAP           6U
#define MB2_TAG_MODULE         9U
#define MB2_TAG_ACPI_OLD       14U
#define MB2_TAG_ACPI_NEW       15U

/* a memory map entry's type: the only one the PMM is allowed to hand out */
#define MB2_MEMORY_AVAILABLE   1U

typedef struct __attribute__((packed)) {
    uint32_t type;
    uint32_t size;          /* of the whole tag, header included */
} mb2_tag_t;

_Static_assert(sizeof(mb2_tag_t) == 8, "every tag starts with these eight bytes");

typedef struct __attribute__((packed)) {
    uint64_t base;
    uint64_t length;
    uint32_t type;
    uint32_t reserved;
} mb2_mmap_entry_t;

_Static_assert(sizeof(mb2_mmap_entry_t) == 24, "a memory map entry is 24 bytes");

typedef struct __attribute__((packed)) {
    uint32_t type;
    uint32_t size;
    uint32_t entry_size;    /* bytes per entry, not fixed by the format */
    uint32_t entry_version;
    uint8_t  entries[];
} mb2_tag_mmap_t;

_Static_assert(sizeof(mb2_tag_mmap_t) == 16, "the map tag has a 16 byte header");

typedef struct __attribute__((packed)) {
    uint32_t type;
    uint32_t size;
    uint32_t mod_start;     /* physical, first byte of the module */
    uint32_t mod_end;       /* physical, one past the last */
    char     cmdline[];     /* the rest of the tag is the command line */
} mb2_tag_module_t;

_Static_assert(sizeof(mb2_tag_module_t) == 16, "a module tag is 16 bytes plus its name");

/* The block itself: a size, a reserved word, then tags packed end to end, each one
 * padded so that the next starts on an eight byte boundary. The size includes the
 * header, so the end of the block is the end of the walk. */
struct mb2_info {
    uint32_t total_size;
    uint32_t reserved;
    uint8_t  tags[];
};

typedef struct mb2_info mb2_info_t;

#endif /* GEOS_MM_MULTIBOOT2_H */
