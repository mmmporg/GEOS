/* ELF64 loading, kernel side.
 *
 * The engine is an ELF64 executable and nothing else: no scripts, no relocations, no
 * shared objects. Every field this header names is validated before it is used, and
 * the loader never trusts a size it has not bounded itself -- a file that says it has
 * 65535 program headers is not a file the kernel should start walking. */

#ifndef GEOS_EXEC_ELF_LOADER_H
#define GEOS_EXEC_ELF_LOADER_H

#include <stdint.h>

#include "status.h"
#include "vmm.h"

/* the four bytes every ELF starts with, 0x7F 'E' 'L' 'F' little-endian */
#define ELF_MAGIC 0x464C457FU

#define ELF_EI_CLASS  4U  /* 64-bit */
#define ELF_EI_DATA   5U  /* little-endian */
#define ELF_EI_VERSION 6U

#define ELF_CLASS_64    2U
#define ELF_DATA_LSB    1U
#define ELF_EV_CURRENT  1U

#define ELF_ET_EXEC   2U  /* fixed addresses, no PIE, no relocations */
#define ELF_EM_X86_64 0x3EU

#define ELF_PT_LOAD 1U
#define ELF_PT_NOTE 4U

#define ELF_NOTE_GEOS_ABI 1U  /* note type carrying geos_abi_note_t */

/* the note name is "GEOS" and, per the ELF note convention, its size counts the
 * terminating NUL: five bytes, padded to eight inside the note */
#define ELF_NOTE_NAME      "GEOS"
#define ELF_NOTE_NAMESZ    5U
#define ELF_NOTE_NAME_PAD  8U

#define ELF_HEADER_SIZE 64U
#define ELF_PHDR_SIZE   56U
#define ELF_NOTE_SIZE   12U  /* namesz, descsz, type */

/* 64 bytes, section 2.3. Layout is the file layout: nothing is reordered, because
 * these bytes are read straight out of the image. */
typedef struct {
    uint8_t  e_ident[16];
    uint16_t e_type;
    uint16_t e_machine;
    uint32_t e_version;
    uint64_t e_entry;
    uint64_t e_phoff;
    uint64_t e_shoff;
    uint32_t e_flags;
    uint16_t e_ehsize;
    uint16_t e_phentsize;
    uint16_t e_phnum;
    uint16_t e_shentsize;
    uint16_t e_shnum;
    uint16_t e_shstrndx;
} elf64_header_t;

/* 56 bytes. Only PT_LOAD and PT_NOTE are ever looked at, the rest is recognised and
 * skipped rather than refused, since a linker is free to emit it. */
typedef struct {
    uint32_t p_type;
    uint32_t p_flags;
    uint64_t p_offset;
    uint64_t p_vaddr;
    uint64_t p_paddr;
    uint64_t p_filesz;
    uint64_t p_memsz;
    uint64_t p_align;
} elf64_phdr_t;

/* the header of one note; the name and the descriptor follow it, each padded to 4 */
typedef struct {
    uint32_t namesz;
    uint32_t descsz;
    uint32_t type;
} elf64_note_t;

_Static_assert(sizeof(elf64_header_t) == ELF_HEADER_SIZE, "elf64_header_t must be 64 bytes");
_Static_assert(sizeof(elf64_phdr_t) == ELF_PHDR_SIZE, "elf64_phdr_t must be 56 bytes");
_Static_assert(sizeof(elf64_note_t) == ELF_NOTE_SIZE, "elf64_note_t must be 12 bytes");

/* F-073. Checks that this buffer may be treated as an ELF64 x86_64 executable of
 * the fixed-address kind, and that the program header table it announces lies inside
 * the buffer. Everything that fails is GEO_E_INVAL: the caller has no way to fix a
 * malformed file, and distinguishing the fields would only tell an attacker which
 * byte to change. The buffer is not read past `size`. */
geos_status_t elf_validate(const elf64_header_t *header, uint64_t size);

/* F-074. Finds the .geos.abi note and compares it with this kernel.
 *
 * Pre: `header` points at a buffer already accepted by elf_validate, which is what
 * bounds the walk. The signature of the sheet carries no size, so the note is bounded
 * by the p_filesz of its own program header and by nothing else; a caller that skips
 * the validation gets the behaviour it asked for.
 *
 * Post: *out_version is written only on GEO_OK. A missing note, a foreign magic, a
 * pointer size other than eight and an ABI version other than this kernel's are all
 * GEO_E_ABI -- the binary is well formed and must not run. */
geos_status_t elf_read_abi_note(const elf64_header_t *header, uint32_t *out_version);

/* ---- F-075 ---- */

/* the segment rights of the ELF, sheet ET-05: read, write, execute, and the one
 * combination that is never mapped */
#define ELF_PF_X 0x1U
#define ELF_PF_W 0x2U
#define ELF_PF_R 0x4U

/* the user stack, sheet section 3.8: 256 pages plus one guard. The top is a fixed
 * address rather than something searched for, because a stack whose address changes
 * between two runs makes every fault report a different one */
#define USER_STACK_SIZE 1048576ULL
#define USER_STACK_TOP 0x00007FFFFFF00000ULL

/* F-091, added during development as three constants and no structure: the stacks of the
 * workers a process creates after its first thread. The first one starts where the
 * process's own stack ends -- immediately below it, so that the two do not share a page --
 * and every later one is placed further down by the cursor the caller keeps.
 *
 * The guard page is the same decision F-075 made and for the same reason: a stack that
 * runs off its end has to hit nothing rather than the next worker's stack, because a fault
 * with a readable page under it is a corrupted thread and not a crash.
 *
 * The floor is what stops the cursor from walking into the image or the null page: a
 * worker stack is refused before it is mapped once it would cross it. One mebibyte is
 * arbitrary and is meant to be: nothing in v1 maps below 1 MiB in a user space, so below
 * it is where "no stack" begins. */
#define USER_THREAD_STACK_BASE (USER_STACK_TOP - USER_STACK_SIZE)
#define USER_STACK_GUARD 4096ULL
#define USER_THREAD_STACK_FLOOR 0x100000ULL

/* F-075.
 *
 * Maps an executable into `space`: every PT_LOAD becomes its own frames, the file bytes
 * are copied through the direct map, the rest of p_memsz is zeroed, and the page is
 * mapped with the rights the segment declares -- always readable and user, writable if
 * PF_W, executable if PF_X, and never both, which is refused rather than arbitrated.
 * Then the user stack: 256 pages mapped read-write, never executable, with the page
 * below them deliberately left unmapped as a guard.
 *
 * Post: *entry is the ELF entry point and *user_rsp is USER_STACK_TOP, which is 16 byte
 * aligned by construction. Neither is written unless the whole load succeeded.
 *
 * A failure part way leaves the frames and the mappings already installed: the space is
 * the caller's, and the one answer that is never wrong is to destroy it, which
 * process_exit and vmm_destroy_space already do. Undoing page by page here would have
 * to distinguish a frame that is mapped from one that was allocated for a page the
 * mapping then refused.
 *
 * GEO_E_INVAL for a bad argument, a file elf_validate rejects, a segment whose file
 * range leaves the buffer, an unaligned or non user virtual address, a segment of zero
 * length, a segment both writable and executable, or an entry point of zero.
 * GEO_E_NOMEM when the frame or the table allocator runs out. */
geos_status_t elf_load(address_space_t *space, const elf64_header_t *header, uint64_t size,
                       uint64_t *entry, uint64_t *user_rsp);

#endif /* GEOS_EXEC_ELF_LOADER_H */
