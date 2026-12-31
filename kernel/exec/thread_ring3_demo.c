/* The demo of F-153: a thread created by thread_create that starts, by itself, at CPL 3.
 *
 * The proof is a page fault and nothing else. The user program is ten bytes long and its
 * only instruction reads an address the process never mapped, so the machine stops it
 * with a #PF whose frame carries the CS the code actually ran with. 0x23 is Ring 3; 0x08
 * would mean the trampoline never fired and the kernel executed user memory. The RIP in
 * that frame is the entry point thread_create was given, which is the second half of the
 * same statement: not only at CPL 3, but at the address the caller asked for.
 *
 * What each key is the evidence of:
 *
 *   - `uok` and `ursp`: thread_create accepted a user entry and a user stack, where F-078
 *     used to refuse both, and stored the stack where the trampoline reads it.
 *   - `kbad`, `ubad`, `unalign`: the three refusals that keep a bad stack from becoming a
 *     fault much later -- a kernel thread naming a user stack, a user thread naming none,
 *     and a user stack off the 16 byte grid.
 *   - `pop`: the descriptor whose context the demo's own frame is about to occupy is the
 *     one the runqueue hands out first, so the blocked thread is not also queued.
 *   - `back`: printed after thread_block returns. Nothing but a real switch out and a real
 *     switch back can make it appear.
 *   - `pf`, `cs`, `rip`, `err`: the trap that came from the user program.
 *   - `zombie`: the faulting thread ended through thread_exit, so it is never picked again.
 *
 * The demo switches the address space itself, before the switch, because no unit of
 * section 5 owns that write yet: scheduler_switch moves the stack, TSS.rsp0 and
 * cpu_local, and PC-13 lists exactly those five. Loading CR3 per thread is a gap, named
 * here rather than papered over, and it is why the demo switches to the process's space
 * by hand and back to the kernel's afterwards. */

#ifdef THREAD3_DEMO

#include <stdint.h>

#include "cpu_local.h"
#include "gdt_tss.h"
#include "idt.h"
#include "isr.h"
#include "kernel/kernel_main.h"
#include "kernel/port.h"
#include "pmm.h"
#include "process.h"
#include "runqueue.h"
#include "scheduler.h"
#include "serial.h"
#include "thread.h"
#include "vmm.h"

/* three user pages: the code the trampoline jumps to, the stack it is given, and an
 * address that is deliberately left unmapped so that the first instruction faults */
#define DEMO_R3_CODE   0x400000ULL
#define DEMO_R3_STACK  0x600000ULL
#define DEMO_R3_TOP    0x601000ULL
#define DEMO_R3_FAULT  0x700000ULL

/* the bytes assembled into .rodata by transition.asm under the same switch */
extern const uint8_t demo_ring3_stub_start[];
extern const uint8_t demo_ring3_stub_len[];

static wait_queue_t g_demo_wait;
static thread_t *g_demo_blocked;

static uint64_t g_pf_count;
static uint64_t g_pf_cs;
static uint64_t g_pf_rip;
static uint64_t g_pf_err;

static void demo_key(const char *key, uint64_t value)
{
    serial_write(key);
    serial_write(" ");
    serial_write_hex(value);
    serial_write("\n");
}

static void demo_zero(void *block, uint64_t size)
{
    volatile uint8_t *bytes = (volatile uint8_t *)block;

    for (uint64_t i = 0; i < size; i++) {
        bytes[i] = 0U;
    }
}

/* the frame this handler is given was built by the CPU on the transition from Ring 3,
 * which is exactly why its cs is worth reading: nothing in this kernel had a choice
 * about that value. Waking the blocked thread and exiting is the whole recovery -- the
 * demo has nothing to resume into the faulting instruction. */
static void demo_pf(interrupt_frame_t *frame)
{
    g_pf_count++;
    g_pf_cs = frame->cs;
    g_pf_rip = frame->rip;
    g_pf_err = frame->error_code;

    thread_wake(g_demo_blocked);
    thread_exit();
}

/* the descriptor the demo's own frame moves into. Its entry is never run; it exists so
 * that the blocked side has a thread_t to be saved into, as F-078's demo already does. */
static void demo_holder_thread(void)
{
    demo_key("wrong", 1U);
    thread_exit();
}

void demo_thread_ring3_run(void)
{
    serial_init(0x3F8);
    cpu_local_init(0);
    gdt_init();
    tss_init(0);
    idt_init();

    pmm_init(kernel_boot_info);
    vmm_init();
    scheduler_init(0);

    /* vector 14 is claimed before any user code exists: a #PF that arrives with no
     * handler parks the machine, and the first one here is expected */
    demo_key("isr", isr_register(0x0EU, demo_pf) == GEO_OK ? 1U : 0U);

    process_t *process = process_create(DEMO_R3_CODE);

    if (process == 0) {
        demo_key("proc", 0U);
        demo_key("clean", 0U);
        return;
    }

    phys_addr_t code_phys = pmm_alloc_frame();
    phys_addr_t stack_phys = pmm_alloc_frame();

    if (code_phys == 0U || stack_phys == 0U) {
        demo_key("frames", 0U);
        demo_key("clean", 0U);
        return;
    }

    uint8_t *code = (uint8_t *)(uintptr_t)(DIRECT_MAP_BASE + code_phys);
    uint64_t stub_len = (uint64_t)(uintptr_t)demo_ring3_stub_len;

    for (uint64_t i = 0; i < stub_len; i++) {
        code[i] = demo_ring3_stub_start[i];
    }

    demo_zero((void *)(uintptr_t)(DIRECT_MAP_BASE + stack_phys), PAGE_SIZE);

    /* code is readable and executable and never writable, the stack the other way round:
     * the same split the image loader makes, and it is what makes the fault at the end a
     * fault at all -- a writable code page would still not map 0x700000 */
    demo_key("cmap", vmm_map(process->space, DEMO_R3_CODE, code_phys,
                             VMM_READ | VMM_EXEC | VMM_USER));
    demo_key("smap", vmm_map(process->space, DEMO_R3_STACK, stack_phys,
                             VMM_READ | VMM_WRITE | VMM_USER));

    /* the three refusals first, while nothing is running: each is a number this unit
     * argues about, and a thread started with a bad stack would fault somewhere the
     * cause is no longer visible */
    demo_key("kbad", thread_create(process, (uint64_t)(uintptr_t)demo_holder_thread,
                                  DEMO_R3_TOP, PRIO_NORMAL) == 0 ? 1U : 0U);
    demo_key("ubad", thread_create(process, DEMO_R3_CODE, 0, PRIO_NORMAL) == 0 ? 1U : 0U);
    demo_key("unalign", thread_create(process, DEMO_R3_CODE, DEMO_R3_TOP - 8U,
                                      PRIO_NORMAL) == 0 ? 1U : 0U);

    /* the holder is created first so that FIFO hands it out first: the demo dequeues it
     * and becomes it, and the user thread stays queued for the switch to find */
    thread_t *holder = thread_create(process, (uint64_t)(uintptr_t)demo_holder_thread, 0,
                                     PRIO_NORMAL);
    thread_t *ut = thread_create(process, DEMO_R3_CODE, DEMO_R3_TOP, PRIO_NORMAL);

    demo_key("uok", ut == 0 ? 0U : 1U);
    demo_key("ursp", ut == 0 ? 0U : ut->user_rsp);
    demo_key("urip", ut == 0 ? 0U : ut->context.rip);

    if (holder == 0 || ut == 0) {
        demo_key("clean", 0U);
        return;
    }

    cpu_local_t *me = cpu_current();
    uint64_t boot_current = me->current;

    thread_t *popped = runqueue_pop_highest(&g_runqueues[me->cpu_index]);

    demo_key("pop", popped == holder ? 1U : 0U);

    g_demo_blocked = holder;
    me->current = (uint64_t)(uintptr_t)holder;
    holder->state = THREAD_READY;

    preempt_disable();

    /* the space before the stack: from here every address the user thread will name is
     * translated by the tables this process owns */
    vmm_switch(process->space);

    thread_block(&g_demo_wait);

    /* reached only through the faulting thread's thread_exit: wake, pick, switch back */
    vmm_switch(g_kernel_space);

    demo_key("back", 1U);
    demo_key("pf", g_pf_count);
    demo_key("cs", g_pf_cs);
    demo_key("rip", g_pf_rip);
    demo_key("err", g_pf_err);
    demo_key("zombie", ut->state);

    preempt_enable();

    me->current = boot_current;

    demo_key("clean", (g_pf_count == 1U && g_pf_cs == 0x23U && g_pf_rip == DEMO_R3_CODE &&
                       ut->state == THREAD_ZOMBIE)
                          ? 1U
                          : 0U);
}

#else

typedef int thread_ring3_demo_not_built_t;

#endif /* THREAD3_DEMO */
