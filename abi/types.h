/* GEOS derived types, ABI layer.
 * The reference sheet fixes these once, in one place, so that a signature means
 * the same thing in the kernel, in the drivers and later in the engine. They are
 * deliberately thin: a width and a meaning, no wrapping struct, no invariants a
 * reader has to look up. */

#ifndef GEOS_ABI_TYPES_H
#define GEOS_ABI_TYPES_H

#include <stdint.h>

typedef uint64_t phys_addr_t;  /* physical address, never dereferenced directly */
typedef uint64_t virt_addr_t;  /* canonical virtual address */
typedef uint16_t asid_t;       /* address space tag, twelve bits in CR3 */
typedef uint8_t  cpu_id_t;     /* index into cpu_local, below MAX_CPUS */
typedef uint32_t pid_t;
typedef uint32_t tid_t;

#endif /* GEOS_ABI_TYPES_H */