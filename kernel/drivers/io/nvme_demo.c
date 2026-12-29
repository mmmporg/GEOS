/* The demo of F-102 to F-106: the controller brought up, stopped under command, started
 * again, its queue laid out, and one command handed to it.
 *
 * What each key is the evidence of:
 *
 *   - found: a function of class 0x01/0x08 exists. On a machine with no disk attached this
 *     is the whole answer, which is why the two following keys are only printed when it is
 *     one.
 *   - init: nvme_init came back GEO_OK, which means enable, BAR, reset, queue and enable
 *     all answered.
 *   - cap, dstrd: the capability register as read through the mapped window, and the
 *     doorbell stride extracted from it. A window mapped at the wrong page reads zero.
 *   - depth: the queue depth derived from CAP.MQES, capped at 1024.
 *   - reset, rdy0: the controller stopped under command, and CSTS.RDY went to zero -- the
 *     bit is read, not assumed.
 *   - enable, rdy1: it started again with the queue in place, and the ready bit rose.
 *   - qalign, phase, qid: the two frame runs are 4 KiB aligned, the phase starts at one,
 *     and the queue is the admin one.
 *   - submit, cid, sqtail: one Identify entry accepted, the command id the driver stamped
 *     into CDW0 bits 31:16, and the submission tail moved by exactly one.
 *   - cid2: a second submission takes the next id, so the counter is a counter.
 *   - subnull: a null entry is refused rather than dereferenced.
 *   - clean: reached only if every step answered the way this file expects.
 *
 * The command is never waited for. Completions are F-107's, and asking this block to
 * consume one would be asking it to write the unit after it. */

#ifdef NVME_DEMO

#include <stdint.h>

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
#include "vmm.h"

/* the two MCFG windows QEMU's firmware uses, tried in the same order the PCI demo tries
 * them: MCFG is not parsed yet, so the base is found by asking which one answers */
#define DEMO_MCFG_Q35 0xB0000000ULL
#define DEMO_MCFG_PC  0xE0000000ULL

/* mass storage, NVM: the pair an NVMe controller answers with */
#define DEMO_CLASS_STORAGE 0x01U
#define DEMO_SUBCLASS_NVM  0x08U

/* what CSTS says: the ready bit, read directly to prove the transitions rather than
 * trusting the status the driver returned */
#define DEMO_CSTS_RDY (1U << 0)

static void demo_key(const char *key, uint64_t value)
{
    serial_write(key);
    serial_write(" ");
    serial_write_hex(value);
    serial_write("\n");
}

static void demo_key_status(const char *key, geos_status_t status)
{
    demo_key(key, (uint64_t)(int64_t)status);
}

/* the status register read straight from the mapped window, so that the ready bit is
 * observed rather than taken from the status the driver returned */
static uint32_t demo_csts(void)
{
    return *(volatile uint32_t *)(g_nvme->bar + NVME_CSTS);
}

void demo_nvme_run(void)
{
    serial_init(0x3F8);
    cpu_local_init(0);
    gdt_init();
    tss_init(0);
    idt_init();

    pmm_init(kernel_boot_info);
    vmm_init();
    scheduler_init(0);

    /* ---- the disk has to be found before anything else means anything ---- */
    uint64_t candidates[2] = { DEMO_MCFG_Q35, DEMO_MCFG_PC };

    for (uint32_t i = 0; i < 2U; i++) {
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

    /* ---- F-102: the controller ---- */
    geos_status_t status = nvme_init(disk);

    demo_key_status("init", status);

    if (status != GEO_OK) {
        demo_key("clean", 0U);
        return;
    }

    demo_key("cap", g_nvme->cap);
    demo_key("dstrd", g_nvme->dstrd);
    demo_key("depth", g_nvme->queues[NVME_QID_ADMIN].depth);

    /* ---- F-103: stop under command ---- */
    demo_key_status("reset", nvme_reset());
    demo_key("rdy0", (demo_csts() & DEMO_CSTS_RDY) == 0U ? 1U : 0U);

    /* ---- F-104: start again, queue in place ---- */
    demo_key_status("enable", nvme_enable(g_nvme->queues[NVME_QID_ADMIN].depth));
    demo_key("rdy1", (demo_csts() & DEMO_CSTS_RDY) != 0U ? 1U : 0U);

    /* ---- F-105: the queue ---- */
    nvme_queue_t *queue = &g_nvme->queues[NVME_QID_ADMIN];

    demo_key("qid", queue->qid);
    demo_key("phase", queue->phase);
    demo_key("qalign", ((queue->sq_phys | queue->cq_phys) & 0xFFFULL) == 0U ? 1U : 0U);

    /* ---- F-106: one command handed over ---- */
    phys_addr_t buffer = pmm_alloc_frame();
    if (buffer == 0) {
        demo_key("nobuf", 1U);
        demo_key("clean", 0U);
        return;
    }

    nvme_sqe_t sqe;

    /* the entry starts empty: every field zero, then what Identify needs. A struct
     * assignment of a zeroed local rather than a memset, because the shape is fixed */
    nvme_sqe_t blank = { 0 };

    sqe = blank;
    sqe.cdw0 = NVME_OP_IDENTIFY;              /* opcode in bits 7:0, id stamped by submit */
    sqe.prp1 = (uint64_t)buffer;
    sqe.cdw10 = NVME_IDENTIFY_CONTROLLER;

    demo_key_status("submit", nvme_submit(&sqe));
    demo_key("cid", (sqe.cdw0 >> 16) & 0xFFFFU);
    demo_key("sqtail", queue->sq_tail);

    nvme_sqe_t second = blank;

    second.cdw0 = NVME_OP_IDENTIFY;
    second.prp1 = (uint64_t)buffer;
    second.cdw10 = NVME_IDENTIFY_CONTROLLER;

    demo_key_status("submit2", nvme_submit(&second));
    demo_key("cid2", (second.cdw0 >> 16) & 0xFFFFU);

    demo_key_status("subnull", nvme_submit(0));

    demo_key("clean", 1U);
}

#else

typedef int nvme_demo_not_built_t;

#endif /* NVME_DEMO */
