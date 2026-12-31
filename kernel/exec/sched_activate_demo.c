/* The demo of F-154: the address space of the thread that is about to run, loaded by the
 * scheduler instead of by the caller.
 *
 * The unit is small and the failure it prevents is silent, so the demo is built around one
 * discriminator rather than around a report: two processes map the same virtual address
 * 0x400000 for their own code and must not see each other's. A's program reads 0x500000,
 * which only A maps, stores what it read at 0x510000, then reads 0x520000, which nobody
 * maps. B's program reads 0x500000 at once, and B maps nothing there. So:
 *
 *   - B taking a #PF with CR2 = 0x500000 and RIP on its first instruction says B ran on B's
 *     tables: with A's tables loaded the read would have succeeded and no fault would exist.
 *   - A reaching 0x400014 and leaving 0x41414141 in its page says A ran on A's tables: with
 *     the kernel's or B's tables the fetch of 0x400000 would have faulted first.
 *
 * Neither half can be arranged by the demo's own hand: from the first run on, the only code
 * that changes CR3 is scheduler_activate. The three `sw` keys are the bookkeeping side, read
 * straight out of CR3, and `kroot` is the rule for a thread that has no process.
 *
 * The demo's own frame moves into a holder descriptor, as F-078's and F-153's do: a blocked
 * thread must not be on a queue, and the thread that blocks must not be one of the two being
 * tested. The holder is created third and taken out of the queue by name for that reason. */

#ifdef SCHEDACT_DEMO

#include <stdint.h>

#include "cpu.h"
#include "cpu_local.h"
#include "gdt_tss.h"
#include "heap.h"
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

#define DEMO_ACT_CODE    0x400000ULL
#define DEMO_ACT_SEEN    0x500000ULL
#define DEMO_ACT_STORE   0x510000ULL
#define DEMO_ACT_FAULT_A 0x520000ULL
#define DEMO_ACT_STACK   0x600000ULL
#define DEMO_ACT_TOP     0x601000ULL

/* a value no zeroed frame and no leftover can produce by accident */
#define DEMO_ACT_MAGIC 0x41414141ULL

/* where A's third instruction sits: two eight byte moves, the form nasm picks for a mov to
 * or from memory with a 32 bit displacement (`48 8B 04 25` and `48 89 04 25` plus the
 * address). Written down so that a change in either encoding makes this test complain
 * instead of pass -- it did once already, when the moffs64 form was assumed. */
#define DEMO_ACT_A_FAULT_RIP (DEMO_ACT_CODE + 16ULL)

extern const uint8_t demo_act_stub_a_start[];
extern const uint8_t demo_act_stub_a_len[];
extern const uint8_t demo_act_stub_b_start[];
extern const uint8_t demo_act_stub_b_len[];

static wait_queue_t g_act_wait;
static thread_t *g_act_blocked;
static phys_addr_t g_act_store_phys;

static uint64_t g_act_pf_count;
static uint64_t g_act_pf_cs;
static uint64_t g_act_pf_rip;
static uint64_t g_act_pf_cr2;

static void act_key(const char *key, uint64_t value)
{
    serial_write(key);
    serial_write(" ");
    serial_write_hex(value);
    serial_write("\n");
}

static void act_zero(void *block, uint64_t size)
{
    volatile uint8_t *bytes = (volatile uint8_t *)block;

    for (uint64_t i = 0; i < size; i++) {
        bytes[i] = 0U;
    }
}

static void act_pf(interrupt_frame_t *frame)
{
    g_act_pf_count++;
    g_act_pf_cs = frame->cs;
    g_act_pf_rip = frame->rip;

    /* CR2 is the address that faulted. It is the difference between "B never mapped
     * 0x500000" and "B mapped it and something else went wrong", and only the first is the
     * result this test claims. */
    g_act_pf_cr2 = read_cr2();

    /* the holder is the only thread that ever waits here, so waking it is unconditional
     * once it is blocked; the faulting thread then leaves the CPU through thread_exit,
     * which is also what runs scheduler_activate for the thread it swears in */
    if (g_act_blocked != 0 && g_act_blocked->state == THREAD_BLOCKED) {
        thread_wake(g_act_blocked);
    }

    thread_exit();
}

static void act_holder(void)
{
    act_key("wrong", 1U);
    thread_exit();
}

/* one frame of user memory, filled with `fill` or zeroed, mapped at `virt`, its physical
 * address handed back so that the demo can read the result through the direct map */
static geos_status_t act_map(address_space_t *space, uint64_t virt, uint64_t fill,
                             page_flags_t flags, phys_addr_t *out)
{
    phys_addr_t phys = pmm_alloc_frame();

    if (phys == 0U) {
        return GEO_E_NOMEM;
    }

    uint64_t *page = (uint64_t *)(uintptr_t)(DIRECT_MAP_BASE + phys);

    if (fill != 0U) {
        for (uint64_t i = 0; i < PAGE_SIZE / sizeof(uint64_t); i++) {
            page[i] = fill;
        }
    } else {
        act_zero(page, PAGE_SIZE);
    }

    if (out != 0) {
        *out = phys;
    }

    return vmm_map(space, virt, phys, flags);
}

/* a user code page, filled from the .rodata the assembler built */
static geos_status_t act_code(address_space_t *space, const uint8_t *stub, uint64_t len)
{
    phys_addr_t phys = pmm_alloc_frame();

    if (phys == 0U) {
        return GEO_E_NOMEM;
    }

    uint8_t *page = (uint8_t *)(uintptr_t)(DIRECT_MAP_BASE + phys);

    act_zero(page, PAGE_SIZE);

    for (uint64_t i = 0; i < len; i++) {
        page[i] = stub[i];
    }

    return vmm_map(space, DEMO_ACT_CODE, phys, VMM_READ | VMM_EXEC | VMM_USER);
}

static uint64_t act_root(address_space_t *space)
{
    return space == 0 ? 0U : (space->root_phys & PG_ADDR_MASK);
}

static uint64_t act_current_root(void)
{
    return read_cr3() & PG_ADDR_MASK;
}

/* runs the thread at the head of the queue and comes back once it has faulted and exited:
 * the demo's own frame goes into the holder, which is on no queue while it waits */
static void act_run_next(thread_t *holder, cpu_local_t *me)
{
    g_act_pf_count = 0U;
    g_act_pf_cs = 0U;
    g_act_pf_rip = 0U;
    g_act_pf_cr2 = 0U;

    g_act_blocked = holder;
    me->current = (uint64_t)(uintptr_t)holder;
    holder->state = THREAD_READY;

    preempt_disable();

    thread_block(&g_act_wait);

    preempt_enable();
}

void demo_sched_activate_run(void)
{
    serial_init(0x3F8);
    cpu_local_init(0);
    gdt_init();
    tss_init(0);
    idt_init();

    pmm_init(kernel_boot_info);
    vmm_init();
    scheduler_init(0);

    act_key("isr", isr_register(0x0EU, act_pf) == GEO_OK ? 1U : 0U);

    process_t *a = process_create(DEMO_ACT_CODE);
    process_t *b = process_create(DEMO_ACT_CODE);

    if (a == 0 || b == 0) {
        act_key("procs", 0U);
        act_key("clean", 0U);
        return;
    }

    /* the two spaces have to be different roots, or nothing below distinguishes anything */
    act_key("distinct", act_root(a->space) != act_root(b->space) ? 1U : 0U);

    /* A sees everything, B sees only its own code and stack: that difference is the test */
    geos_status_t a_code = act_code(a->space, demo_act_stub_a_start,
                                    (uint64_t)(uintptr_t)demo_act_stub_a_len);
    geos_status_t a_seen = act_map(a->space, DEMO_ACT_SEEN, DEMO_ACT_MAGIC,
                                   VMM_READ | VMM_USER, 0);
    geos_status_t a_store = act_map(a->space, DEMO_ACT_STORE, 0U,
                                    VMM_READ | VMM_WRITE | VMM_USER, &g_act_store_phys);
    geos_status_t a_stack = act_map(a->space, DEMO_ACT_STACK, 0U,
                                    VMM_READ | VMM_WRITE | VMM_USER, 0);

    geos_status_t b_code = act_code(b->space, demo_act_stub_b_start,
                                    (uint64_t)(uintptr_t)demo_act_stub_b_len);
    geos_status_t b_stack = act_map(b->space, DEMO_ACT_STACK, 0U,
                                    VMM_READ | VMM_WRITE | VMM_USER, 0);

    act_key("maps", (a_code == GEO_OK && a_seen == GEO_OK && a_store == GEO_OK &&
                     a_stack == GEO_OK && b_code == GEO_OK && b_stack == GEO_OK)
                        ? 1U
                        : 0U);

    act_key("pa", a == 0 ? 0U : 1U);
    act_key("pb", b == 0 ? 0U : 1U);

    /* the heap has to survive the three descriptors: a 16 KiB request before them and the
     * same request after them. That is not decoration -- the first version of F-153 wrote
     * the descriptor's raw pointer below an already aligned payload, which is the heap
     * block's own `next`, and this is the request that then failed. */
    void *k1 = kmalloc(THREAD_KSTACK_SIZE);
    act_key("k1", k1 == 0 ? 0U : 1U);
    kfree(k1);

    thread_t *t_a = thread_create(a, DEMO_ACT_CODE, DEMO_ACT_TOP, PRIO_NORMAL);
    thread_t *t_b = thread_create(b, DEMO_ACT_CODE, DEMO_ACT_TOP, PRIO_NORMAL);
    thread_t *holder = thread_create(a, (uint64_t)(uintptr_t)act_holder, 0, PRIO_NORMAL);

    void *k3 = kmalloc(THREAD_KSTACK_SIZE);
    act_key("k3", k3 == 0 ? 0U : 1U);
    kfree(k3);

    act_key("ta", t_a == 0 ? 0U : 1U);
    act_key("tb", t_b == 0 ? 0U : 1U);
    act_key("th", holder == 0 ? 0U : 1U);

    if (t_a == 0 || t_b == 0 || holder == 0) {
        act_key("clean", 0U);
        return;
    }

    /* the bookkeeping side, read out of CR3 itself: the space is the process's, and asking
     * for the one already loaded is a read and no write */
    scheduler_activate(t_a);
    act_key("swa", act_current_root() == act_root(a->space) ? 1U : 0U);

    scheduler_activate(t_b);
    act_key("swb", act_current_root() == act_root(b->space) ? 1U : 0U);

    scheduler_activate(t_a);
    act_key("swa2", act_current_root() == act_root(a->space) ? 1U : 0U);

    cpu_local_t *me = cpu_current();
    uint64_t boot_current = me->current;

    /* one thread on the queue at a time, or the second fault lands in the first run's
     * keys: the holder is taken out by name and the thread under test is the only member.
     * A READY thread that is on no queue is not lost here because the demo puts it back
     * before the switch that could pick it. */
    thread_t *p1 = runqueue_pop_highest(&g_runqueues[me->cpu_index]);
    thread_t *p2 = runqueue_pop_highest(&g_runqueues[me->cpu_index]);
    thread_t *p3 = runqueue_pop_highest(&g_runqueues[me->cpu_index]);

    act_key("pop", (p1 == t_a && p2 == t_b && p3 == holder) ? 1U : 0U);

    runqueue_push(&g_runqueues[me->cpu_index], t_b);

    act_run_next(holder, me);

    act_key("b_pf", g_act_pf_count);
    act_key("b_cs", g_act_pf_cs);
    act_key("b_rip", g_act_pf_rip);
    act_key("b_cr2", g_act_pf_cr2);

    /* A second: whatever B left in CR3, the switch to A has to undo it */
    runqueue_push(&g_runqueues[me->cpu_index], t_a);

    act_run_next(holder, me);

    act_key("a_pf", g_act_pf_count);
    act_key("a_cs", g_act_pf_cs);
    act_key("a_rip", g_act_pf_rip);
    act_key("a_cr2", g_act_pf_cr2);

    /* what A stored is read back through the frame it was given, never through 0x510000:
     * by now the demo may be in no process's space at all */
    uint64_t *stored_page = (uint64_t *)(uintptr_t)(DIRECT_MAP_BASE + g_act_store_phys);

    act_key("stored", stored_page == 0 ? 0U : stored_page[0]);

    /* and the rule for a thread with no process: the idle thread runs on the kernel's own
     * tables, so asking for it must put CR3 back where the boot left it */
    scheduler_activate((thread_t *)(uintptr_t)me->idle_thread);
    act_key("kroot", act_current_root() == act_root(g_kernel_space) ? 1U : 0U);

    me->current = boot_current;

    act_key("clean", (g_act_pf_count == 1U && g_act_pf_cs == 0x23U &&
                      g_act_pf_rip == DEMO_ACT_A_FAULT_RIP &&
                      g_act_pf_cr2 == DEMO_ACT_FAULT_A && stored_page[0] == DEMO_ACT_MAGIC)
                         ? 1U
                         : 0U);
}

#else

typedef int sched_activate_demo_not_built_t;

#endif /* SCHEDACT_DEMO */
