/* GEOS NVMe, F-102 to F-106.
 *
 * One controller, one admin queue, and the submission path. The controller is brought up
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

geos_status_t nvme_submit(nvme_sqe_t *sqe)
{
    if (sqe == 0) {
        return GEO_E_INVAL;
    }

    if (g_nvme == 0) {
        return GEO_E_NODEV;
    }

    nvme_queue_t *queue = &g_nvme->queues[NVME_QID_ADMIN];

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

    /* VEC_NVME is F-108's to register: the handler it installs is that unit, and this one
     * must not point the controller at a vector nobody answers while polling is the path
     * being verified. The controller's own interrupt set is masked by nvme_reset and stays
     * masked until then. */
    return GEO_OK;
}
