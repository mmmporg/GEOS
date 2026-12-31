/* The demo of F-088: a read started from a user structure. The disk has to be there for
 * this unit to mean anything, so the demo brings the controller up exactly as the NVMe
 * demo does, then puts a `geos_read_async_args_t` in a page mapped below USER_ADDR_MAX
 * and calls the handler through the gate.
 *
 * What each key is the evidence of:
 *
 *   - found/init: the controller is up, so a refusal below is the syscall refusing and not
 *     a machine without a disk.
 *   - reg/addr/regdup: the pinned buffer table claims its slot once and hands back the
 *     address the caller has to know to read what the disk wrote.
 *   - ok/id: a valid request started, and the answer is the command id F-109 issued.
 *   - cok/czero: the completion came back for that command, and the bytes the demo
 *     dirtied before the call came back zero -- so the disk wrote into that buffer and a
 *     call that only allocated would not look the same.
 *   - anull/azero/ablk/aflag/ahandle: the four argument refusals, all GEO_E_INVAL.
 *   - afault: the structure at an unmapped user address is GEO_E_FAULT, which is
 *     uaccess_copy_from answering rather than the kernel faulting.
 *   - abusy: a slot that was never registered is GEO_E_NODEV, the same answer a driver
 *     with no device gives.
 *
 * The page is mapped at USER_ARGS_PAGE below USER_ADDR_MAX with the user bit, because
 * uaccess_copy_from refuses anything else before it touches memory: a demo that passed a
 * kernel address would be proving the refusal, not the path.
 */

#ifdef SYSREAD_DEMO

#include <stdint.h>

#include "cpu.h"
#include "cpu_local.h"
#include "gdt_tss.h"
#include "idt.h"
#include "kernel/kernel_main.h"
#include "kernel/port.h"
#include "nvme.h"
#include "pci.h"
#include "pmm.h"
#include "scheduler.h"
#include "serial.h"
#include "syscall_abi.h"
#include "syscall_gateway.h"
#include "vmm.h"

#define DEMO_MCFG_Q35 0xB0000000ULL
#define DEMO_MCFG_PC  0xE0000000ULL

#define DEMO_CLASS_STORAGE 0x01U
#define DEMO_SUBCLASS_NVM  0x08U

/* a page the demo owns, below USER_ADDR_MAX, so that the copy the handler makes is a copy
 * from memory it could only reach through uaccess */
#define USER_ARGS_PAGE 0x400000ULL

/* an address in the same half and mapped nowhere: the fault this unit has to report */
#define USER_FAULT_PAGE 0x700000ULL

#define DEMO_BUFFER_SIZE (16U * 1024U)
#define DEMO_POLL_LIMIT  0x100000U

static void demo_key(const char *key, uint64_t value)
{
    serial_write(key);
    serial_write(" ");
    serial_write_hex(value);
    serial_write("\n");
}

static uint64_t demo_status(geos_status_t status)
{
    return (uint64_t)(int64_t)status;
}

static void demo_key_status(const char *key, geos_status_t status)
{
    demo_key(key, demo_status(status));
}

/* writes the argument structure in a page the syscall will read as a user address. The
 * write goes through the direct map of the frame, not through USER_ARGS_PAGE: the demo
 * runs in Ring 0 and would otherwise be relying on SMAP being off to set up its own test. */
static void demo_set_args(phys_addr_t page, uint64_t offset, uint32_t length,
                          uint32_t handle, uint32_t flags)
{
    geos_read_async_args_t *args = (geos_read_async_args_t *)(uintptr_t)(DIRECT_MAP_BASE + page);

    args->offset = offset;
    args->length = length;
    args->dst_handle = handle;
    args->flags = flags;
    args->reserved = 0U;
}

void demo_sysread_run(void)
{
    /* the same prefix every demo uses, in the same order */
    serial_init(0x3F8);
    cpu_local_init(0);
    gdt_init();
    tss_init(0);
    idt_init();

    pmm_init(kernel_boot_info);
    vmm_init();
    scheduler_init(0);

    /* ---- the disk, because a read needs one ---- */
    uint64_t candidates[2] = { DEMO_MCFG_Q35, DEMO_MCFG_PC };

    for (uint32_t i = 0; i < 2U; ++i) {
        pci_init(candidates[i]);
        pci_enumerate(0, 0);

        if (g_pci_count != 0U) {
            break;
        }
    }

    pci_device_t *disk = pci_find_class(DEMO_CLASS_STORAGE, DEMO_SUBCLASS_NVM);

    demo_key("found", disk != 0 ? 1U : 0U);

    if (disk == 0) {
        demo_key("clean", 0U);
        return;
    }

    geos_status_t status = nvme_init(disk);

    demo_key_status("init", status);

    if (status != GEO_OK) {
        demo_key("clean", 0U);
        return;
    }

    /* ---- the gate, and the one number this unit claims ---- */
    syscall_init();

    demo_key_status("reg", syscall_register(SYS_READ_ASYNC, sys_read_async));

    /* ---- the pinned buffer ---- */
    demo_key_status("bufreg", sys_read_buffer_register(0U, DEMO_BUFFER_SIZE));
    demo_key_status("bufdup", sys_read_buffer_register(0U, DEMO_BUFFER_SIZE));

    void *buffer = 0;
    uint32_t buffer_size = 0;

    demo_key_status("addr", sys_read_buffer_address(0U, &buffer, &buffer_size));
    demo_key("bufsize", buffer_size);

    if (buffer == 0) {
        demo_key("clean", 0U);
        return;
    }

    /* dirtied before the read, so that zeros afterwards mean the disk wrote and not that
     * nothing ever touched the buffer */
    volatile uint8_t *bytes = (volatile uint8_t *)buffer;

    bytes[0] = 0xA5U;
    bytes[1] = 0x5AU;

    /* ---- the page the argument arrives in ---- */
    phys_addr_t args_page = pmm_alloc_frame();

    if (args_page == 0) {
        demo_key("clean", 0U);
        return;
    }

    for (uint64_t i = 0; i < 4096ULL; ++i) {
        ((volatile uint8_t *)(uintptr_t)(DIRECT_MAP_BASE + args_page))[i] = 0U;
    }

    /* The page has to live in a process's space, not in the kernel's own: vmm_map refuses
     * the own space outright, because the direct map and the image are shared through the
     * two slots every space copies and not through this call. So the demo builds a space,
     * maps one page into it, and switches -- which is also the state the handler is written
     * for, a kernel running on a user space's tables with the kernel half still mapped. */
    address_space_t *space = vmm_new_space();

    demo_key("space", space != 0 ? 1U : 0U);

    if (space == 0) {
        demo_key("clean", 0U);
        return;
    }

    status = vmm_map(space, USER_ARGS_PAGE, args_page,
                     (page_flags_t)(VMM_READ | VMM_WRITE | VMM_USER));

    demo_key_status("map", status);

    if (status != GEO_OK) {
        demo_key("clean", 0U);
        return;
    }

    vmm_switch(space);

    /* the direct map is shared by every space, so the same frame is still reachable here
     * and the argument structure is written through it rather than through the user page */
    demo_key("switched", 1U);

    syscall_frame_t frame;
    uint64_t out = 0;

    /* ---- the call that works ---- */
    demo_set_args(args_page, 0U, 512U, 0U, 0U);

    frame.number = SYS_READ_ASYNC;
    frame.arg0 = USER_ARGS_PAGE;

    demo_key_status("ok", syscall_dispatch(&frame, &out));
    demo_key("id", out);

    /* the completion, matched by nothing but the id: this is what the id is for */
    nvme_cqe_t cqe = { 0 };

    geos_status_t polled = GEO_E_BUSY;

    for (uint32_t i = 0; i < DEMO_POLL_LIMIT; ++i) {
        polled = nvme_poll_completion(&cqe);
        if (polled != GEO_E_BUSY) {
            break;
        }
    }

    demo_key_status("cok", polled);
    demo_key("ccid", cqe.cid);
    demo_key("czero", (bytes[0] == 0U && bytes[1] == 0U) ? 1U : 0U);

    /* ---- the refusals ---- */
    frame.arg0 = 0;
    demo_key_status("anull", syscall_dispatch(&frame, &out));

    frame.arg0 = USER_ARGS_PAGE;

    demo_set_args(args_page, 0U, 0U, 0U, 0U);
    demo_key_status("azero", syscall_dispatch(&frame, &out));

    demo_set_args(args_page, 0U, 100U, 0U, 0U);
    demo_key_status("ablk", syscall_dispatch(&frame, &out));

    demo_set_args(args_page, 0U, 512U, 0U, 1U);
    demo_key_status("aflag", syscall_dispatch(&frame, &out));

    demo_set_args(args_page, 0U, 512U, GEOS_READ_BUFFER_SLOTS, 0U);
    demo_key_status("ahandle", syscall_dispatch(&frame, &out));

    /* a slot inside the table that nothing claimed */
    demo_set_args(args_page, 0U, 512U, 3U, 0U);
    demo_key_status("abusy", syscall_dispatch(&frame, &out));

    /* an address below USER_ADDR_MAX and mapped nowhere: the copy faults and the call
     * says so instead of the kernel dying */
    frame.arg0 = USER_FAULT_PAGE;
    demo_key_status("afault", syscall_dispatch(&frame, &out));

    demo_key("table", g_syscall_table[SYS_READ_ASYNC] == sys_read_async ? 1U : 0U);
    demo_key("clean", 1U);
}

#else

typedef int sysread_demo_not_built_t;

#endif /* SYSREAD_DEMO */
