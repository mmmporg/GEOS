/* GEOS kernel entry contract.
 * kernel_main is the single C function reached from the boot path. F-014 gives
 * it its real body: the eight steps of EF-01, in the order of the boot sequence
 * of the reference document, each step a status that is propagated, any error
 * ending in a halt that names the step. */

#ifndef GEOS_KERNEL_KERNEL_MAIN_H
#define GEOS_KERNEL_KERNEL_MAIN_H

#include "status.h"

/* opaque on purpose: the layout is owned by kernel/mm/include/multiboot2.h and
 * arrives with the physical memory manager, nothing dereferences it yet */
typedef struct mb2_info mb2_info_t;

/* number of steps of the boot sequence. EF-01 fixes eight; the ninth -- the framebuffer
 * console -- was added during development, with F-165 †, and sits after the VMM and before
 * ACPI so that a machine with no serial port shows every later failure. The tenth -- the
 * scheduler's own init -- is also a development addition (F-063 wired in), and sits last
 * because every part of it allocates: the idle thread and its 16 KiB kernel stack come out
 * of the heap, so it cannot run before F-058's arena exists. */
#define KERNEL_BOOT_STEP_COUNT 10

/* size of every per CPU table: cpu_local blocks, TSS, runqueues. The reference
 * sheet fixes it at 32; the per CPU structures are indexed by cpu_id_t and a
 * table smaller than the type's range has to be checked, not assumed. */
#define MAX_CPUS 32

/* boot context, Ring 0, interrupts still masked */
geos_status_t kernel_main(mb2_info_t *info);

/* the block handed over by GRUB, kept for the stages that run after the handover */
extern mb2_info_t *kernel_boot_info;

/* Observable state of the sequence, and the only way a unit test can see how far
 * the boot got without a serial port: the index of the step that stopped it
 * (KERNEL_BOOT_STEP_COUNT when every step passed), the name of that step, and
 * the status it returned. Zero name means no step failed. */
extern uint32_t kernel_boot_stopped_at;
extern const char *kernel_boot_stopped_name;
extern geos_status_t kernel_boot_stopped_status;

/* 1 when the sequence finished and kernel_main announced the idle park on both channels.
 * Not a stage: the boot state above says how far the walk got, this says the machine went
 * on to hand itself over to an idle CPU, and a test reads both so that "stopped at ten
 * with a status" can never be mistaken for "reached the end". */
extern volatile uint32_t kernel_boot_idle_declared;

/* Sheet section 7's counters, of which this file owns the first one because that is
 * where the sheet puts it: how many calls have crossed the gate since boot. F-093 reads
 * it and F-084's dispatch is its only writer -- one relaxed atomic add per call, no lock,
 * because a counter a game loop reads is a counter that must never cost more than itself.
 *
 * The other two the sheet names, g_stat_irqs and g_stat_preemptions, are not here yet:
 * nothing but a demo would write them, and a counter with no reader and no writer is a
 * number that lies by looking maintained. Each arrives with the unit that owns it. */
extern uint64_t g_stat_syscalls;

/* The end of the line: nothing here returns.
 *
 * cli first, because a panic that gets interrupted is a panic that may never
 * finish printing. Then the message, the few registers that are worth reading
 * without a frame -- the caller's address, the stack pointer, the page table in
 * use -- then the trace ring, then the CPU parked in hlt for good.
 *
 * `msg` may be null; that is not an error, it is a panic with nothing to add.
 *
 * Everything it calls has to be legal in a dying kernel, so it prints through the
 * polling serial writer and dumps the ring as bytes: no allocation, no lock, no
 * formatter, and no call that could fault on the same cause a second time. */
__attribute__((noreturn)) void panic(const char *msg);

/* Where an assertion fired, when one does. Written by geos_assert_fail before the
 * CPU parks, so that a test can name the exact line of the exact file rather than
 * guess from a screenshot of a frozen machine. Zero file means nothing fired. */
extern const char *kernel_assert_file;
extern uint32_t kernel_assert_line;

#endif /* GEOS_KERNEL_KERNEL_MAIN_H */