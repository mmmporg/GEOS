/* F-073 / F-074 demo: one hand-built ELF, broken one field at a time.
 *
 * There is no engine binary yet, so the file is assembled here, in a .bss buffer, and
 * every check is a single byte flipped and flipped back. That is the point: the
 * validator is only worth having if it refuses each field for its own reason, and a
 * demo that passed one real binary would say nothing about the other thirteen cases. */

#ifdef ELF_DEMO

#include <stdint.h>

#include "abi_version.h"
#include "elf_loader.h"
#include "serial.h"
#include "status.h"

#define ELF_BUF_SIZE  512U
#define PHDR0_OFFSET  0x40U
#define PHDR1_OFFSET  (PHDR0_OFFSET + ELF_PHDR_SIZE)  /* 0x78 */
#define NOTE_OFFSET   0xB0U
#define NOTE_BYTES    (ELF_NOTE_SIZE + ELF_NOTE_NAME_PAD + sizeof(geos_abi_note_t))

static uint8_t g_elf_buf[ELF_BUF_SIZE];
static uint64_t g_elf_report[24];

enum {
    R_OK = 0,
    R_MAGIC,
    R_CLASS,
    R_MACHINE,
    R_TYPE,
    R_SMALL,
    R_PHOFF,
    R_PHNUM,
    R_ABI,
    R_VER,
    R_ABI_MAGIC,
    R_ABI_VER,
    R_ABI_PTR,
    R_NO_NOTE,
    R_NULL_HDR,
    R_NULL_OUT,
    R_CLEAN
};

static void zero_buf(void)
{
    for (uint32_t i = 0; i < ELF_BUF_SIZE; i++) {
        g_elf_buf[i] = 0U;
    }
}

static void build_elf(void)
{
    zero_buf();

    elf64_header_t *h = (elf64_header_t *)g_elf_buf;

    h->e_ident[0] = 0x7FU;
    h->e_ident[1] = 'E';
    h->e_ident[2] = 'L';
    h->e_ident[3] = 'F';
    h->e_ident[ELF_EI_CLASS] = ELF_CLASS_64;
    h->e_ident[ELF_EI_DATA] = ELF_DATA_LSB;
    h->e_ident[ELF_EI_VERSION] = ELF_EV_CURRENT;
    h->e_type = ELF_ET_EXEC;
    h->e_machine = ELF_EM_X86_64;
    h->e_version = ELF_EV_CURRENT;
    h->e_entry = 0x400000ULL;
    h->e_phoff = PHDR0_OFFSET;
    h->e_ehsize = ELF_HEADER_SIZE;
    h->e_phentsize = ELF_PHDR_SIZE;
    h->e_phnum = 2U;

    /* one PT_LOAD so the table looks like a real one, and one PT_NOTE where the ABI
     * note actually is */
    elf64_phdr_t *load = (elf64_phdr_t *)(g_elf_buf + PHDR0_OFFSET);
    load->p_type = ELF_PT_LOAD;
    load->p_flags = 5U;  /* R | X: the loader will check that a segment is never W|X */
    load->p_offset = 0U;
    load->p_vaddr = 0x400000ULL;
    load->p_memsz = 0x1000ULL;
    load->p_filesz = 0x1000ULL;
    load->p_align = 0x1000ULL;

    elf64_phdr_t *note_ph = (elf64_phdr_t *)(g_elf_buf + PHDR1_OFFSET);
    note_ph->p_type = ELF_PT_NOTE;
    note_ph->p_offset = NOTE_OFFSET;
    note_ph->p_filesz = NOTE_BYTES;
    note_ph->p_align = 4U;

    elf64_note_t *note = (elf64_note_t *)(g_elf_buf + NOTE_OFFSET);
    note->namesz = ELF_NOTE_NAMESZ;
    note->descsz = (uint32_t)sizeof(geos_abi_note_t);
    note->type = ELF_NOTE_GEOS_ABI;

    uint8_t *name = (uint8_t *)note + ELF_NOTE_SIZE;
    name[0] = 'G';
    name[1] = 'E';
    name[2] = 'O';
    name[3] = 'S';
    name[4] = 0U;

    geos_abi_note_t *abi =
        (geos_abi_note_t *)((uint8_t *)note + ELF_NOTE_SIZE + ELF_NOTE_NAME_PAD);
    abi->magic = GEOS_ABI_MAGIC;
    abi->abi_version = GEOS_ABI_VERSION;
    abi->pointer_size = GEOS_ABI_POINTER_SIZE;
    abi->reserved = 0U;
}

/* every status is stored the same way, so the report is a number per line and the
 * test compares constants of the ABI rather than prose */
static void record(uint32_t slot, geos_status_t status)
{
    g_elf_report[slot] = (uint64_t)(int64_t)status;
}

void demo_elf_run(void);

void demo_elf_run(void)
{
    serial_init(SERIAL_COM1);
    serial_write("elf start\r\n");

    elf64_header_t *h = (elf64_header_t *)g_elf_buf;
    uint32_t version = 0U;

    /* ---- F-073: identity, then the table it announces */
    build_elf();
    record(R_OK, elf_validate(h, ELF_BUF_SIZE));

    g_elf_buf[0] = 0U;
    record(R_MAGIC, elf_validate(h, ELF_BUF_SIZE));
    g_elf_buf[0] = 0x7FU;

    g_elf_buf[ELF_EI_CLASS] = 1U;  /* a 32-bit file */
    record(R_CLASS, elf_validate(h, ELF_BUF_SIZE));
    g_elf_buf[ELF_EI_CLASS] = ELF_CLASS_64;

    h->e_machine = 0x28U;  /* ARM, to name the most plausible wrong answer */
    record(R_MACHINE, elf_validate(h, ELF_BUF_SIZE));
    h->e_machine = ELF_EM_X86_64;

    h->e_type = 3U;  /* ET_DYN: this kernel does not relocate */
    record(R_TYPE, elf_validate(h, ELF_BUF_SIZE));
    h->e_type = ELF_ET_EXEC;

    /* one byte short of a header: the size has to be refused before the fields are */
    record(R_SMALL, elf_validate(h, ELF_HEADER_SIZE - 1U));

    h->e_phoff = 0xF00U;
    record(R_PHOFF, elf_validate(h, ELF_BUF_SIZE));
    h->e_phoff = PHDR0_OFFSET;

    h->e_phnum = 0xFFFFU;  /* the table would wrap the buffer by far */
    record(R_PHNUM, elf_validate(h, ELF_BUF_SIZE));
    h->e_phnum = 2U;

    /* ---- F-074: the ABI the file was built against */
    record(R_ABI, elf_read_abi_note(h, &version));
    g_elf_report[R_VER] = version;

    geos_abi_note_t *abi = (geos_abi_note_t *)(g_elf_buf + NOTE_OFFSET + ELF_NOTE_SIZE +
                                               ELF_NOTE_NAME_PAD);

    abi->magic = 0xDEADBEEFU;
    record(R_ABI_MAGIC, elf_read_abi_note(h, &version));
    abi->magic = GEOS_ABI_MAGIC;

    abi->abi_version = GEOS_ABI_VERSION + 1U;
    record(R_ABI_VER, elf_read_abi_note(h, &version));
    abi->abi_version = GEOS_ABI_VERSION;

    abi->pointer_size = 4U;
    record(R_ABI_PTR, elf_read_abi_note(h, &version));
    abi->pointer_size = GEOS_ABI_POINTER_SIZE;

    /* a well formed file whose note is simply not there is still not runnable */
    elf64_phdr_t *note_ph = (elf64_phdr_t *)(g_elf_buf + PHDR1_OFFSET);
    uint32_t saved_type = note_ph->p_type;
    note_ph->p_type = ELF_PT_LOAD;
    record(R_NO_NOTE, elf_read_abi_note(h, &version));
    note_ph->p_type = saved_type;

    record(R_NULL_HDR, elf_validate(0, ELF_BUF_SIZE));
    record(R_NULL_OUT, elf_read_abi_note(h, 0));

    g_elf_report[R_CLEAN] = 1U;

    static const char *const labels[] = {
        "ok ",         "magic ",    "class ",    "machine ",    "type ",
        "small ",      "phoff ",    "phnum ",    "abi ",        "ver ",
        "abimag ",     "abiver ",   "abptr ",    "nonote ",     "nulhdr ",
        "nulout ",     "clean "
    };

    for (uint32_t i = 0; i < (uint32_t)(sizeof(labels) / sizeof(labels[0])); i++) {
        serial_write(labels[i]);

        /* the statuses are signed and negative, printed as the two's complement word so
         * the test can compare a single constant per case */
        serial_write_hex(g_elf_report[i]);
        serial_write("\r\n");
    }
}

#else

/* the demo only exists in a test image; this keeps the translation unit non-empty for
 * every other build without defining anything the linker could pull in by accident */
typedef int elf_demo_not_built_t;

#endif /* ELF_DEMO */
