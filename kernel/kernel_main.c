/* GEOS kernel entry point.
 * F-014: orchestration of EF-01. The eight steps come from the boot sequence of
 * the reference document, in that order and no other: the multiboot2 block is
 * relocated first because everything after it reads it, the descriptor tables
 * come before the first interrupt, the memory managers before anything that
 * allocates, ACPI before the LAPIC because the LAPIC base comes from the MADT,
 * and the syscall MSRs last because they are the gate to Ring 3.
 *
 * Each step returns a status. The first non zero one stops the sequence: the
 * step that failed is recorded, then the CPU is parked. A step whose unit is not
 * written yet is a null pointer and stops the sequence the same way, with
 * GEO_E_NOSYS, so the boot is never silently incomplete: the index and the name
 * are readable by the unit test, and the index moves forward unit by unit. */

#include "kernel/kernel_main.h"

#include <stdint.h>

#include "cpu.h"
#include "cpu_local.h"
#include "kernel/log.h"
#include "serial.h"
#include "syscall_gateway.h"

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

/* sheet section 7, written by F-084's dispatch and read by F-093's clock; here because
 * the sheet puts it here, next to the trace ring it also puts here */
uint64_t g_stat_syscalls;

typedef geos_status_t (*boot_step_fn_t)(void);

typedef struct {
    const char *name;
    boot_step_fn_t fn;
} boot_step_t;

/* F-082 arms the gate and cannot fail: an MSR write is not something a kernel can
 * recover from having got wrong, only something it can have got wrong. The step contract
 * is a status, so the slot goes through this adapter instead of widening the table type
 * to void -- a step that cannot report a failure is a step whose failure nobody sees. */
static geos_status_t boot_syscall_init(void)
{
    syscall_init();
    return GEO_OK;
}

/* The eight steps, in the order of the boot sequence. The comment on each line
 * is the unit that will fill the slot; the pointer stays null until that unit
 * exists, and the sequence stops on it, which is the honest state of the tree.
 *
 * The attribute used is deliberate: with every slot null the compiler can prove
 * the content of the table and fold the whole walk into a single stop on step 0.
 * That is correct but it erases the eight names from the image, and the order of
 * those names is the contract of EF-01. So the table stays emitted even when the
 * code generator no longer needs it. */
static const boot_step_t boot_steps[KERNEL_BOOT_STEP_COUNT]
    __attribute__((used)) = {
    { "mb2_relocate",  0 },  /* F-040 area: grub block copied into kernel memory */
    { "gdt_tss_init",  0 },  /* F-021 gdt_init then F-022 tss_init, RSP0 + ISTs */
    { "idt_init",      0 },  /* F-025: 256 gates, DPL 0, IST on 8 and 2 */
    { "pmm_init",      0 },  /* F-040: frames from the multiboot2 memory map */
    { "vmm_init",      0 },  /* F-045: huge pages, direct map, UC window, WP */
    { "acpi_init",     0 },  /* F-036: RSDP then MADT, lapic base and IOAPICs */
    { "lapic_init",    0 },  /* LAPIC: SVR armed, TSC calibrated against the PIT */
    { "syscall_init",  boot_syscall_init },  /* F-082: STAR, LSTAR, FMASK, KERNEL_GS_BASE */
};

/* Park the CPU for good and publish why. F-038 turns this into the real panic,
 * with the serial trace and the log ring; until then it can only record and
 * halt, and recording is what keeps the unit test able to see the failure. */
static void boot_stop(uint32_t step, geos_status_t status)
{
    kernel_boot_stopped_at = step;
    kernel_boot_stopped_name = boot_steps[step].name;
    kernel_boot_stopped_status = status;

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

    serial_write("message ");
    if (msg != 0) {
        serial_write(msg);
    } else {
        serial_write("(none)");
    }
    serial_write("\r\n");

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
    kernel_boot_stopped_at = KERNEL_BOOT_STEP_COUNT;
    kernel_boot_stopped_name = 0;
    kernel_boot_stopped_status = GEO_OK;

    for (uint32_t step = 0; step < KERNEL_BOOT_STEP_COUNT; step++) {
        if (boot_steps[step].fn == 0) {
            boot_stop(step, GEO_E_NOSYS);
        }

        geos_status_t status = boot_steps[step].fn();
        if (status != GEO_OK) {
            boot_stop(step, status);
        }
    }

    return GEO_OK;
}