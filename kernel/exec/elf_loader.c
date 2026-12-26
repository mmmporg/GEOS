/* F-073 and F-074, the two checks a binary passes before a single byte of it is
 * allowed to become memory.
 *
 * The order is deliberate: identity first, then the promise the binary makes about
 * itself, then the ABI it was built against. A file that fails the first check is not
 * an ELF, one that fails the second is an ELF the kernel cannot map, and one that
 * fails the third is a perfectly good ELF from another build -- three different
 * answers, and the third is the one a user will actually see. */

#include "elf_loader.h"

#include <stdbool.h>

#include "abi_version.h"
#include "pmm.h"
#include "vmm.h"

/* the note fields are padded to four bytes, and so is every offset inside a note */
static uint64_t elf_align4(uint64_t v)
{
    return (v + 3U) & ~(uint64_t)3U;
}

geos_status_t elf_validate(const elf64_header_t *header, uint64_t size)
{
    if (header == 0) {
        return GEO_E_INVAL;
    }

    /* the size comes before anything the header says: a buffer shorter than a header
     * cannot be one, and reading the fields of a truncated file would be reading
     * whatever follows it in memory */
    if (size < ELF_HEADER_SIZE) {
        return GEO_E_INVAL;
    }

    if (header->e_ident[0] != 0x7FU || header->e_ident[1] != 'E' ||
        header->e_ident[2] != 'L' || header->e_ident[3] != 'F') {
        return GEO_E_INVAL;
    }

    /* 64-bit, little-endian: the only combination this kernel can execute. A 32-bit
     * binary is refused here rather than half-mapped later. */
    if (header->e_ident[ELF_EI_CLASS] != ELF_CLASS_64 ||
        header->e_ident[ELF_EI_DATA] != ELF_DATA_LSB ||
        header->e_ident[ELF_EI_VERSION] != ELF_EV_CURRENT) {
        return GEO_E_INVAL;
    }

    if (header->e_type != ELF_ET_EXEC || header->e_machine != ELF_EM_X86_64 ||
        header->e_version != ELF_EV_CURRENT) {
        return GEO_E_INVAL;
    }

    /* the entry point has to be a canonical user address before anything else looks at
     * it, and the two header sizes must be the ones this loader walks with: a different
     * e_phentsize is not a different layout to support, it is a file built wrong */
    if (header->e_ehsize != ELF_HEADER_SIZE || header->e_phentsize != ELF_PHDR_SIZE) {
        return GEO_E_INVAL;
    }

    if (header->e_phnum == 0U) {
        return GEO_E_INVAL;
    }

    /* the table, bounded without ever computing phoff + span in a way that can wrap:
     * the subtraction form keeps every intermediate below `size` */
    if (header->e_phoff > size) {
        return GEO_E_INVAL;
    }

    uint64_t span = (uint64_t)header->e_phnum * (uint64_t)header->e_phentsize;

    if (span > size - header->e_phoff) {
        return GEO_E_INVAL;
    }

    return GEO_OK;
}

geos_status_t elf_read_abi_note(const elf64_header_t *header, uint32_t *out_version)
{
    if (header == 0 || out_version == 0) {
        return GEO_E_INVAL;
    }

    const uint8_t *base = (const uint8_t *)header;

    for (uint16_t i = 0; i < header->e_phnum; i++) {
        const elf64_phdr_t *ph =
            (const elf64_phdr_t *)(base + header->e_phoff + (uint64_t)i * header->e_phentsize);

        if (ph->p_type != ELF_PT_NOTE) {
            continue;
        }

        uint64_t off = 0;

        /* every note is bounded by the segment that carries it, and every advance is at
         * least one note header, so the loop terminates even on a descriptor of zero
         * length */
        while (off + ELF_NOTE_SIZE <= ph->p_filesz) {
            const elf64_note_t *note = (const elf64_note_t *)(base + ph->p_offset + off);
            uint64_t name_len = elf_align4(note->namesz);
            uint64_t desc_len = elf_align4(note->descsz);

            if (name_len > ph->p_filesz - off - ELF_NOTE_SIZE ||
                desc_len > ph->p_filesz - off - ELF_NOTE_SIZE - name_len) {
                break;
            }

            const uint8_t *name = (const uint8_t *)note + ELF_NOTE_SIZE;

            if (note->namesz == ELF_NOTE_NAMESZ && note->type == ELF_NOTE_GEOS_ABI &&
                name[0] == 'G' && name[1] == 'E' && name[2] == 'O' && name[3] == 'S' &&
                name[4] == 0U) {
                if (note->descsz < sizeof(geos_abi_note_t)) {
                    return GEO_E_ABI;
                }

                const geos_abi_note_t *abi =
                    (const geos_abi_note_t *)((const uint8_t *)note + ELF_NOTE_SIZE + name_len);

                if (abi->magic != GEOS_ABI_MAGIC || abi->pointer_size != GEOS_ABI_POINTER_SIZE ||
                    abi->abi_version != GEOS_ABI_VERSION) {
                    return GEO_E_ABI;
                }

                *out_version = abi->abi_version;
                return GEO_OK;
            }

            off += ELF_NOTE_SIZE + name_len + desc_len;
        }
    }

    /* a binary with no note was built by something that does not know this ABI exists,
     * which is exactly the case the note is there to make visible */
    return GEO_E_ABI;
}

/* the direct map, which vmm.h says is the kernel's one way to touch a physical frame
 * without mapping it anywhere: phys_to_virt is private to vmm.c and this is the same
 * one line */
static uint8_t *elf_frame_bytes(phys_addr_t frame)
{
    return (uint8_t *)(DIRECT_MAP_BASE + frame);
}

geos_status_t elf_load(address_space_t *space, const elf64_header_t *header, uint64_t size,
                       uint64_t *entry, uint64_t *user_rsp)
{
    if (space == 0 || header == 0 || entry == 0 || user_rsp == 0) {
        return GEO_E_INVAL;
    }

    /* the loader does not take the validator's word for it: it is the one that reads
     * p_offset and p_filesz, so it is the one that has to know the table is inside the
     * buffer */
    geos_status_t status = elf_validate(header, size);

    if (status != GEO_OK) {
        return status;
    }

    if (header->e_entry == 0 || header->e_entry > USER_ADDR_MAX) {
        return GEO_E_INVAL;
    }

    const uint8_t *base = (const uint8_t *)header;

    for (uint16_t i = 0; i < header->e_phnum; i++) {
        const elf64_phdr_t *ph =
            (const elf64_phdr_t *)(base + header->e_phoff + (uint64_t)i * header->e_phentsize);

        if (ph->p_type != ELF_PT_LOAD) {
            continue;
        }

        if (ph->p_memsz == 0U || ph->p_filesz > ph->p_memsz) {
            return GEO_E_INVAL;
        }

        /* the file range is checked against the buffer before a byte of it is copied,
         * in subtraction form like the table itself */
        if (ph->p_offset > size || ph->p_filesz > size - ph->p_offset) {
            return GEO_E_INVAL;
        }

        /* one page is the unit this loader maps, so the virtual address has to be one.
         * p_align could allow a finer one; a segment that needs it is a segment built
         * for a loader that maps bytes */
        if ((ph->p_vaddr & (PAGE_SIZE - 1ULL)) != 0ULL) {
            return GEO_E_INVAL;
        }

        if (ph->p_vaddr > USER_ADDR_MAX ||
            ph->p_memsz > USER_ADDR_MAX - ph->p_vaddr + 1ULL) {
            return GEO_E_INVAL;
        }

        bool write = (ph->p_flags & ELF_PF_W) != 0U;
        bool exec = (ph->p_flags & ELF_PF_X) != 0U;

        /* ET-05: a page that is both writable and executable turns a data corruption
         * into code execution. There is no third policy to pick, so the file is refused. */
        if (write && exec) {
            return GEO_E_INVAL;
        }

        page_flags_t flags = VMM_USER | VMM_READ;

        if (write) {
            flags |= VMM_WRITE;
        }

        if (exec) {
            flags |= VMM_EXEC;
        }

        uint64_t pages = (ph->p_memsz + PAGE_SIZE - 1ULL) / PAGE_SIZE;
        uint64_t copied = 0;

        for (uint64_t p = 0; p < pages; p++) {
            phys_addr_t frame = pmm_alloc_frame();

            if (frame == 0) {
                return GEO_E_NOMEM;
            }

            uint8_t *bytes = elf_frame_bytes(frame);
            uint64_t take = 0;

            if (copied < ph->p_filesz) {
                take = ph->p_filesz - copied;

                if (take > PAGE_SIZE) {
                    take = PAGE_SIZE;
                }

                for (uint64_t b = 0; b < take; b++) {
                    bytes[b] = base[ph->p_offset + copied + b];
                }
            }

            /* the tail of the last file page and every page after it: the zeroing is
             * what makes a .bss byte a zero rather than a frame's previous life */
            for (uint64_t b = take; b < PAGE_SIZE; b++) {
                bytes[b] = 0U;
            }

            status = vmm_map(space, ph->p_vaddr + p * PAGE_SIZE, frame, flags);

            if (status != GEO_OK) {
                return status;
            }

            copied += take;
        }
    }

    /* the stack, and the one page below it that is never mapped: a guard that is not
     * there is worth more than a guard the fault handler has to be told about */
    uint64_t stack_pages = USER_STACK_SIZE / PAGE_SIZE;

    for (uint64_t p = 0; p < stack_pages; p++) {
        phys_addr_t frame = pmm_alloc_frame();

        if (frame == 0) {
            return GEO_E_NOMEM;
        }

        uint8_t *bytes = elf_frame_bytes(frame);

        for (uint64_t b = 0; b < PAGE_SIZE; b++) {
            bytes[b] = 0U;
        }

        status = vmm_map(space, USER_STACK_TOP - USER_STACK_SIZE + p * PAGE_SIZE, frame,
                         VMM_USER | VMM_READ | VMM_WRITE);

        if (status != GEO_OK) {
            return status;
        }
    }

    *entry = header->e_entry;
    *user_rsp = USER_STACK_TOP;

    return GEO_OK;
}
