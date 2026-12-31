/* The demo of F-091 and F-093: the two calls a game loop makes before it has a frame.
 *
 * One image, two units, because both are handlers in the gate and neither needs a device:
 * the clock is what the loop asks for every frame, and the worker is how the loop gets a
 * second thread at all. F-088 already showed the shape -- a real space, a real user page,
 * a real dispatch -- and this demo follows it rather than inventing a second one.
 *
 * What each key is the evidence of:
 *
 *   - `isr`, `cmap`, `amap`: the fault vector is claimed before any user code exists, the
 *     program is mapped readable and executable, the argument page readable and writable.
 *   - `cok`, `fidx`, `ticks`, `dt2`, `cgpu`, `sc1`, `sc2`, `cpad`: the five fields of the
 *     frame statistics, each against the only thing that could have produced it. `dt2` is
 *     the second call's distance, and nothing but a real TSC makes it positive; `sc2`
 *     against `sc1` is a gate that counted, since only the gate sees every call.
 *   - `cnul`, `cfault`: a null destination is the handler's own refusal, an address the
 *     process does not own is the copy's.
 *   - `rnul` .. `rname`: nine refusals of the argument structure, one per field a caller
 *     can get wrong. They are asked before a worker is created, so a failure here is a
 *     number and not a thread running with a stack nobody checked.
 *   - `ok1`, `tid1`, `run1`: the accepted call, the id it answers with, and where the
 *     kernel put the stack it built -- the first slot below the process's own stack.
 *   - `ok2`, `tid2`, `d12`, `nth`: a second worker, a different stack one guard page
 *     below the first, and both of them on the process's thread list.
 *   - `pf`, `cs`, `rip`, `cr2`, `err`: the worker ran at CPL 3, nine bytes past the entry it
 *     faulted on the read of a page that was never mapped. `cr2` is the load-bearing one:
 *     the program stores to RSP-8 before that read, so a fault at the load means the store
 *     to the stack the kernel just built succeeded.
 *   - `zomp`: the faulting worker ended through thread_exit, so it is never picked again.
 *
 * The demo becomes one of the process's threads before it makes the calls, and that is not
 * a detail: a worker is created in the space of the process that asks, so the asking thread
 * has to belong to one. The boot thread belongs to none, and the handler refuses it -- which
 * is the refusal the holder below exists to keep out of the way.
 *
 * The holder's entry is never run. It exists so that the blocked side has a thread_t to be
 * saved into, exactly as F-078's and F-153's demos already do. */

#ifdef SYSUNIT_DEMO

#include <stdint.h>

#include "cpu.h"
#include "cpu_local.h"
#include "elf_loader.h"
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
#include "syscall_abi.h"
#include "syscall_gateway.h"
#include "thread.h"
#include "uaccess.h"
#include "vmm.h"

/* four user pages: the program, the page its arguments and its statistics travel in, the
 * stack F-075 already gave the process (not mapped here), and an address deliberately left
 * unmapped so that the last instruction of the program faults */
#define DEMO_R3_CODE   0x400000ULL
#define DEMO_ARGS_PAGE 0x480000ULL
#define DEMO_STATS     (DEMO_ARGS_PAGE + 0x400ULL)
#define DEMO_R3_FAULT  0x700000ULL

/* the assembly of the two instructions the whole demo hangs on, spelled out because there
 * is no assembler here: store 0x5A at RSP-8, then load from an address nothing maps */
static const uint8_t DEMO_PROGRAM[] = {
    0x48U, 0xC7U, 0x44U, 0x24U, 0xF8U, 0x5AU, 0x00U, 0x00U, 0x00U, /* mov qword [rsp-8], 0x5A */
    0x48U, 0xA1U, 0x00U, 0x00U, 0x70U, 0x00U, 0x00U, 0x00U, 0x00U, 0x00U, /* mov rax,[0x700000] */
    0x0FU, 0x0BU                                                    /* ud2 */
};

static wait_queue_t g_demo_wait;
static thread_t *g_demo_blocked;

static uint64_t g_pf_count;
static uint64_t g_pf_cs;
static uint64_t g_pf_rip;
static uint64_t g_pf_cr2;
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

/* one user page, zeroed, reachable from Ring 0 through the direct map whatever space is
 * loaded: the argument structure is written through that and not through the user address,
 * which is what keeps every refusal below an honest test of the handler's checks */
static void demo_args(phys_addr_t phys, uint64_t entry, uint32_t size, uint8_t priority,
                      uint8_t affinity, uint8_t name_fill)
{
    geos_thread_args_t args;

    demo_zero(&args, sizeof(args));

    args.entry = entry;
    args.stack_size = size;
    args.priority = priority;
    args.cpu_affinity = affinity;

    if (name_fill != 0U) {
        for (uint64_t i = 0; i < sizeof(args.name); i++) {
            args.name[i] = name_fill;
        }
    } else {
        args.name[0] = 'w';
        args.name[1] = '1';
    }

    volatile uint8_t *bytes = (volatile uint8_t *)(uintptr_t)(DIRECT_MAP_BASE + phys);
    const uint8_t *source = (const uint8_t *)&args;

    for (uint64_t i = 0; i < sizeof(args); i++) {
        bytes[i] = source[i];
    }
}

static thread_t *demo_find(process_t *process, uint64_t tid)
{
    for (thread_t *t = process->threads; t != 0; t = t->process_next) {
        if ((uint64_t)t->tid == tid) {
            return t;
        }
    }

    return 0;
}

/* The frame this handler is given was built by the CPU on the transition from Ring 3, which
 * is why its cs is worth reading; CR2 is not in the frame and has to be asked for.
 *
 * The recovery window comes first, and it has to: claiming vector 14 replaces the dispatcher
 * that would otherwise offer the fault to F-056, and F-056 is what turns a copy into an
 * unmapped destination into GEO_E_FAULT instead of a parked machine. A copy that faults
 * inside the window is not this demo's fault to handle, and the vector is not released until
 * the demo is over -- so the demo hands it back before it counts anything. */
static void demo_pf(interrupt_frame_t *frame)
{
    if (uaccess_pf_recover(frame) != GEO_FALSE) {
        return;
    }

    g_pf_count++;
    g_pf_cs = frame->cs;
    g_pf_rip = frame->rip;
    g_pf_cr2 = read_cr2();
    g_pf_err = frame->error_code;

    thread_wake(g_demo_blocked);
    thread_exit();
}

/* the descriptor the demo's own frame moves into; its entry is never run */
static void demo_holder_thread(void)
{
    demo_key("wrong", 1U);
    thread_exit();
}

void demo_sys_unit_run(void)
{
    serial_init(0x3F8);
    cpu_local_init(0);
    gdt_init();
    tss_init(0);
    idt_init();

    pmm_init(kernel_boot_info);
    vmm_init();
    scheduler_init(0);

    demo_key("isr", isr_register(0x0EU, demo_pf) == GEO_OK ? 1U : 0U);

    syscall_init();

    demo_key("regtc", syscall_register(SYS_THREAD_CREATE, sys_thread_create) == GEO_OK ? 1U : 0U);
    demo_key("regck", syscall_register(SYS_CLOCK, sys_clock) == GEO_OK ? 1U : 0U);

    uint64_t clean = 1U;

    process_t *process = process_create(DEMO_R3_CODE);

    if (process == 0) {
        demo_key("proc", 0U);
        demo_key("clean", 0U);
        return;
    }

    phys_addr_t code_phys = pmm_alloc_frame();
    phys_addr_t args_phys = pmm_alloc_frame();

    if (code_phys == 0U || args_phys == 0U) {
        demo_key("frames", 0U);
        demo_key("clean", 0U);
        return;
    }

    volatile uint8_t *code = (volatile uint8_t *)(uintptr_t)(DIRECT_MAP_BASE + code_phys);

    for (uint64_t i = 0; i < sizeof(DEMO_PROGRAM); i++) {
        code[i] = DEMO_PROGRAM[i];
    }

    demo_zero((void *)(uintptr_t)(DIRECT_MAP_BASE + args_phys), PAGE_SIZE);

    demo_key("cmap", vmm_map(process->space, DEMO_R3_CODE, code_phys,
                             VMM_READ | VMM_EXEC | VMM_USER));
    demo_key("amap", vmm_map(process->space, DEMO_ARGS_PAGE, args_phys,
                             VMM_READ | VMM_WRITE | VMM_USER));

    /* the space before the calls: every user address named below is translated by the
     * tables this process owns, which is the state both handlers are written for */
    vmm_switch(process->space);

    /* ---- F-093: the frame clock ---- */
    syscall_frame_t frame;
    uint64_t out = 0;

    demo_zero(&frame, sizeof(frame));

    frame.number = SYS_CLOCK;
    frame.arg0 = DEMO_STATS;

    demo_key("cok", syscall_dispatch(&frame, &out));

    geos_frame_stats_t *stats =
        (geos_frame_stats_t *)(uintptr_t)(DIRECT_MAP_BASE + args_phys +
                                          (DEMO_STATS - DEMO_ARGS_PAGE));

    demo_key("fidx", stats->frame_index);
    demo_key("ticks", g_ticks);
    demo_key("cgpu", stats->gpu_wait_tsc);
    demo_key("cpad", stats->pad);
    demo_key("sc1", stats->syscalls);

    uint64_t sc1 = stats->syscalls;
    uint64_t fidx = stats->frame_index;

    syscall_dispatch(&frame, &out);

    demo_key("dt2", stats->dt_tsc);
    demo_key("sc2", stats->syscalls);

    if (stats->dt_tsc == 0U || stats->syscalls <= sc1 || stats->gpu_wait_tsc != 0U ||
        stats->pad != 0U) {
        clean = 0U;
    }

    frame.arg0 = 0;

    uint64_t cnul = (uint64_t)syscall_dispatch(&frame, &out);

    demo_key("cnul", cnul);

    if (cnul != (uint64_t)GEO_E_INVAL) {
        clean = 0U;
    }

    frame.arg0 = DEMO_R3_FAULT;

    uint64_t cfault = (uint64_t)syscall_dispatch(&frame, &out);

    demo_key("cfault", cfault);

    if (cfault != (uint64_t)GEO_E_FAULT) {
        clean = 0U;
    }

    /* ---- F-091: the worker ----
     *
     * the holder first, and it is installed as the running thread before a single call is
     * made: the worker is created in the space of the process that asks, and the boot
     * thread belongs to none */
    thread_t *holder = thread_create(process, (uint64_t)(uintptr_t)demo_holder_thread, 0,
                                     PRIO_NORMAL);

    if (holder == 0) {
        demo_key("holder", 0U);
        vmm_switch(g_kernel_space);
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

    uint8_t cpu_index = (uint8_t)me->cpu_index;
    uint64_t refusals = 0U;
    geos_status_t ref = GEO_OK;

    frame.number = SYS_THREAD_CREATE;

    frame.arg0 = 0;

    ref = syscall_dispatch(&frame, &out);
    demo_key("rnul", (uint64_t)ref);

    if (ref != GEO_E_INVAL) {
        refusals++;
    }

    demo_args(args_phys, 0U, PAGE_SIZE, PRIO_NORMAL, cpu_index, 0U);
    frame.arg0 = DEMO_ARGS_PAGE;

    ref = syscall_dispatch(&frame, &out);
    demo_key("re0", (uint64_t)ref);

    if (ref != GEO_E_INVAL) {
        refusals++;
    }

    demo_args(args_phys, KERNEL_BASE + 0x100000ULL, PAGE_SIZE, PRIO_NORMAL, cpu_index, 0U);

    ref = syscall_dispatch(&frame, &out);
    demo_key("rkern", (uint64_t)ref);

    if (ref != GEO_E_INVAL) {
        refusals++;
    }

    demo_args(args_phys, DEMO_R3_CODE, 0U, PRIO_NORMAL, cpu_index, 0U);

    ref = syscall_dispatch(&frame, &out);
    demo_key("rsz0", (uint64_t)ref);

    if (ref != GEO_E_INVAL) {
        refusals++;
    }

    demo_args(args_phys, DEMO_R3_CODE, 0x1800U, PRIO_NORMAL, cpu_index, 0U);

    ref = syscall_dispatch(&frame, &out);
    demo_key("rszu", (uint64_t)ref);

    if (ref != GEO_E_INVAL) {
        refusals++;
    }

    demo_args(args_phys, DEMO_R3_CODE, (uint32_t)(USER_STACK_SIZE + PAGE_SIZE), PRIO_NORMAL,
              cpu_index, 0U);

    ref = syscall_dispatch(&frame, &out);
    demo_key("rszb", (uint64_t)ref);

    if (ref != GEO_E_INVAL) {
        refusals++;
    }

    demo_args(args_phys, DEMO_R3_CODE, PAGE_SIZE, MAX_PRIORITIES, cpu_index, 0U);

    ref = syscall_dispatch(&frame, &out);
    demo_key("rpri", (uint64_t)ref);

    if (ref != GEO_E_INVAL) {
        refusals++;
    }

    demo_args(args_phys, DEMO_R3_CODE, PAGE_SIZE, PRIO_NORMAL, (uint8_t)(cpu_index + 1U), 0U);

    ref = syscall_dispatch(&frame, &out);
    demo_key("rcpu", (uint64_t)ref);

    if (ref != GEO_E_INVAL) {
        refusals++;
    }

    demo_args(args_phys, DEMO_R3_CODE, PAGE_SIZE, PRIO_NORMAL, cpu_index, 'A');

    ref = syscall_dispatch(&frame, &out);
    demo_key("rname", (uint64_t)ref);

    if (ref != GEO_E_INVAL) {
        refusals++;
    }

    if (refusals != 0U) {
        clean = 0U;
    }

    /* ---- the call that works ---- */
    demo_args(args_phys, DEMO_R3_CODE, (uint32_t)USER_STACK_SIZE, PRIO_NORMAL, cpu_index, 0U);
    frame.arg0 = DEMO_ARGS_PAGE;
    out = 0;

    demo_key("ok1", syscall_dispatch(&frame, &out));

    uint64_t tid1 = out;
    thread_t *worker1 = demo_find(process, tid1);

    demo_key("tid1", tid1);
    demo_key("run1", worker1 == 0 ? 0U : worker1->user_rsp);

    if (worker1 == 0 || worker1->user_rsp != USER_THREAD_STACK_BASE) {
        clean = 0U;
    }

    preempt_disable();

    thread_block(&g_demo_wait);

    /* reached only through the faulting worker's thread_exit: wake, pick, switch back */
    demo_key("back", 1U);
    demo_key("pf", g_pf_count);
    demo_key("cs", g_pf_cs);
    demo_key("rip", g_pf_rip);
    demo_key("cr2", g_pf_cr2);
    demo_key("err", g_pf_err);
    demo_key("zomp", worker1 == 0 ? 0U : worker1->state);

    if (g_pf_count != 1U || g_pf_cs != 0x23U || g_pf_rip != DEMO_R3_CODE + 9U ||
        g_pf_cr2 != DEMO_R3_FAULT) {
        clean = 0U;
    }

    if (worker1 == 0 || worker1->state != THREAD_ZOMBIE) {
        clean = 0U;
    }

    /* ---- the second worker: the cursor has to have moved ---- */
    demo_args(args_phys, DEMO_R3_CODE, 8192U, PRIO_NORMAL, cpu_index, 0U);
    frame.arg0 = DEMO_ARGS_PAGE;
    out = 0;

    demo_key("ok2", syscall_dispatch(&frame, &out));

    uint64_t tid2 = out;
    thread_t *worker2 = demo_find(process, tid2);

    demo_key("tid2", tid2);
    demo_key("d12", (worker1 == 0 || worker2 == 0) ? 0U : (worker1->user_rsp - worker2->user_rsp));
    demo_key("nth", process->thread_count);

    if (worker2 == 0 || tid2 == tid1 || process->thread_count != 3U) {
        clean = 0U;
    }

    if (worker2 != 0 &&
        worker2->user_rsp != USER_THREAD_STACK_BASE - USER_STACK_SIZE - USER_STACK_GUARD) {
        clean = 0U;
    }

    /* back to the kernel's own tables before preemption returns: the work that follows
     * belongs to no process, and the space it borrowed goes back with the process */
    vmm_switch(g_kernel_space);
    preempt_enable();

    me->current = boot_current;

    if (g_ticks - fidx > 1U) {
        clean = 0U;
    }

    demo_key("clean", clean);
}

#else

typedef int sys_unit_demo_not_built_t;

#endif /* SYSUNIT_DEMO */
