/* GEOS kernel entry point.
 * F-014: orchestration of EF-01. The eight steps come from the boot sequence of
 * the reference document, in that order and no other: the multiboot2 block is
 * relocated first because everything after it reads it, the descriptor tables
 * come before the first interrupt, the memory managers before anything that
 * allocates, ACPI before the LAPIC because the LAPIC base comes from the MADT,
 * and the syscall MSRs last because they are the gate to Ring 3. Two stages were
 * added during development -- the framebuffer console (F-165 †, sixth, after the
 * VMM and before ACPI) and the scheduler's init (F-063, tenth, last because it is
 * the only one that allocates) -- and both are marked as such in the table.
 *
 * Each step returns a status. The first non zero one stops the sequence: the
 * step that failed is recorded, then the CPU is parked. A step whose unit is not
 * written yet is a null pointer and stops the sequence the same way, with
 * GEO_E_NOSYS, so the boot is never silently incomplete: the index and the name
 * are readable by the unit test, and the index moves forward unit by unit. */

#include "kernel/kernel_main.h"

#include <stdint.h>

#include "acpi.h"
#include "console.h"
#include "cpu.h"
#include "cpu_local.h"
#include "framebuffer.h"
#include "gdt_tss.h"
#include "idt.h"
#include "kernel/log.h"
#include "lapic.h"
#include "multiboot2.h"
#include "pmm.h"
#include "scheduler.h"
#include "serial.h"
#include "syscall_gateway.h"
#include "vmm.h"

/* the boot stack the assembly set up, so that RSP0 is a real stack and not zero: a
 * transition to Ring 3 with a null RSP0 faults on the first push, and the sheet's boot
 * sequence is the place where that stack is named */
extern uint8_t kernel_stack_top[];

/* physical address handed over by GRUB, still reachable through the identity
 * map, read by the stages that follow the handover */
mb2_info_t *kernel_boot_info;

/* The trace ring lives here because this file is what the boot sequence writes
 * about, and because the ring must exist before the first stage that could fail
 * can say anything. F-018 reads it, F-039 is its only writer. */
char g_log_ring[LOG_RING_SIZE];
volatile uint32_t g_log_head;

uint32_t kernel_boot_stopped_at = KERNEL_BOOT_STEP_COUNT;
const char *kernel_boot_stopped_name;
geos_status_t kernel_boot_stopped_status;

/* 1 once the sequence has finished and the machine has said it is idle. The boot state
 * above says how far the boot got; this says it got all the way and announced the park, so
 * a test can tell "the walk ended" from "the walk ended and nobody noticed". */
volatile uint32_t kernel_boot_idle_declared;

/* sheet section 7, written by F-084's dispatch and read by F-093's clock; here because
 * the sheet puts it here, next to the trace ring it also puts here */
uint64_t g_stat_syscalls;

typedef geos_status_t (*boot_step_fn_t)(void);

typedef struct {
    const char *name;
    boot_step_fn_t fn;
} boot_step_t;

/* the block GRUB left, kept as it arrived. The ACPI step reads the root pointer out of it
 * by physical address, which only works while it is still the loader's low memory and not
 * the copy in the kernel window that step zero makes. */
static mb2_info_t *boot_block_raw;

/* the screen the console draws on, kept here because it is the boot's screen: one probe,
 * one console, and nothing else in the kernel owns a framebuffer yet */
static framebuffer_info_t boot_screen;

/* One line to both channels: the serial port for a machine with one, the screen for the
 * machine without. The console refuses every call until its own step has run, and that
 * refusal is deliberately not checked -- the trace must never depend on the screen. */
static void boot_say(const char *text)
{
    serial_write(text);
    (void)console_write(text);
}

/* The numbers of the trace stay on the serial port: the console has no formatter and does
 * not need one, and a boot trace that needs arithmetic on two channels is a trace with two
 * places to be wrong. */
static void boot_say_value(const char *name, uint64_t value)
{
    serial_write(name);
    serial_write(" ");
    serial_write_hex(value);
    serial_write("\r\n");
}

/* F-082 arms the gate and cannot fail: an MSR write is not something a kernel can
 * recover from having got wrong, only something it can have got wrong. The step contract
 * is a status, so the slot goes through this adapter instead of widening the table type
 * to void -- a step that cannot report a failure is a step whose failure nobody sees. */
static geos_status_t boot_syscall_init(void)
{
    syscall_init();
    return GEO_OK;
}

/* step 0: the loader's block becomes the kernel's block. Everything after this stage reads
 * `kernel_boot_info`, so the copy has to be in place before the PMM walks the memory map
 * and before any stage keeps a pointer into the tags. */
static geos_status_t boot_mb2_relocate(void)
{
    mb2_info_t *copy = 0;

    geos_status_t status = mb2_relocate(boot_block_raw, &copy);
    if (status != GEO_OK) {
        return status;
    }

    kernel_boot_info = copy;
    return GEO_OK;
}

/* step 1: the two tables that decide what a transition and an interrupt will find. RSP0 is
 * set to the boot stack the assembly installed, because a TSS with a null RSP0 is a TSS
 * whose first Ring 3 return faults on a push. */
static geos_status_t boot_gdt_tss_init(void)
{
    gdt_init();
    tss_init((cpu_id_t)0);
    tss_set_rsp0((cpu_id_t)0, (uint64_t)(uintptr_t)kernel_stack_top);
    return GEO_OK;
}

static geos_status_t boot_idt_init(void)
{
    idt_init();
    return GEO_OK;
}

/* step 3 and step 4: the frames, then the tables that describe them. In that order and no
 * other: the PMM reads the memory map before anything allocates, and the VMM adopts the
 * tables the boot path left in CR3 before anything maps. */
static geos_status_t boot_pmm_init(void)
{
    return pmm_init(kernel_boot_info);
}

static geos_status_t boot_vmm_init(void)
{
    return vmm_init();
}

/* The console slot, added during development with F-165 † and not in v1.0 of the sheet's
 * boot sequence. Where it sits is the whole point: after the VMM, because adopting the
 * screen maps device memory and there are no tables to map into before that, and before
 * ACPI, so that every later stage's failure is visible on a machine with no serial port.
 *
 * A machine whose loader was not asked for a video mode has no framebuffer tag, and that is
 * not a failure of the boot: the serial trace still carries everything, and console_write
 * reports the missing console to whoever asks. */
static geos_status_t boot_console_init(void)
{
    geos_status_t status = fb_probe(kernel_boot_info, &boot_screen);
    if (status != GEO_OK) {
        boot_say("no framebuffer tag, the trace stays on the serial port\r\n");
        return GEO_OK;
    }

    status = console_init(&boot_screen);
    if (status != GEO_OK) {
        return status;
    }

    boot_say("GEOS console ready on the framebuffer\r\n");
    return GEO_OK;
}

/* step 5: the firmware's tables, read from the loader's own block by physical address,
 * which is why this stage is handed the original and not the copy. */
static geos_status_t boot_acpi_init(void)
{
    return acpi_init(boot_block_raw);
}

static geos_status_t boot_lapic_init(void)
{
    lapic_init();
    return GEO_OK;
}

/* The tenth slot, added during development: F-063 is wired in here, and it is the first
 * stage whose failure is a memory failure rather than a hardware one. It builds the idle
 * thread of this CPU and its runqueue, and it is the only unit of the scheduler that can
 * report a status -- an empty heap makes it GEO_E_NOMEM, and a boot without an idle thread
 * is a boot whose first switch has nowhere to land.
 *
 * It comes after every table it reads: `scheduler_init` calls `cpu_current`, whose answer is
 * the block `cpu_local_init` writes into GS before the sequence starts, and it allocates
 * from F-058's arena, which needs no init of its own -- the arena is a static array and
 * `kmalloc` seeds its single free block on the first call, which is exactly why the sheet
 * gives this unit no initialisation function. */
static geos_status_t boot_scheduler_init(void)
{
    return scheduler_init((cpu_id_t)0);
}

/* The ten steps, in the order of the boot sequence. Two of them are development additions --
 * the console (F-165 †, sixth) and the scheduler's init (F-063, tenth); the eight others are
 * EF-01's, unchanged and in its order.
 *
 * The attribute used is deliberate: with every slot filled the compiler can still prove
 * the table's content and fold the walk, and the eight names -- now ten -- are the
 * contract of EF-01, so they stay emitted.
 *
 * The names are also what a stopped boot prints, and what the unit test reads out of the
 * image, so a name is not a label here: it is the only handle a parked machine has. */
static const boot_step_t boot_steps[KERNEL_BOOT_STEP_COUNT]
    __attribute__((used)) = {
    { "mb2_relocate",  boot_mb2_relocate },   /* F-168 †: the block becomes the kernel's */
    { "gdt_tss_init",  boot_gdt_tss_init },   /* F-021 + F-022, RSP0 from the boot stack */
    { "idt_init",      boot_idt_init },       /* F-025: 256 gates, IST on 8 and 2 */
    { "pmm_init",      boot_pmm_init },       /* F-040: frames from the memory map */
    { "vmm_init",      boot_vmm_init },       /* F-045: direct map, UC window, WP */
    { "console_init",  boot_console_init },   /* F-165 †: the screen, when there is one */
    { "acpi_init",     boot_acpi_init },      /* F-170 †: RSDP, MADT, I/O unit, overrides */
    { "lapic_init",    boot_lapic_init },     /* LAPIC armed, TSC calibrated */
    { "syscall_init",  boot_syscall_init },   /* F-082: STAR, LSTAR, FMASK */
    { "scheduler_init", boot_scheduler_init },/* F-063 †: the idle thread and the queue */
};

/* Park the CPU for good and publish why, on both channels: a machine that stops at a named
 * stage is a machine someone can diagnose, and an unnamed stop is a reboot nobody can fix. */
static void boot_stop(uint32_t step, geos_status_t status)
{
    kernel_boot_stopped_at = step;
    kernel_boot_stopped_name = boot_steps[step].name;
    kernel_boot_stopped_status = status;

    boot_say("\r\n*** GEOS boot stopped ***\r\n");
    boot_say("stage ");
    boot_say(boot_steps[step].name);
    boot_say("\r\n");

    serial_write("status ");
    serial_write_hex((uint64_t)status);
    serial_write("\r\n");

    for (;;) {
        __asm__ volatile ("cli; hlt");
    }
}

/* See kernel/assert.h: the reporting half of GEOS_ASSERT. F-038 replaces the body
 * with panic, which is the same park plus the serial dump and the log ring; the
 * two published fields are what a unit test reads, and they stay. */
const char *kernel_assert_file;
uint32_t kernel_assert_line;

void geos_assert_fail(const char *file, uint32_t line)
{
    kernel_assert_file = file;
    kernel_assert_line = line;

    for (;;) {
        __asm__ volatile ("cli; hlt");
    }
}

/* one field, one line: the trace has to survive a terminal that wraps */
static void panic_line(const char *name, uint64_t value)
{
    serial_write(name);
    serial_write(" ");
    serial_write_hex(value);
    serial_write("\r\n");
}

/* F-039.
 *
 * The ring is the only record a dying kernel leaves behind that survives a screen
 * that scrolled away, and it is written from the same paths that cannot afford a
 * lock: an assertion inside a driver, a panic in an interrupt handler. So it is
 * bytes, the index is a mask, and the head is the count of bytes ever written.
 *
 * The order of the two stores is the whole correctness argument. Bytes first, head
 * after: a reader that snapshots head and then copies backwards can only ever see
 * bytes that were already written. Publishing the head first would let a dump
 * promise a message whose last bytes are still in flight.
 *
 * `head` is read once and kept in a register across the loop; g_log_head stays
 * volatile for the reader, not for this writer, which is the only one. */
uint32_t log_push(const char *msg)
{
    if (msg == 0) {
        return 0;
    }

    uint32_t head = g_log_head;
    uint32_t start = head;
    uint32_t mask = LOG_RING_SIZE - 1;

    for (; *msg != '\0'; ++msg) {
        g_log_ring[head & mask] = *msg;
        ++head;
    }

    g_log_head = head;
    return head - start;
}

/* one line, both channels, for the part of a panic a person has to read without a serial
 * cable. The console refuses every call until its own stage has run, and that refusal is
 * deliberately ignored here for the same reason as in `boot_say`: the message must never
 * depend on the screen being there. Numbers stay on the serial port -- the console has no
 * formatter, and a dying kernel is the last place to grow one. */
static void panic_say(const char *text)
{
    serial_write(text);
    (void)console_write(text);
}

/* F-038.
 *
 * The order is the contract's, and each step is there because of what would happen
 * without it: cli, because an interrupt taken here would run a handler on a kernel
 * that is already lost and might never come back to this line; the message, because
 * a panic nobody can attribute is a reboot nobody can fix; the trace, because the
 * registers say where it died when the message only says why; the ring, because the
 * last 64 KiB of trace is what led here; and hlt in a loop, because the alternative
 * to a parked CPU is a CPU that keeps executing a kernel whose invariants are gone.
 *
 * The registers are read live and there is no frame: a panic is not an interrupt, so
 * the caller's registers were not saved by anything. The one address that is worth
 * reading is the return address, which is the caller, and that is what identifies the
 * site. CR2 is deliberately absent: it holds the last page fault address and is stale
 * for every other cause, and a stale number presented as evidence is worse than none.
 *
 * hlt in a loop rather than a bare jump: the CPU is halted between iterations, so a
 * machine left like this draws no power it does not need, and a stray NMI wakes it
 * into the loop instead of past it. Interrupts are off, so nothing else can.
 */
__attribute__((noreturn)) void panic(const char *msg)
{
    uint64_t rsp;

    __asm__ volatile ("cli");
    __asm__ volatile ("mov %%rsp, %0" : "=r"(rsp));

    serial_write("\r\n*** GEOS PANIC ***\r\n");
    (void)console_write("\r\n*** GEOS PANIC ***\r\n");

    panic_say("message ");
    if (msg != 0) {
        panic_say(msg);
    } else {
        panic_say("(none)");
    }
    panic_say("\r\n");

    panic_line("rip", (uint64_t)(uintptr_t)__builtin_return_address(0));
    panic_line("rsp", rsp);
    panic_line("cr3", read_cr3());

    /* whatever the ring holds, oldest first; empty until F-039 fills it */
    serial_panic_dump();

    for (;;) {
        __asm__ volatile ("hlt");
    }
}

geos_status_t kernel_main(mb2_info_t *info)
{
    /* the trace channel is opened before the sequence, not inside it: a failure
     * in step 0 has to be printable, and F-016 and F-038 will be the ones doing
     * the printing */
    serial_init(SERIAL_COM1);

    /* the block GS points at belongs to this CPU and has to exist before any
     * stage runs: from the first syscall onward the assembly reads the kernel
     * stack pointer out of it, and tracing which CPU said what needs it too. It
     * is not one of the eight stages; it is the identity of the machine the
     * stages run on. */
    cpu_local_init(0);

    kernel_boot_info = info;
    boot_block_raw = info;
    kernel_boot_stopped_at = KERNEL_BOOT_STEP_COUNT;
    kernel_boot_stopped_name = 0;
    kernel_boot_stopped_status = GEO_OK;

    for (uint32_t step = 0; step < KERNEL_BOOT_STEP_COUNT; step++) {
        if (boot_steps[step].fn == 0) {
            boot_stop(step, GEO_E_NOSYS);
        }

        boot_say("[boot] ");
        boot_say(boot_steps[step].name);
        boot_say("\r\n");

        geos_status_t status = boot_steps[step].fn();
        if (status != GEO_OK) {
            boot_stop(step, status);
        }
    }

    /* The sequence is over and nothing failed: the kernel is running on its own tables, with
     * the firmware's interrupts described, the gate armed, and the idle thread of this CPU
     * built and owned. What comes next -- devices, the engine's process, threads -- is not
     * this function's business; the state it leaves is what everything else starts from. */
    boot_say("\r\nGEOS boot complete\r\n");
    boot_say_value("steps", KERNEL_BOOT_STEP_COUNT);
    boot_say_value("rsdp", acpi_rsdp_phys());
    boot_say_value("ioapic", (uint64_t)acpi_ioapic_window());
    boot_say_value("lapic", (uint64_t)acpi_madt_lapic_addr());

    /* The machine ends the boot owning nothing but an idle thread, and says so rather than
     * simply falling off the end: `kernel_entry.asm` parks whatever returns from here with
     * interrupts off, and a park nobody announced reads like a hang. The word is `idle`
     * because `current` is the idle thread F-063 built and no queue holds anything else --
     * a thread of a process cannot be started yet: `thread_create` refuses a kernel entry
     * point and `process_create` refuses an entry outside the user half, which is the
     * engine's image arriving with F-075 and F-134. */
    boot_say("\r\nGEOS idle: nothing queued on cpu0, the CPU halts here\r\n");
    kernel_boot_idle_declared = 1U;

    return GEO_OK;
}