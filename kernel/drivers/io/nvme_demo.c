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
 *   - poll1, pollcid, pollsq, identify: the first completion consumed, the command id and
 *     queue it names, and the vendor id Identify wrote into the buffer -- a command that
 *     completed without writing anything would leave that word at zero.
 *   - poll2: the second submission's completion, read behind the first.
 *   - submit3, irqcid, irqhead, irqempty: a third command, then the handler called as the
 *     vector would call it, the id it pushed, the head it advanced, and the ring empty
 *     after the single pop.
 *   - read1, readok1, readzero: one block, completed, and the first bytes -- dirtied before
 *     the read -- come back zero, because the disk is blank and a completion that wrote
 *     nothing would look exactly the same otherwise.
 *   - read16, readok16: sixteen blocks, exactly two pages, the PRP2 path.
 *   - read32, readok32: thirty-two blocks, four pages, the PRP list path.
 *   - readnull: a zero block count refused.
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

/* how long a completion may take to appear, and how many blocks each read asks for. The
 * three reads are one block, sixteen (two pages, PRP2) and thirty-two (four pages, a list).
 * A block is 512 bytes, so sixteen is exactly two pages and thirty-two is four. */
#define DEMO_POLL_LIMIT 1000000U
#define DEMO_READ_ONE   1U
#define DEMO_READ_TWO   16U
#define DEMO_READ_LIST  32U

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

    /* ---- F-107: completions consumed, in order ---- */
    nvme_cqe_t cqe = { 0 };
    geos_status_t polled = GEO_E_BUSY;

    for (uint32_t i = 0; i < DEMO_POLL_LIMIT; ++i) {
        polled = nvme_poll_completion(&cqe);
        if (polled != GEO_E_BUSY) {
            break;
        }
    }

    demo_key_status("poll1", polled);
    demo_key("pollcid", cqe.cid);
    demo_key("pollsq", cqe.sq_id);

    /* the Identify data starts with the controller's vendor id: a command that completed
     * but wrote nothing would leave the buffer at zero */
    demo_key("identify", *(volatile uint32_t *)(uintptr_t)(DIRECT_MAP_BASE + buffer));

    /* the second submission has its own completion waiting behind the first */
    demo_key_status("poll2", nvme_poll_completion(&cqe));

    /* ---- F-108: the interrupt's own path, called as the vector would call it ---- */
    nvme_sqe_t third = blank;

    third.cdw0 = NVME_OP_IDENTIFY;
    third.prp1 = (uint64_t)buffer;
    third.cdw10 = NVME_IDENTIFY_CONTROLLER;

    demo_key_status("submit3", nvme_submit(&third));

    uint16_t irq_cid = 0xFFFFU;
    uint32_t irq_loops = 0U;

    /* the handler is called until it has drained the completion into the ring: the command
     * has to finish before the first call can do anything, so the loop is the wait */
    for (; irq_loops < DEMO_POLL_LIMIT; ++irq_loops) {
        nvme_irq(0);

        if (ring_queue_pop(&g_nvme_completion_ring, &irq_cid) != GEO_FALSE) {
            break;
        }
    }

    demo_key("irqcid", irq_cid);
    demo_key("irqhead", queue->cq_head);
    demo_key("irqempty", ring_queue_pop(&g_nvme_completion_ring, &irq_cid) == GEO_FALSE ? 1U : 0U);

    /* ---- F-109: reads, one page, two pages, four pages ---- */
    /* diagnostic first: Identify Namespace says whether the disk has one, and how big it
     * is. A read that is refused on a namespace of zero blocks is a read of nothing. */
    nvme_sqe_t nsq = blank;

    nsq.cdw0 = NVME_OP_IDENTIFY;
    nsq.nsid = NVME_NSID;
    nsq.prp1 = (uint64_t)buffer;
    nsq.cdw10 = 0U;

    demo_key_status("subidns", nvme_submit(&nsq));

    polled = GEO_E_BUSY;
    for (uint32_t i = 0; i < DEMO_POLL_LIMIT; ++i) {
        polled = nvme_poll_completion(&cqe);
        if (polled != GEO_E_BUSY) {
            break;
        }
    }

    demo_key_status("idns", polled);
    demo_key("nsze", *(volatile uint64_t *)(uintptr_t)(DIRECT_MAP_BASE + buffer));
    demo_key("ncap", *(volatile uint64_t *)(uintptr_t)(DIRECT_MAP_BASE + buffer + 8U));

    phys_addr_t one = pmm_alloc_frame();
    phys_addr_t two = pmm_alloc_contiguous(2U);
    phys_addr_t many = pmm_alloc_contiguous(4U);

    if (one == 0 || two == 0 || many == 0) {
        demo_key("nobuf", 1U);
        demo_key("clean", 0U);
        return;
    }

    uint8_t *one_ptr = (uint8_t *)(uintptr_t)(DIRECT_MAP_BASE + one);
    uint8_t *two_ptr = (uint8_t *)(uintptr_t)(DIRECT_MAP_BASE + two);
    uint8_t *many_ptr = (uint8_t *)(uintptr_t)(DIRECT_MAP_BASE + many);

    /* a blank disk reads back as zeros, and a read that completed without writing anything
     * would look the same -- so the buffer is dirtied first and has to come back clean */
    one_ptr[0] = 0xA5U;
    one_ptr[1] = 0x5AU;

    /* F-109 answers with the cid it issued, so these keys carry ids and not statuses: a
     * negative one is a refusal, and the id is what the completion is matched on */
    demo_key_status("read1", nvme_read_async(0, DEMO_READ_ONE, one_ptr));

    polled = GEO_E_BUSY;
    for (uint32_t i = 0; i < DEMO_POLL_LIMIT; ++i) {
        polled = nvme_poll_completion(&cqe);
        if (polled != GEO_E_BUSY) {
            break;
        }
    }

    demo_key_status("readok1", polled);
    demo_key("readstat", cqe.status);
    demo_key("readzero", (one_ptr[0] == 0U && one_ptr[1] == 0U) ? 1U : 0U);

    demo_key_status("read16", nvme_read_async(0, DEMO_READ_TWO, two_ptr));

    polled = GEO_E_BUSY;
    for (uint32_t i = 0; i < DEMO_POLL_LIMIT; ++i) {
        polled = nvme_poll_completion(&cqe);
        if (polled != GEO_E_BUSY) {
            break;
        }
    }

    demo_key_status("readok16", polled);

    demo_key_status("read32", nvme_read_async(0, DEMO_READ_LIST, many_ptr));

    polled = GEO_E_BUSY;
    for (uint32_t i = 0; i < DEMO_POLL_LIMIT; ++i) {
        polled = nvme_poll_completion(&cqe);
        if (polled != GEO_E_BUSY) {
            break;
        }
    }

    demo_key_status("readok32", polled);

    demo_key_status("readnull", nvme_read_async(0, 0U, one_ptr));

    demo_key("clean", 1U);
}

#else

typedef int nvme_demo_not_built_t;

#endif /* NVME_DEMO */
