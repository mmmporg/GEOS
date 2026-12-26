/* GEOS syscall gate.
 * F-082 arms it, F-084 dispatches through it, F-085 to F-087 are the three handlers
 * that need no device and therefore come before the ones that do.
 *
 * The order inside this file is the order of the sheet, and it is also the order in
 * which the pieces depend on each other: an unarmed gate cannot be dispatched through,
 * a dispatch has nothing to call until handlers exist, and the three handlers here are
 * the smallest set that exercises the whole path. */

#include "syscall_gateway.h"

#include "cpu.h"
#include "cpu_local.h"
#include "gdt_tss.h"
#include "scheduler.h"
#include "thread.h"

/* F-010's entry, the one LSTAR points at */
extern void syscall_entry_asm(void);

/* F-082.
 *
 * Five writes, and each one is a separate reason for the gate to be broken if it is
 * missing: STAR without the selectors sends SYSCALL into the wrong code segment, LSTAR
 * without an address jumps to zero, FMASK unfilled lets an interrupt in with the user's
 * flags still set, EFER.SCE clear makes the instruction #UD, and KERNEL_GS_BASE unset
 * makes the first swapgs land on memory nobody owns.
 *
 * STAR is written as one 64 bit value because the two halves must be loaded together:
 * bits 47:32 are the Ring 0 selector SYSCALL loads into CS and SS, bits 63:48 the Ring 3
 * selector SYSRET restores. The shift by 48 is the sheet's STAR_VALUE, and it looks
 * inverted at first reading -- the return half on the left -- until one remembers that
 * SYSRET reads its selector from the high half and SYSCALL from the low one.
 *
 * FMASK clears IF and DF on entry (`0x200 | 0x400`). IF because the frame is built on a
 * stack the dispatcher has not validated yet; DF because every copy the handlers make
 * is forwards and a stray direction flag would reverse it. */
void syscall_init(void)
{
    /* the selector pair of sheet section 3.8, in one word */
    const uint64_t star_value = ((uint64_t)GDT_SEL_KERNEL_DS << 48) |
                                ((uint64_t)GDT_SEL_KERNEL_CS << 32);

    const uint64_t fmask_value = 0x200ULL | 0x400ULL;

    /* SCE read back and re-written rather than written whole: EFER also carries LME,
     * LMA and NXE, and a plain write would clear the three of them and fault the next
     * instruction for a reason with no visible connection to this line */
    msr_write(MSR_EFER, msr_read(MSR_EFER) | EFER_SCE);

    msr_write(MSR_STAR, star_value);

    /* the entry point F-010 wrote in assembly: SYSCALL loads it into RIP with no
     * relocation of any kind, so the address has to be the linked one */
    msr_write(MSR_LSTAR, (uint64_t)(uintptr_t)syscall_entry_asm);
    msr_write(MSR_FMASK, fmask_value);

    /* The half swapgs will bring in on the way to Ring 0. cpu_local_init already made
     * both halves equal, so this is the same value written twice at boot; it is written
     * here anyway so that the day Ring 3 owns GS_BASE, the kernel half is still the one
     * this line set, and the swap has somewhere to land. */
    msr_write(MSR_KERNEL_GS_BASE, (uint64_t)(uintptr_t)&g_cpu_locals[0]);
}

/* F-084.
 *
 * Every refusal comes before the call, because a handler is entitled to trust the frame
 * it is given. There is no allocation and no lock here: the table is written before the
 * first call can arrive, and a gate that could sleep would be a gate whose cost depends
 * on the caller.
 *
 * The handler is read once into a local. That is not decoration: the read is the only
 * place the gate touches shared memory, and keeping it to one load means the value
 * checked for null is the value called. */
geos_status_t syscall_dispatch(syscall_frame_t *frame, uint64_t *out)
{
    /* the assembly loads RAX from this slot whatever happens next, so it is defined
     * first and unconditionally */
    if (out != 0) {
        *out = 0;
    }

    if (frame == 0 || out == 0) {
        return GEO_E_FAULT;
    }

    if (frame->number >= MAX_SYSCALL) {
        return GEO_E_NOSYS;
    }

    syscall_fn_t handler = g_syscall_table[frame->number];

    if (handler == 0) {
        /* a slot nobody claimed, which is a call this kernel does not have rather than
         * a call that failed */
        return GEO_E_NOSYS;
    }

    return handler(frame, out);
}

/* F-085.
 *
 * Nothing but the counter, and that is the point: EP-02 measures the cost of crossing
 * the gate, and a reference call that did any work would measure the work. The frame is
 * not touched -- there is nothing in it to check, since this call takes no argument. */
geos_status_t sys_null(syscall_frame_t *frame, uint64_t *out)
{
    (void)frame;

    *out = read_tsc();

    return GEO_OK;
}

/* F-086.
 *
 * A yield from Ring 3 is the same yield a thread does for itself, which is why this is
 * one call and not a scheduler entry of its own: a cooperative loop bounds itself by
 * giving the CPU up, and the path it takes is the one a tick would have taken. */
geos_status_t sys_yield(syscall_frame_t *frame, uint64_t *out)
{
    (void)frame;

    scheduler_yield();

    *out = 0;

    return GEO_OK;
}

/* F-087.
 *
 * There is no return, and that is the whole contract: the frame this call was made with
 * belongs to a thread that is about to stop existing, so the kernel stack, the saved
 * user RIP and the out slot are all abandoned where they are. thread_exit switches away
 * and never comes back here, which is why `out` is not written -- a value nobody reads
 * would be a line that suggests the call returns.
 *
 * The process is deliberately not ended: F-077's process_exit owns that decision and is
 * called by the owner of the process, not by whichever thread happens to leave first. */
__attribute__((noreturn)) geos_status_t sys_exit(syscall_frame_t *frame, uint64_t *out)
{
    (void)frame;
    (void)out;

    thread_exit();

    /* thread_exit has two refusals of its own -- no current thread, and the idle thread
     * -- and neither can happen to a thread that reached the gate, but the type says it
     * may return, so this is what happens if one ever does: stop rather than walk back
     * into a gate whose thread no longer exists. */
    for (;;) {
        __asm__ volatile ("cli; hlt");
    }
}
