/* The demo of F-075 to F-081: an image loaded, a process born from it, two threads, and
 * a round trip that only happens if block, wake and exit are all three real.
 *
 * What each key is the evidence of:
 *
 *   - elf_load reports GEO_OK, and the pages it claims exist: the code page's entry
 *     carries USER and not RW or NX, the data page's carries USER and RW and NX, the
 *     byte copied out of the file is the byte the file had, the .bss tail is zero, the
 *     page under the stack is absent, and the top of the stack is present and writable.
 *   - process_create returns a process the registry holds, with a space of its own.
 *   - thread_create twice gives two threads on the process list, both READY.
 *   - thread_block on the demo's own thread saves the boot stack frame and switches to
 *     the second thread; that thread wakes the blocked one and exits; the switch back
 *     lands *inside thread_block*, and the demo continues after the call. One key,
 *     `back`, printed after it, is the whole proof: nothing but a real context switch
 *     can make it appear.
 *   - process_exit empties the registry and gives the space back, which the ASID
 *     counter shows.
 *
 * The demo runs on the boot stack and has no timer, so this file is the only code that
 * ever runs a different thread. The consequence is stated rather than hidden: the
 * blocked thread's saved context holds the boot stack, not the stack thread_create
 * allocated for it. With no syscall in the demo nothing reads TSS.rsp0, so the exchange
 * costs nothing here; a real thread runs on its own stack. */

#ifdef EXEC_DEMO

#include <stdint.h>

#include "cpu_local.h"
#include "elf_loader.h"
#include "gdt_tss.h"
#include "idt.h"
#include "kernel/kernel_main.h"
#include "kernel/port.h"
#include "pmm.h"
#include "process.h"
#include "runqueue.h"
#include "scheduler.h"
#include "serial.h"
#include "thread.h"
#include "vmm.h"

/* two addresses inside the image, below USER_ADDR_MAX and page aligned: one segment
 * read-execute, one read-write, so that the two rights are distinguishable in the page
 * tables and not merely in the program header */
#define DEMO_CODE_VADDR 0x400000ULL
#define DEMO_DATA_VADDR 0x401000ULL
#define DEMO_ELF_SIZE   1024U

static uint8_t g_demo_elf[DEMO_ELF_SIZE] __attribute__((aligned(16)));
static wait_queue_t g_demo_wait;
static thread_t *g_demo_blocked;

static void demo_key(const char *key, uint64_t value)
{
    serial_write(key);
    serial_write(" ");
    serial_write_hex(value);
    serial_write("\n");
}

static void demo_zero(void *block, uint64_t size)
{
    uint8_t *bytes = (uint8_t *)block;

    for (uint64_t i = 0; i < size; i++) {
        bytes[i] = 0U;
    }
}

/* one walk, two answers: the leaf entry of `virt` in `space`, or null when the walk
 * meets something absent. The tables are physical and read through the direct map,
 * which is the only way to look at a space this CPU is not switched to. */
static uint64_t *demo_leaf(address_space_t *space, uint64_t virt, int *is_huge)
{
    uint64_t *table = (uint64_t *)(DIRECT_MAP_BASE + space->root_phys);
    uint64_t shifts[3] = {39U, 30U, 21U};

    *is_huge = 0;

    for (int level = 0; level < 3; level++) {
        uint64_t index = (virt >> shifts[level]) & (PML4E_COUNT - 1ULL);
        uint64_t entry = table[index];

        if ((entry & PG_PRESENT) == 0U) {
            return 0;
        }

        if ((entry & PG_HUGE) != 0U) {
            *is_huge = 1;
            return &table[index];
        }

        table = (uint64_t *)(DIRECT_MAP_BASE + (entry & PG_ADDR_MASK));
    }

    return &table[(virt >> 12) & (PML4E_COUNT - 1ULL)];
}

/* a minimal but real image: three program headers, one note, one read-execute segment
 * carrying sixteen recognisable bytes, one read-write segment whose memory is a page
 * while its file is one word -- the case that tells zeroing from copying */
static uint64_t demo_build_elf(void)
{
    demo_zero(g_demo_elf, DEMO_ELF_SIZE);

    elf64_header_t *header = (elf64_header_t *)g_demo_elf;

    header->e_ident[0] = 0x7FU;
    header->e_ident[1] = 'E';
    header->e_ident[2] = 'L';
    header->e_ident[3] = 'F';
    header->e_ident[ELF_EI_CLASS] = ELF_CLASS_64;
    header->e_ident[ELF_EI_DATA] = ELF_DATA_LSB;
    header->e_ident[ELF_EI_VERSION] = ELF_EV_CURRENT;
    header->e_type = ELF_ET_EXEC;
    header->e_machine = ELF_EM_X86_64;
    header->e_version = ELF_EV_CURRENT;
    header->e_entry = DEMO_CODE_VADDR;
    header->e_ehsize = ELF_HEADER_SIZE;
    header->e_phentsize = ELF_PHDR_SIZE;
    header->e_phnum = 3U;
    header->e_phoff = ELF_HEADER_SIZE;

    elf64_phdr_t *ph = (elf64_phdr_t *)(g_demo_elf + ELF_HEADER_SIZE);

    uint64_t note_off = ELF_HEADER_SIZE + 3U * ELF_PHDR_SIZE;
    uint64_t note_size = ELF_NOTE_SIZE + ELF_NOTE_NAME_PAD + 16U;
    uint64_t code_off = note_off + note_size;
    uint64_t data_off = code_off + 16U;

    /* PT_NOTE: the ABI promise, so that elf_read_abi_note has something to answer */
    ph[0].p_type = ELF_PT_NOTE;
    ph[0].p_offset = note_off;
    ph[0].p_filesz = note_size;
    ph[0].p_memsz = note_size;
    ph[0].p_align = 4U;

    elf64_note_t *note = (elf64_note_t *)(g_demo_elf + note_off);

    note->namesz = ELF_NOTE_NAMESZ;
    note->descsz = 16U;
    note->type = ELF_NOTE_GEOS_ABI;

    uint8_t *note_name = g_demo_elf + note_off + ELF_NOTE_SIZE;
    const char *name = ELF_NOTE_NAME;

    for (uint64_t i = 0; i < ELF_NOTE_NAMESZ; i++) {
        note_name[i] = (uint8_t)name[i];
    }

    /* the descriptor is written field by field, in the order abi_version.h declares it:
     * magic, version, pointer size, then the reserved word */
    uint32_t *desc = (uint32_t *)(note_name + ELF_NOTE_NAME_PAD);

    desc[0] = 0x47454F53U;  /* GEOS */
    desc[1] = 1U;           /* abi_version */
    desc[2] = 8U;           /* pointer_size */
    desc[3] = 0U;           /* reserved */

    /* PT_LOAD, read and execute: sixteen bytes, the first of which is a marker */
    ph[1].p_type = ELF_PT_LOAD;
    ph[1].p_flags = ELF_PF_R | ELF_PF_X;
    ph[1].p_offset = code_off;
    ph[1].p_vaddr = DEMO_CODE_VADDR;
    ph[1].p_paddr = DEMO_CODE_VADDR;
    ph[1].p_filesz = 16U;
    ph[1].p_memsz = 16U;
    ph[1].p_align = PAGE_SIZE;

    for (uint64_t i = 0; i < 16U; i++) {
        g_demo_elf[code_off + i] = (uint8_t)(0xA0U + i);
    }

    /* PT_LOAD, read and write: one word of file, a whole page of memory */
    ph[2].p_type = ELF_PT_LOAD;
    ph[2].p_flags = ELF_PF_R | ELF_PF_W;
    ph[2].p_offset = data_off;
    ph[2].p_vaddr = DEMO_DATA_VADDR;
    ph[2].p_paddr = DEMO_DATA_VADDR;
    ph[2].p_filesz = 8U;
    ph[2].p_memsz = PAGE_SIZE;
    ph[2].p_align = PAGE_SIZE;

    for (uint64_t i = 0; i < 8U; i++) {
        g_demo_elf[data_off + i] = (uint8_t)(0xB0U + i);
    }

    return data_off + 8U;
}

/* The first thread never starts from its own context: the demo's own frame is saved
 * into it, so its entry would only run if the round trip failed. It says so. */
static void demo_first_thread(void)
{
    demo_key("wrong", 1U);
    thread_exit();
}

/* the second thread. Its two lines are the round trip: wake the blocked one while this
 * one is still running, then leave the CPU, so that whatever the scheduler picks next
 * is the thread just woken. */
static void demo_second_thread(void)
{
    thread_wake(g_demo_blocked);

    demo_key("woken", g_demo_blocked->state);

    thread_exit();
}

void demo_exec_run(void)
{
    /* the same prefix every demo uses, in the same order: the earlier ones are what make
     * the later ones possible, and a demo without the TSS would fault on its first
     * switch with a message nobody could read */
    serial_init(0x3F8);
    cpu_local_init(0);
    gdt_init();
    tss_init(0);
    idt_init();

    pmm_init(kernel_boot_info);
    vmm_init();
    scheduler_init(0);

    /* ASIDs in use before the image has a space, so that the last key is about this
     * demo's space and not about whatever else the kernel had mapped */
    uint32_t asid_before = g_asid_live;

    /* ---- F-075: the image becomes memory ---- */
    uint64_t elf_size = demo_build_elf();

    address_space_t *space = vmm_new_space();
    uint64_t entry = 0;
    uint64_t user_rsp = 0;

    geos_status_t status = elf_load(space, (const elf64_header_t *)g_demo_elf, elf_size,
                                    &entry, &user_rsp);

    demo_key("load", (uint64_t)(int64_t)status);
    demo_key("entry", entry);
    demo_key("rsp", user_rsp);

    int huge = 0;
    uint64_t *code = demo_leaf(space, DEMO_CODE_VADDR, &huge);
    uint64_t *data = demo_leaf(space, DEMO_DATA_VADDR, &huge);
    uint64_t *guard = demo_leaf(space, USER_STACK_TOP - USER_STACK_SIZE - PAGE_SIZE, &huge);
    uint64_t *stack = demo_leaf(space, USER_STACK_TOP - PAGE_SIZE, &huge);

    if (code == 0 || data == 0 || stack == 0) {
        demo_key("missing", 1U);
        demo_key("clean", 0U);
        return;
    }

    /* the two rights, asked for separately: USER on both, RW and NX only where the
     * segment asked for them */
    demo_key("code", *code & (PG_USER | PG_RW | PG_NX));
    demo_key("data", *data & (PG_USER | PG_RW | PG_NX));

    /* the bytes: the marker the file had, and a zero the file never carried */
    const uint8_t *code_bytes = (const uint8_t *)(DIRECT_MAP_BASE + (*code & PG_ADDR_MASK));
    const uint8_t *data_bytes = (const uint8_t *)(DIRECT_MAP_BASE + (*data & PG_ADDR_MASK));

    demo_key("copied", code_bytes[0]);
    demo_key("bss", data_bytes[PAGE_SIZE - 1U]);

    demo_key("guard", guard == 0 ? 1U : 0U);
    demo_key("stack", *stack & (PG_PRESENT | PG_USER | PG_RW));

    /* ---- F-076: the process ---- */
    process_t *process = process_create(entry);

    if (process == 0) {
        demo_key("proc", 0U);
        demo_key("clean", 0U);
        return;
    }

    /* the space the image went into becomes the process's, so that process_exit is the
     * one that frees it; the space process_create made for itself is given back here */
    vmm_destroy_space(process->space);
    process->space = space;

    demo_key("proc", process->pid);
    demo_key("ptable", g_process_count);

    /* ---- F-078: two threads ---- */
    /* F-153 gave thread_create a user entry path, but it needs a user stack the caller
     * names, and this demo has none to give: asking for the image's entry with a zero
     * stack_top is still refused, and that refusal is what the key reports. Both threads
     * therefore get kernel entries; `first` is the one whose context the demo's own frame
     * will overwrite, so its entry is never run. */
    thread_t *user_entry = thread_create(process, entry, 0, PRIO_NORMAL);
    demo_key("userrefused", user_entry == 0 ? 1U : 0U);

    thread_t *first = thread_create(process, (uint64_t)(uintptr_t)demo_first_thread, 0,
                                    PRIO_NORMAL);
    thread_t *second = thread_create(process, (uint64_t)(uintptr_t)demo_second_thread, 0,
                                     PRIO_NORMAL);

    demo_key("threads", process->thread_count);
    demo_key("t1", first == 0 ? 0U : 1U);
    demo_key("t2", second == 0 ? 0U : 1U);
    demo_key("first", first == 0 ? 0U : first->state);
    demo_key("second", second == 0 ? 0U : second->state);

    if (first == 0 || second == 0) {
        demo_key("clean", 0U);
        return;
    }

    cpu_local_t *me = cpu_current();
    uint64_t boot_current = me->current;

    /* thread_create queues what it creates, and the thread that is about to block must
     * not be on a queue while it waits: a BLOCKED thread in a runqueue would be picked
     * and resumed on a context that is not its own. FIFO within one priority, so the
     * first created is the first popped; the key says whether that held. */
    thread_t *popped = runqueue_pop_highest(&g_runqueues[me->cpu_index]);

    demo_key("dequeue", popped == first ? 1U : 0U);

    /* the demo's own execution becomes the blocked thread: cpu_local is pointed at a
     * descriptor whose context is about to hold this stack */
    g_demo_blocked = first;
    me->current = (uint64_t)(uintptr_t)first;
    first->state = THREAD_READY;

    preempt_disable();

    demo_key("before", first->state);

    /* from here the demo is no longer the running thread: this call saves the frame,
     * switches to the second thread, and returns only once that thread has woken this
     * one and exited */
    thread_block(&g_demo_wait);

    /* the proof. Reached only through a wake, a pick and a switch back. */
    demo_key("back", first->state);
    demo_key("zombie", second->state);
    demo_key("waited", g_demo_wait.count);

    preempt_enable();

    /* ---- F-077: the process goes ---- */
    process_exit(0);

    me->current = boot_current;

    demo_key("ptableafter", g_process_count);
    demo_key("spaces", g_asid_live == asid_before ? 1U : 0U);
    demo_key("clean", status == GEO_OK ? 1U : 0U);
}

#else

typedef int exec_demo_not_built_t;

#endif /* EXEC_DEMO */
