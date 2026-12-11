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
#include "cpu_local.h"
#include "kernel/log.h"
#include "serial.h"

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

typedef geos_status_t (*boot_step_fn_t)(void);

typedef struct {
    const char *name;
    boot_step_fn_t fn;
} boot_step_t;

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
    { "syscall_init",  0 },  /* F-082: STAR, LSTAR, FMASK, KERNEL_GS_BASE */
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