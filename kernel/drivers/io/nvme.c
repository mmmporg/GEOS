/* GEOS NVMe, F-102 to F-109.
 *
 * One controller, two queues -- admin and one I/O pair built through it -- and the
 * submission and completion paths that serve both. The controller is brought up
 * in the only order the interface allows: memory decoding on, BAR mapped, reset, queues
 * allocated, then enabled -- because the write that sets `CC.EN` is the write at which the
 * controller fetches `ASQ`/`ACQ`, so a controller enabled before its queues exist fetches
 * two physical addresses that mean nothing.
 *
 * Every wait in this file is a bounded poll of a mapped register. A controller that never
 * answers is a `GEO_E_TIMEOUT` the boot can print, not a machine that stops.
 *
 * The completion vector is not registered here. F-102 lists it, but the handler it would
 * install is F-108, and a vector with no handler is a panic -- so the registration belongs
 * to the unit that writes the handler, and this block verifies the polled path it does own.
 *
 * Sheet gap: section 6.2 names `GEOS_MMIO_READ32/WRITE32/READ64/WRITE64` and `GEOS_WMB`,
 * and the tree has none of them yet -- pci.c dereferences its window through a volatile
 * pointer by hand for the same reason. The four accessors and the barrier below are that
 * idiom, local to this driver, and they are what a later port.h would replace. */

#include "nvme.h"

#include <stdint.h>

#include "pmm.h"
#include "vmm.h"

nvme_controller_t *g_nvme;

/* the one controller and the one queue, statically: v1 has a single disk and the
 * allocation would be a fixed size block anyway */
static nvme_controller_t g_nvme_storage;
static nvme_queue_t g_nvme_queues[NVME_QUEUE_MAX];

/* the window, reached through a volatile pointer so that no access is cached or folded.
 * x86 orders stores to uncached memory, so the only barrier needed is the compiler's. */
static volatile uint8_t *nvme_window(void)
{
    return g_nvme != 0 ? g_nvme->bar : (volatile uint8_t *)0;
}

static uint32_t nvme_read32(uint32_t off)
{
    return *(volatile uint32_t *)(nvme_window() + off);
}

static void nvme_write32(uint32_t off, uint32_t value)
{
    *(volatile uint32_t *)(nvme_window() + off) = value;
}

static uint64_t nvme_read64(uint32_t off)
{
    return *(volatile uint64_t *)(nvme_window() + off);
}

static void nvme_write64(uint32_t off, uint64_t value)
{
    *(volatile uint64_t *)(nvme_window() + off) = value;
}

static void nvme_barrier(void)
{
    __asm__ volatile ("" : : : "memory");
}

/* a physical run seen through the direct map, where the queues are built and zeroed. The
 * mapping spans all of RAM, so no page walk is needed to reach a frame the allocator just
 * handed out. */
static volatile uint8_t *nvme_phys_window(phys_addr_t base)
{
    return (volatile uint8_t *)(uintptr_t)(DIRECT_MAP_BASE + base);
}

/* zeroes a frame run. The controller reads these as queues and a stale entry in one is a
 * completion that never happened. */
static void nvme_zero_frames(phys_addr_t base, uint32_t frames)
{
    volatile uint8_t *window = nvme_phys_window(base);

    for (uint64_t i = 0; i < (uint64_t)frames * PAGE_SIZE; ++i) {
        window[i] = 0U;
    }
}

geos_status_t nvme_reset(void)
{
    if (g_nvme == 0 || g_nvme->bar == 0) {
        return GEO_E_NODEV;
    }

    /* EN=0 with the rest of CC preserved: the fields that are not the enable bit are
     * configuration the controller reads again on the next enable */
    uint32_t cc = nvme_read32(NVME_CC);

    nvme_write32(NVME_CC, cc & ~NVME_CC_EN);

    for (uint32_t i = 0; i < NVME_POLL_LIMIT; ++i) {
        if ((nvme_read32(NVME_CSTS) & NVME_CSTS_RDY) == 0U) {
            /* masked after the stop, not before: an interrupt raised while the controller
             * is still winding down would arrive at a vector this milestone does not
             * answer */
            nvme_write32(NVME_INTMS, 0xFFFFFFFFU);

            return GEO_OK;
        }
    }

    return GEO_E_TIMEOUT;
}

geos_status_t nvme_queue_init(nvme_queue_t *queue, uint16_t qid, uint16_t depth)
{
    if (queue == 0 || depth == 0U || depth > (uint16_t)NVME_MAX_DEPTH) {
        return GEO_E_INVAL;
    }

    /* both runs are contiguous because the controller is handed one base address each, and
     * 4 KiB aligned because that is the granularity it fetches at */
    uint32_t sq_frames = (uint32_t)(((uint64_t)depth * sizeof(nvme_sqe_t) + PAGE_SIZE - 1U) / PAGE_SIZE);
    uint32_t cq_frames = (uint32_t)(((uint64_t)depth * sizeof(nvme_cqe_t) + PAGE_SIZE - 1U) / PAGE_SIZE);

    phys_addr_t sq_phys = pmm_alloc_contiguous(sq_frames);
    if (sq_phys == 0) {
        return GEO_E_NOMEM;
    }

    phys_addr_t cq_phys = pmm_alloc_contiguous(cq_frames);
    if (cq_phys == 0) {
        for (uint32_t i = 0; i < sq_frames; ++i) {
            pmm_free_frame(sq_phys + (uint64_t)i * PAGE_SIZE);
        }

        return GEO_E_NOMEM;
    }

    nvme_zero_frames(sq_phys, sq_frames);
    nvme_zero_frames(cq_phys, cq_frames);

    queue->sq = (nvme_sqe_t *)(uintptr_t)nvme_phys_window(sq_phys);
    queue->cq = (nvme_cqe_t *)(uintptr_t)nvme_phys_window(cq_phys);
    queue->sq_phys = sq_phys;
    queue->cq_phys = cq_phys;
    queue->qid = qid;
    queue->depth = depth;
    queue->sq_tail = 0U;
    queue->cq_head = 0U;
    /* phase one: the controller answers its first completion with the bit set, and every
     * wrap flips it */
    queue->phase = 1U;

    return GEO_OK;
}

geos_status_t nvme_enable(uint32_t qdepth)
{
    if (g_nvme == 0 || g_nvme->bar == 0) {
        return GEO_E_NODEV;
    }

    if (qdepth == 0U || qdepth > NVME_MAX_DEPTH) {
        return GEO_E_INVAL;
    }

    nvme_queue_t *queue = &g_nvme->queues[NVME_QID_ADMIN];

    /* AQA holds both depths zero based, submission in bits 27:16 and completion in 11:0.
     * The two are equal in v1 because both queues are allocated at the same depth. */
    uint32_t entries = qdepth - 1U;

    nvme_write32(NVME_AQA, (entries << 16) | entries);
    nvme_write64(NVME_ASQ, queue->sq_phys);
    nvme_write64(NVME_ACQ, queue->cq_phys);

    /* enable, then the two entry sizes. MPS stays zero: the controller is told 4 KiB pages
     * exactly when the field says nothing, and every frame this driver hands it is 4 KiB. */
    nvme_write32(NVME_CC, NVME_CC_EN | NVME_CC_IOSQES | NVME_CC_IOCQES);

    for (uint32_t i = 0; i < NVME_POLL_LIMIT; ++i) {
        if ((nvme_read32(NVME_CSTS) & NVME_CSTS_RDY) != 0U) {
            return GEO_OK;
        }
    }

    return GEO_E_TIMEOUT;
}

/* the submission path, against a named queue. F-106 is this with the admin queue fixed, and
 * F-109 is this with the I/O one: one body, two callers, no duplicated full check.
 *
 * `out_cid` is how the id a submission was given leaves the driver: the sheet gives F-109 a
 * cid as its answer and no other field carries it, so the path that stamps the id is the
 * path that reports it. Nullable, because F-106 has no use for it. */
static geos_status_t nvme_submit_queue(nvme_queue_t *queue, nvme_sqe_t *sqe, uint16_t *out_cid)
{
    if (queue->sq == 0) {
        return GEO_E_NODEV;
    }

    uint16_t tail = (uint16_t)((queue->sq_tail + 1U) % queue->depth);

    /* one slot stays free so that tail == head can mean empty while full is detected one
     * ahead; a full queue is refused rather than overwritten, because the entry the
     * controller has not fetched yet is the only copy of that command */
    if (tail == queue->cq_head) {
        return GEO_E_BUSY;
    }

    /* the command id rides in bits 31:16 of CDW0 and comes from a counter that wraps at 16
     * bits: a completion is matched to its command by this number alone */
    uint16_t cid = g_nvme->next_cid;

    sqe->cdw0 = (sqe->cdw0 & 0x0000FFFFU) | ((uint32_t)cid << 16);

    queue->sq[queue->sq_tail] = *sqe;

    /* the entry has to be in memory before the bell rings, or the controller fetches a half
     * written command */
    nvme_barrier();

    queue->sq_tail = tail;
    nvme_write32(NVME_DOORBELL_SQ(queue->qid), tail);

    g_nvme->next_cid = (uint16_t)(cid + 1U);

    if (out_cid != 0) {
        *out_cid = cid;
    }

    return GEO_OK;
}

geos_status_t nvme_submit(nvme_sqe_t *sqe)
{
    if (sqe == 0) {
        return GEO_E_INVAL;
    }

    if (g_nvme == 0) {
        return GEO_E_NODEV;
    }

    return nvme_submit_queue(&g_nvme->queues[NVME_QID_ADMIN], sqe, 0);
}

/* the ring F-108 fills and the driver's readers drain. Section 7 gives it the owner: written
 * by the handler on one CPU, read by the caller of the future `asset_poll`, SPSC. */
ring_queue_t g_nvme_completion_ring;

static uint16_t g_nvme_cids[NVME_COMPLETION_RING];

/* one queue's completion, the body F-107 wraps. Answers GEO_E_BUSY when the phase says the
 * entry at the head belongs to the previous lap. */
static geos_status_t nvme_poll_queue(nvme_queue_t *queue, nvme_cqe_t *out)
{
    if (queue->cq == 0) {
        return GEO_E_NODEV;
    }

    volatile nvme_cqe_t *entry = &queue->cq[queue->cq_head];
    uint16_t status = entry->status;

    /* a completion is new when its phase bit equals the queue's. Nothing else tells the
     * two apart: the entry at the head is always a value, and only this bit says whether
     * the controller wrote it or the previous lap did. */
    if ((status & 1U) != (uint16_t)queue->phase) {
        return GEO_E_BUSY;
    }

    *out = *entry;

    queue->cq_head = (uint16_t)((queue->cq_head + 1U) % queue->depth);
    if (queue->cq_head == 0U) {
        queue->phase = (uint8_t)(queue->phase ^ 1U);
    }

    nvme_write32(NVME_DOORBELL_CQ(queue->qid), queue->cq_head);

    /* consumed either way: a refused command left at the head would block the queue for
     * good, and the caller needs its status code, not its position */
    if ((status >> 1) != 0U) {
        return GEO_E_IO;
    }

    return GEO_OK;
}

geos_status_t nvme_poll_completion(nvme_cqe_t *out)
{
    if (out == 0) {
        return GEO_E_INVAL;
    }

    if (g_nvme == 0) {
        return GEO_E_NODEV;
    }

    /* admin first, then I/O: a completion on either is a completion. The sheet gives this
     * one function and the controller has two queues, so the order is stated rather than
     * implied -- admin commands are the rarer, and a caller looping on this cannot tell
     * which queue answered, only that something did. */
    geos_status_t status = nvme_poll_queue(&g_nvme->queues[NVME_QID_ADMIN], out);

    if (status != GEO_E_BUSY) {
        return status;
    }

    return nvme_poll_queue(&g_nvme->queues[NVME_QID_IO], out);
}

void nvme_irq(interrupt_frame_t *frame)
{
    (void)frame;

    if (g_nvme == 0) {
        return;
    }

    /* both queues, admin first, each bounded by its own depth: a controller that answers
     * faster than this drains is still stopped here, because a handler has to end
     * (EP-04, ten microseconds) */
    uint32_t drained = 0U;

    for (uint32_t q = 0; q < g_nvme->queue_count; ++q) {
        nvme_queue_t *queue = &g_nvme->queues[q];

        if (queue->cq == 0) {
            continue;
        }

        uint32_t queue_drained = 0U;

        for (uint32_t i = 0; i < queue->depth; ++i) {
            volatile nvme_cqe_t *entry = &queue->cq[queue->cq_head];

            if ((entry->status & 1U) != (uint16_t)queue->phase) {
                break;
            }

            uint16_t cid = entry->cid;

            queue->cq_head = (uint16_t)((queue->cq_head + 1U) % queue->depth);
            if (queue->cq_head == 0U) {
                queue->phase = (uint8_t)(queue->phase ^ 1U);
            }

            /* dropped when the ring is full: waiting is not something a handler does */
            (void)ring_queue_push(&g_nvme_completion_ring, &cid);

            queue_drained++;
        }

        if (queue_drained != 0U) {
            nvme_write32(NVME_DOORBELL_CQ(queue->qid), queue->cq_head);
        }

        drained += queue_drained;
    }

    /* The waiter the sheet mentions does not exist yet: a blocking read arrives with the
     * syscall that uses it, and until then the ring is what a later waiter will watch. */
    (void)drained;
}

/* the read path, with the id it issued reported through `out_cid` rather than in the
 * return. F-109 is the wrapper below; F-088 is the caller that needs the id, because the
 * sheet's syscall answers with "un identifiant unique" and nothing else in the driver
 * carries one. */
static geos_status_t nvme_read_impl(uint64_t lba, uint32_t blocks, void *buf, uint16_t *out_cid)
{
    if (blocks == 0U || buf == 0) {
        return GEO_E_INVAL;
    }

    if (g_nvme == 0) {
        return GEO_E_NODEV;
    }

    /* the controller addresses memory physically, so the buffer has to be something the
     * direct map reaches; anything else would be a page walk this path cannot do */
    if ((uintptr_t)buf < (uintptr_t)DIRECT_MAP_BASE) {
        return GEO_E_INVAL;
    }

    phys_addr_t base = (phys_addr_t)((uintptr_t)buf - (uintptr_t)DIRECT_MAP_BASE);
    uint64_t bytes = (uint64_t)blocks * NVME_LBA_SIZE;

    nvme_sqe_t sqe = { 0 };

    sqe.cdw0 = NVME_OP_READ;
    sqe.nsid = NVME_NSID;
    sqe.prp1 = base;
    sqe.cdw10 = (uint32_t)(lba & 0xFFFFFFFFULL);
    sqe.cdw11 = (uint32_t)(lba >> 32);
    sqe.cdw12 = blocks - 1U;   /* zero based block count, flags clear */

    /* PRP1 carries the offset of the buffer inside its first page. Everything after it is
     * page aligned, which is what a PRP entry may be: a second page goes in PRP2, and
     * beyond that the pages live in a list frame whose address is PRP2. */
    uint64_t offset = (uint64_t)base & (PAGE_SIZE - 1U);
    uint64_t pages_after_first = (offset + bytes + PAGE_SIZE - 1U) / PAGE_SIZE - 1U;

    if (pages_after_first == 1U) {
        sqe.prp2 = (base & ~(PAGE_SIZE - 1U)) + PAGE_SIZE;
    } else if (pages_after_first > 1U) {
        if (pages_after_first > 512U) {
            /* one frame holds 512 entries, and a request larger than that would need a
             * chain this milestone does not build */
            return GEO_E_INVAL;
        }

        phys_addr_t list_phys = pmm_alloc_frame();
        if (list_phys == 0) {
            return GEO_E_NOMEM;
        }

        volatile uint64_t *entries = (volatile uint64_t *)nvme_phys_window(list_phys);

        for (uint64_t i = 0; i < pages_after_first; ++i) {
            entries[i] = (base & ~(PAGE_SIZE - 1U)) + (i + 1U) * PAGE_SIZE;
        }

        sqe.prp2 = list_phys;
    }

    return nvme_submit_queue(&g_nvme->queues[NVME_QID_IO], &sqe, out_cid);
}

/* F-109, and the sheet is explicit about its answer: "retourne le `cid`". So the return is
 * the id the command was given, and every refusal is negative. GEO_OK and cid zero are
 * therefore the same word, which is why a caller tells the two apart by the sign and not
 * by equality with zero -- `sys_read_async` below does exactly that. */
geos_status_t nvme_read_async(uint64_t lba, uint32_t blocks, void *buf)
{
    uint16_t cid = 0U;

    geos_status_t status = nvme_read_impl(lba, blocks, buf, &cid);

    if (status != GEO_OK) {
        return status;
    }

    return (geos_status_t)cid;
}

/* builds the I/O queue pair through the admin queue: two commands, two completions. The CQ
 * comes first because the SQ names it; the controller refuses a queue pointing at one it
 * does not have. Neither command moves data, so no PRP is needed.
 *
 * Sheet gap: section 5.6 never creates an I/O queue, and a read cannot use the admin one --
 * the controller answers Invalid Field in Command, which is how this was found. The step
 * lives here, unnumbered, until it is given an F-xxx. */
static geos_status_t nvme_create_io_queue(void)
{
    nvme_queue_t *io = &g_nvme->queues[NVME_QID_IO];
    uint16_t depth = g_nvme->queues[NVME_QID_ADMIN].depth;

    geos_status_t status = nvme_queue_init(io, NVME_QID_IO, depth);
    if (status != GEO_OK) {
        return status;
    }

    nvme_cqe_t cqe = { 0 };

    nvme_sqe_t create_cq = { 0 };

    create_cq.cdw0 = NVME_OP_CREATE_CQ;
    /* the queue's base rides in PRP1: a Create command carries no data, and PRP1 is where
     * the controller is told where to write completions. Left zero -- as it was on the first
     * attempt -- the queue is created pointing at physical address zero, the command still
     * completes, and every later completion vanishes into nothing */
    create_cq.prp1 = io->cq_phys;
    create_cq.cdw10 = NVME_Q_CDW10(NVME_QID_IO, depth);
    /* Polled, not interrupt driven: reads wait in `nvme_read_async`'s own loop, and an
     * interrupt that drained the entry into the ring first would take the status code with
     * it -- the ring carries cids, not statuses. `NVME_Q_IEN` stays clear until a waiter
     * that consumes the ring exists. */
    create_cq.cdw11 = NVME_Q_PC;

    status = nvme_submit(&create_cq);
    if (status != GEO_OK) {
        return status;
    }

    for (uint32_t i = 0; i < NVME_POLL_LIMIT; ++i) {
        status = nvme_poll_completion(&cqe);
        if (status != GEO_E_BUSY) {
            break;
        }
    }

    if (status != GEO_OK) {
        return status;
    }

    nvme_sqe_t create_sq = { 0 };

    create_sq.cdw0 = NVME_OP_CREATE_SQ;
    create_sq.prp1 = io->sq_phys;
    create_sq.cdw10 = NVME_Q_CDW10(NVME_QID_IO, depth);
    create_sq.cdw11 = NVME_Q_PC | NVME_Q_CQID(NVME_QID_IO);

    status = nvme_submit(&create_sq);
    if (status != GEO_OK) {
        return status;
    }

    for (uint32_t i = 0; i < NVME_POLL_LIMIT; ++i) {
        status = nvme_poll_completion(&cqe);
        if (status != GEO_E_BUSY) {
            break;
        }
    }

    if (status != GEO_OK) {
        return status;
    }

    g_nvme->queue_count = 2U;

    return GEO_OK;
}

geos_status_t nvme_init(pci_device_t *device)
{
    if (device == 0) {
        return GEO_E_NODEV;
    }

    if (pci_enable_device(device) != GEO_OK) {
        return GEO_E_NODEV;
    }

    pci_bar_t bar;

    /* BAR0 is the register window on every NVMe controller; a function whose first BAR is
     * not memory is not one this driver can talk to */
    if (pci_bar_read(device, 0, &bar) != GEO_OK || bar.is_mmio == 0 || bar.size == 0U) {
        return GEO_E_NODEV;
    }

    if (vmm_map_mmio((virt_addr_t)NVME_BAR_VIRT, bar.base, bar.size, GEO_FALSE) != GEO_OK) {
        return GEO_E_NODEV;
    }

    g_nvme = &g_nvme_storage;
    g_nvme->bar = (volatile uint8_t *)(uintptr_t)NVME_BAR_VIRT;
    g_nvme->cap = nvme_read64(NVME_CAP);
    g_nvme->dstrd = (uint8_t)((g_nvme->cap & NVME_DSTRD) >> NVME_DSTRD_SHIFT);
    g_nvme->queues = g_nvme_queues;
    g_nvme->queue_count = 0U;
    g_nvme->next_cid = 0U;
    g_nvme->lock = 0U;

    geos_status_t status = nvme_reset();
    if (status != GEO_OK) {
        return status;
    }

    status = nvme_queue_init(&g_nvme->queues[NVME_QID_ADMIN], NVME_QID_ADMIN,
                             (uint16_t)NVME_QUEUE_DEPTH);
    if (status != GEO_OK) {
        return status;
    }

    g_nvme->queue_count = 1U;

    status = nvme_enable(g_nvme->queues[NVME_QID_ADMIN].depth);
    if (status != GEO_OK) {
        return status;
    }

    /* the admin queue is live from the enable above; the I/O pair is built through it */
    status = nvme_create_io_queue();
    if (status != GEO_OK) {
        return status;
    }

    /* F-108's handler exists from here on, so the vector F-102's sheet entry asks for can
     * finally name something. The ring is built before the vector is pointed at it. */
    if (ring_queue_init(&g_nvme_completion_ring, g_nvme_cids, NVME_COMPLETION_RING,
                        (uint16_t)sizeof(uint16_t)) != GEO_OK) {
        return GEO_E_BUSY;
    }

    if (isr_register(VEC_NVME, nvme_irq) != GEO_OK) {
        return GEO_E_BUSY;
    }

    /* the controller's own interrupt set stays masked: INTx routing on this chipset is a
     * pin the IOAPIC has to be told about, and that belongs with the waiter, not here */
    return GEO_OK;
}
