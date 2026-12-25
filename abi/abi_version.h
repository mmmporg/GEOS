/* GEOS ABI identity, the note the loader refuses to do without.
 *
 * A binary that was built for another ABI version is not a binary this kernel may
 * run: the syscall numbers, the structure layouts and the pointer size all change
 * together, and running the wrong one fails somewhere deep with no useful trace.
 * The check is therefore made once, at load time, on a note the linker puts in the
 * image, and a disagreement is a refusal rather than a warning (ADR-07). */

#ifndef GEOS_ABI_VERSION_H
#define GEOS_ABI_VERSION_H

#include <stdint.h>

/* "GEOS" read as a little-endian word, the first thing the note carries */
#define GEOS_ABI_MAGIC 0x47454F53U

/* bump this whenever a structure of section 2 or a syscall number changes */
#define GEOS_ABI_VERSION 1U

/* eight, because there is one build target and it is 64-bit; kept in the note so
 * the loader can say *why* it refused instead of inferring it from e_machine */
#define GEOS_ABI_POINTER_SIZE 8U

/* 16 bytes, section 2.3. Natural alignment is enough: x86_64 has no alignment
 * fault, and the note is read once, at load time, on a cold path. */
typedef struct {
    uint32_t magic;
    uint32_t abi_version;
    uint32_t pointer_size;
    uint32_t reserved;
} geos_abi_note_t;

_Static_assert(sizeof(geos_abi_note_t) == 16, "geos_abi_note_t must be 16 bytes");

#endif /* GEOS_ABI_VERSION_H */
