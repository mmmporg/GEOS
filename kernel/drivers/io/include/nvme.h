/* GEOS NVMe.
 * F-102 to F-109: the disk the engine streams assets from. One controller, an admin
 * queue, and the submission path every later read rides on.
 *
 * Everything here speaks to the controller through one BAR and a pair of doorbells. The
 * registers are a fixed map of 64-bit values at offsets the sheet names; the queues are
 * memory the driver allocates and the controller reads by physical address, which is why
 * `ASQ`/`ACQ` are physical and `sq`/`cq` in `nvme_queue_t` are their virtual twins.
 *
 * The phase bit is the whole completion protocol. A CQE is valid when its bit 0 equals
 * the queue's current phase, and the phase flips when the head wraps; a poll that only
 * compared counts would read a stale entry as new.
 *
 * Sheet gaps, recorded rather than hidden:
 *   - section 3.7 names `NVME_DOORBELL_SQ(qid)` but no completion doorbell. The CQ bell is
 *     the odd numbered slot of the same pair, so `NVME_DOORBELL_CQ` is derived with the
 *     same arithmetic.
 *   - `INTMS`/`INTMC` are used by F-103 and named nowhere. They are the interrupt mask
 *     set/clear pair at 0x0C and 0x10.
 *   - the sheet's `nvme_controller_t` is 256 bytes; `bar`, `cap`, `dstrd`, `queues`,
 *     `queue_count`, `next_cid` and `lock` are 41 bytes of it, and the rest is alignment,
 *     because the structure is stated `aligned(64)` and one structure per cache line pair
 *     is the reason. */

#ifndef GEOS_NVME_H
#define GEOS_NVME_H

#include <stdint.h>

#include "kernel/port.h"
#include "pci.h"
#include "status.h"

/* the controller's register map, as offsets from BAR0 */
#define NVME_CAP  0x00U
#define NVME_VS   0x08U
#define NVME_INTMS 0x0CU
#define NVME_INTMC 0x10U
#define NVME_CC   0x14U
#define NVME_CSTS 0x1CU
#define NVME_AQA  0x24U
#define NVME_ASQ  0x28U
#define NVME_ACQ  0x30U

/* CAP splits: the queue depth in bits 15:0 as a zero based count, the doorbell stride in
 * bits 35:32 as a shift of four bytes. A stride of 0 is four byte bells, one is eight. */
#define NVME_MQES       0x0000FFFFULL
#define NVME_MQES_SHIFT 0U
#define NVME_DSTRD      0x0000000F00000000ULL
#define NVME_DSTRD_SHIFT 32U

/* CC bits: the enable bit, and the two entry size fields as log2 minus one -- 6 for a 64
 * byte submission entry, 4 for a 16 byte completion. MPS stays zero: 4 KiB pages. */
#define NVME_CC_EN      (1U << 0)
#define NVME_CC_IOSQES  (6U << 16)
#define NVME_CC_IOCQES  (4U << 20)

/* CSTS bit 0: ready. Set by the controller once CC.EN is written and the queues are in
 * place, cleared once it has stopped. */
#define NVME_CSTS_RDY (1U << 0)

/* the doorbells. One pair per queue, submission first, four bytes times the stride
 * apart; the completion bell is the odd slot. */
#define NVME_DOORBELL_SQ(qid) (0x1000U + (2U * (qid)) * (4U << g_nvme->dstrd))
#define NVME_DOORBELL_CQ(qid) (0x1000U + (2U * (qid) + 1U) * (4U << g_nvme->dstrd))

/* the depth actually used: what the controller reports plus one, capped at the 1024 the
 * specification of the interface allows a queue to be. */
#define NVME_QUEUE_DEPTH (uint32_t)((g_nvme->cap & NVME_MQES) + 1ULL > 1024ULL \
                                    ? 1024U : (uint32_t)((g_nvme->cap & NVME_MQES) + 1ULL))

/* the largest depth a queue can have, and the frame count that takes at 4 KiB: the
 * submission entries are 64 bytes each and the completions 16. */
#define NVME_MAX_DEPTH 1024U
#define NVME_SQ_FRAMES 16U
#define NVME_CQ_FRAMES 4U

/* how long a reset or an enable may take before the controller is called dead. A real
 * controller answers in milliseconds; a million reads of a mapped register is far past
 * that and still finite. */
#define NVME_POLL_LIMIT 0x100000U

/* the opcodes this milestone uses: read, identify, and nothing else yet */
#define NVME_OP_READ     0x02U
#define NVME_OP_IDENTIFY 0x06U

/* identify's CDW10: the namespace list is 0, the controller itself is 1 */
#define NVME_IDENTIFY_CONTROLLER 0x01U

/* the admin queue id, and the one window every controller's BAR is mapped at. The base is
 * fixed per driver for the same reason the ECAM window is: one controller in v1, and a
 * second one would need an allocator this milestone does not have. */
#define NVME_QID_ADMIN 0U
#define NVME_BAR_VIRT  0xFFFF920000000000ULL

/* the one queue this milestone keeps: admin. A second would need an id per core. */
#define NVME_QUEUE_MAX 1U

/* section 2.4: one submission entry, 64 bytes. `cdw0` packs opcode (7:0), fuse (9:8),
 * psdt (11:10) and the command id (31:16), which is why the driver sets the id by ORing
 * into the top half rather than into a field of its own. */
typedef struct {
    uint32_t cdw0;
    uint32_t nsid;
    uint64_t rsvd;
    uint64_t mptr;
    uint64_t prp1;
    uint64_t prp2;
    uint32_t cdw10;
    uint32_t cdw11;
    uint32_t cdw12;
    uint32_t cdw13;
    uint32_t cdw14;
    uint32_t cdw15;
} nvme_sqe_t;

GEOS_STATIC_ASSERT(sizeof(nvme_sqe_t) == 64, "nvme_sqe_t is 64 bytes");

/* section 2.4: one completion entry, 16 bytes. `status` bit 0 is the phase, bits 15:1
 * are the status code, so a non zero code is `status >> 1`. */
typedef struct {
    uint32_t dw0;
    uint32_t dw1;
    uint16_t sq_head;
    uint16_t sq_id;
    uint16_t cid;
    uint16_t status;
} nvme_cqe_t;

GEOS_STATIC_ASSERT(sizeof(nvme_cqe_t) == 16, "nvme_cqe_t is 16 bytes");

/* section 2.4: the PRP list, one frame holding 512 addresses. Used by F-109 for transfers
 * larger than two pages. */
typedef struct {
    uint64_t entries[512];
} nvme_prp_list_t;

GEOS_STATIC_ASSERT(sizeof(nvme_prp_list_t) == 4096, "the PRP list is one frame");

/* section 2.4: one queue, 64 bytes. The physical addresses are what ASQ/ACQ hold, the
 * virtual ones are what the CPU writes through; both are kept because the trip back
 * through the direct map is a page table walk the submission path does not need. */
typedef struct {
    nvme_sqe_t *sq;
    nvme_cqe_t *cq;
    uint64_t sq_phys;
    uint64_t cq_phys;
    uint16_t qid;
    uint16_t depth;
    uint16_t sq_tail;
    uint16_t cq_head;
    uint8_t phase;
    uint8_t pad[23];
} nvme_queue_t;

GEOS_STATIC_ASSERT(sizeof(nvme_queue_t) == 64, "nvme_queue_t is 64 bytes");

/* section 2.4: one controller, 256 bytes, 64 aligned. The lock is a word rather than the
 * ticket the sheet's macro produces because a single CPU never contends for it in v1; the
 * field exists so the shape does not change when it does. */
typedef struct {
    volatile uint8_t *bar;
    uint64_t cap;
    uint8_t dstrd;
    uint8_t pad0[7];
    nvme_queue_t *queues;
    uint32_t queue_count;
    uint16_t next_cid;
    uint16_t pad1;
    uint32_t lock;
    uint8_t pad2[212];
} nvme_controller_t;

GEOS_STATIC_ASSERT(sizeof(nvme_controller_t) == 256, "nvme_controller_t is 256 bytes");

extern nvme_controller_t *g_nvme;

/* F-102. Turns a discovered function into a working controller: enables memory and bus
 * master, reads BAR0, maps it non cached, resets, brings up the admin queue, enables, and
 * registers the completion vector.
 *
 * The order is forced by the interface: the queues have to exist before `CC.EN` because
 * the controller fetches `ASQ`/`ACQ` on the write that starts it, and the reset has to
 * come before both or it clears what was just built. */
geos_status_t nvme_init(pci_device_t *device);

/* F-103. `CC.EN=0`, then a bounded poll for `CSTS.RDY==0`, then every interrupt masked.
 * A controller that will not stop is not reset again -- it is reported. */
geos_status_t nvme_reset(void);

/* F-104. `AQA`, `ASQ`, `ACQ`, then `CC` with enable and both entry sizes, then a bounded
 * poll for `CSTS.RDY==1`. */
geos_status_t nvme_enable(uint32_t qdepth);

/* F-105. Two contiguous frame runs, 4 KiB aligned, phase one, both indices zero. */
geos_status_t nvme_queue_init(nvme_queue_t *queue, uint16_t qid, uint16_t depth);

/* F-106. Stamps the command id, copies the entry into the submission queue, and rings the
 * bell. Never waits: a full queue is `GEO_E_BUSY` and the caller retries after a
 * completion. */
geos_status_t nvme_submit(nvme_sqe_t *sqe);

#endif /* GEOS_NVME_H */
