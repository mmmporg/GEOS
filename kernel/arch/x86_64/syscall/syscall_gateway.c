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
#include "elf_loader.h"
#include "gdt_tss.h"
#include "kernel/kernel_main.h"
#include "nvme.h"
#include "pmm.h"
#include "process.h"
#include "scheduler.h"
#include "syscall_abi.h"
#include "thread.h"
#include "uaccess.h"
#include "vmm.h"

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

    /* F-093's counter: the gate is the only place that sees every call, and a relaxed add
     * costs one instruction and no lock -- the number is read by a sys_clock that is
     * itself a call, so it may lag by one and nothing depends on it not lagging */
    (void)__atomic_add_fetch(&g_stat_syscalls, 1ULL, __ATOMIC_RELAXED);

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

/* ---- F-088: the disk, from Ring 3 ----
 *
 * The sheet's argument structure names `dst_handle` and says why: "lecture dans un buffer
 * déjà enregistré, jamais d'adresse brute". The controller writes physically, so a user
 * address would need a translation on the device's behalf that this kernel does not do --
 * the destination has to be a kernel buffer whose physical address is known and which
 * nobody moves.
 *
 * Sheet gap: nothing in section 5 registers such a buffer. F-088 presupposes the registry
 * and no unit owns it, so the smallest one that works lives here, four slots of 64 KiB,
 * allocated contiguous the first time a slot is used. It is unnumbered until the sheet
 * says otherwise, and the syscall that hands these buffers to the engine -- the one that
 * maps a slot into a user space -- is the unit that will retire the laziness and register
 * them at startup.
 *
 * Contiguous is not an optimisation here: a read of more than two pages needs a PRP list
 * of page aligned entries, and a run of frames the allocator returned in order is what
 * makes that list a multiplication instead of a walk. */

/* the two widths are the header's, because the demo has to know them too */
#define GEOS_READ_BUFFER_FRAMES (GEOS_READ_BUFFER_SIZE / 4096U)

typedef struct read_buffer {
    phys_addr_t phys;
    volatile uint8_t *virt;
    uint32_t size;
} read_buffer_t;

static read_buffer_t g_read_buffers[GEOS_READ_BUFFER_SLOTS];

/* the registry's one entry point. `size` is in bytes and has to be a whole number of
 * blocks, because what lands in it is a disk read. A slot is claimed once: claiming it
 * again is GEO_E_BUSY rather than a silent second buffer nobody holds the address of. */
geos_status_t sys_read_buffer_register(uint32_t slot, uint32_t size)
{
    if (slot >= GEOS_READ_BUFFER_SLOTS || size == 0U || size > GEOS_READ_BUFFER_SIZE) {
        return GEO_E_INVAL;
    }

    if ((size % NVME_LBA_SIZE) != 0U) {
        return GEO_E_INVAL;
    }

    if (g_read_buffers[slot].phys != 0) {
        return GEO_E_BUSY;
    }

    uint32_t frames = (uint32_t)(((uint64_t)size + 4095ULL) / 4096ULL);

    phys_addr_t phys = pmm_alloc_contiguous(frames);
    if (phys == 0) {
        return GEO_E_NOMEM;
    }

    /* zeroed before it is handed to anything: the controller writes over it, but a read
     * that completed without writing would be indistinguishable from a buffer that was
     * never filled */
    volatile uint8_t *virt = (volatile uint8_t *)(uintptr_t)(DIRECT_MAP_BASE + phys);

    for (uint64_t i = 0; i < (uint64_t)frames * 4096ULL; ++i) {
        virt[i] = 0U;
    }

    g_read_buffers[slot].phys = phys;
    g_read_buffers[slot].virt = virt;
    g_read_buffers[slot].size = size;

    return GEO_OK;
}

/* where a slot landed, for the caller that has to read what the disk wrote. Published
 * because a buffer nobody can find is a buffer nobody can use, and because the demo needs
 * to dirty the bytes before the read for the zero check to mean anything. */
geos_status_t sys_read_buffer_address(uint32_t slot, void **out_addr, uint32_t *out_size)
{
    if (slot >= GEOS_READ_BUFFER_SLOTS || out_addr == 0 || out_size == 0) {
        return GEO_E_INVAL;
    }

    if (g_read_buffers[slot].phys == 0) {
        return GEO_E_NODEV;
    }

    *out_addr = (void *)(uintptr_t)g_read_buffers[slot].virt;
    *out_size = g_read_buffers[slot].size;

    return GEO_OK;
}

/* F-088.
 *
 * The argument structure is copied once with uaccess_copy_from and read from the copy
 * afterwards: the user's version is not re-read for any field, so a program that rewrites
 * its own structure mid-call cannot turn a validated request into a different one between
 * two checks.
 *
 * The refusals come before the driver is touched, and they are the ones the sheet lists
 * plus the two a read has on its own: an offset or length that is not a whole number of
 * blocks, and a slot no buffer was registered in. `flags` and `reserved` are zero for v1 --
 * a flag this kernel does not implement is a refusal, not a field ignored quietly, because
 * a caller that set one believes it did something.
 *
 * The answer is the command id F-109 issued, which is the only name the completion will
 * have: it is what a later poll matches on. */
geos_status_t sys_read_async(syscall_frame_t *frame, uint64_t *out)
{
    if (frame == 0 || out == 0) {
        return GEO_E_INVAL;
    }

    if (frame->arg0 == 0) {
        return GEO_E_INVAL;
    }

    geos_read_async_args_t args;

    geos_status_t status = uaccess_copy_from(&args, (const void *)(uintptr_t)frame->arg0,
                                             sizeof(args));
    if (status != GEO_OK) {
        return status;
    }

    if (args.length == 0U || args.flags != 0U || args.reserved != 0U) {
        return GEO_E_INVAL;
    }

    if ((args.offset % NVME_LBA_SIZE) != 0U || (args.length % NVME_LBA_SIZE) != 0U) {
        return GEO_E_INVAL;
    }

    if (args.dst_handle >= GEOS_READ_BUFFER_SLOTS) {
        return GEO_E_INVAL;
    }

    read_buffer_t *buffer = &g_read_buffers[args.dst_handle];

    if (buffer->phys == 0) {
        /* the sheet lists INVAL and BUSY for this call; a slot that was never registered is
         * NODEV, the same answer the driver gives a machine with no disk */
        return GEO_E_NODEV;
    }

    if ((uint64_t)args.length > (uint64_t)buffer->size) {
        return GEO_E_INVAL;
    }

    if (args.offset + (uint64_t)args.length < args.offset) {
        return GEO_E_INVAL;
    }

    geos_status_t id = nvme_read_async(args.offset / NVME_LBA_SIZE,
                                       args.length / NVME_LBA_SIZE,
                                       (void *)(uintptr_t)buffer->virt);

    /* negative is a refusal, zero and up is an id -- the same sign rule the driver states,
     * because cid zero and GEO_OK are one word */
    if (id < 0) {
        return id;
    }

    *out = (uint64_t)(uint32_t)id;

    return GEO_OK;
}

/* F-091.
 *
 * The worker: the caller names the entry and the size of the stack it wants, and every
 * other decision is the kernel's. The refusals are checked before a single frame is
 * allocated, so a bad call costs nothing but the copy it had to make to read the request.
 *
 * The stack is mapped page by page and zeroed through the direct map, exactly as F-075
 * does for the process's own stack: a stack that came back with whatever the frame held
 * would make a program that reads an uninitialised local read someone else's memory. */
geos_status_t sys_thread_create(syscall_frame_t *frame, uint64_t *out)
{
    if (frame == 0 || out == 0) {
        return GEO_E_INVAL;
    }

    if (frame->arg0 == 0) {
        return GEO_E_INVAL;
    }

    geos_thread_args_t args;

    geos_status_t status = uaccess_copy_from(&args, (const void *)(uintptr_t)frame->arg0,
                                             sizeof(args));

    if (status != GEO_OK) {
        return status;
    }

    /* the calling thread is what ties the call to a space: a worker in the space of the
     * calling process needs the calling process, and a thread that belongs to none has
     * no space to put anything in */
    thread_t *caller = (thread_t *)(uintptr_t)cpu_current()->current;

    if (caller == 0 || caller->process == 0) {
        return GEO_E_INVAL;
    }

    process_t *process = caller->process;

    if (args.entry == 0 || args.entry > USER_ADDR_MAX) {
        return GEO_E_INVAL;
    }

    if (args.stack_size == 0 || ((uint64_t)args.stack_size % PAGE_SIZE) != 0) {
        return GEO_E_INVAL;
    }

    if ((uint64_t)args.stack_size > USER_STACK_SIZE) {
        return GEO_E_INVAL;
    }

    if (args.priority >= MAX_PRIORITIES) {
        return GEO_E_INVAL;
    }

    if (args.cpu_affinity != (uint8_t)cpu_current()->cpu_index) {
        return GEO_E_INVAL;
    }

    /* a name is a string or it is a mistake; sixteen bytes with no zero in them is not one */
    uint8_t terminated = 0U;

    for (uint64_t i = 0; i < sizeof(args.name); i++) {
        if (args.name[i] == 0U) {
            terminated = 1U;
            break;
        }
    }

    if (terminated == 0U) {
        return GEO_E_INVAL;
    }

    /* the cursor: zero until the first worker, then the top of the last stack minus its
     * guard page -- one guard per stack, not one for all of them */
    uint64_t top = process->reserved[0];

    if (top == 0U) {
        top = USER_THREAD_STACK_BASE;
    }

    uint64_t size = (uint64_t)args.stack_size;

    if (top < USER_THREAD_STACK_FLOOR + size + USER_STACK_GUARD) {
        return GEO_E_NOMEM;
    }

    uint64_t pages = size / PAGE_SIZE;

    for (uint64_t p = 0; p < pages; p++) {
        phys_addr_t frame_phys = pmm_alloc_frame();

        if (frame_phys == 0) {
            return GEO_E_NOMEM;
        }

        volatile uint8_t *bytes = (volatile uint8_t *)(uintptr_t)(DIRECT_MAP_BASE + frame_phys);

        for (uint64_t b = 0; b < PAGE_SIZE; b++) {
            bytes[b] = 0U;
        }

        status = vmm_map(process->space, top - size + p * PAGE_SIZE, frame_phys,
                         (page_flags_t)(VMM_USER | VMM_READ | VMM_WRITE));

        if (status != GEO_OK) {
            return status;
        }
    }

    thread_t *worker = thread_create(process, args.entry, top, args.priority);

    if (worker == 0) {
        return GEO_E_NOMEM;
    }

    /* only now: a call that failed above leaves the slot it would have used for the next */
    process->reserved[0] = top - size - USER_STACK_GUARD;

    *out = (uint64_t)worker->tid;

    return GEO_OK;
}

/* the previous SYS_CLOCK reading, in TSC ticks. One CPU and no preemption inside a
 * handler, so two calls cannot interleave; the day that stops being true this moves into
 * cpu_local_t and not before */
static uint64_t g_clock_last_tsc;

/* F-093. */
geos_status_t sys_clock(syscall_frame_t *frame, uint64_t *out)
{
    if (frame == 0 || out == 0) {
        return GEO_E_INVAL;
    }

    if (frame->arg0 == 0) {
        return GEO_E_INVAL;
    }

    uint64_t now = read_tsc();
    uint64_t last = g_clock_last_tsc;

    g_clock_last_tsc = now;

    geos_frame_stats_t stats;

    stats.frame_index = g_ticks;
    stats.dt_tsc = last == 0U ? 0U : now - last;
    stats.gpu_wait_tsc = 0U;
    stats.syscalls = (uint32_t)g_stat_syscalls;
    stats.pad = 0U;

    geos_status_t status = uaccess_copy_to((void *)(uintptr_t)frame->arg0, &stats,
                                           sizeof(stats));

    if (status != GEO_OK) {
        return status;
    }

    /* nothing to return beyond the structure that has just been copied */
    *out = 0U;

    return GEO_OK;
}