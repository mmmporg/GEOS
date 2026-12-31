/* GEOS HDA, F-110 to F-113: the controller, its reset, its command ring, and one verb.
 *
 * The order inside hda_init is the interface's, not a preference: a function that has not
 * had memory decoding turned on answers nothing, a BAR that is not mapped cannot be read,
 * and the command rings cannot be built before CRST has been seen to fall and rise -- a
 * reset in the middle of a ring transfer leaves the controller and the driver pointing at
 * different entries.
 *
 * Every wait in this file is a bounded poll of a mapped register, or a TSC spin with a floor
 * that cannot be too short (HDA_TSC_PER_US_CEILING). A codec that never answers is a
 * `GEO_E_TIMEOUT` a demo can print, not a machine that stops.
 *
 * Sheet gaps, recorded rather than hidden:
 *   - section 6.2 names `GEOS_MMIO_READ16/WRITE16` and none of the family exists in the
 *     tree; the five accessors below are that idiom, local to this driver, as nvme.c has
 *     its own copy for the same reason.
 *   - `g_tsc_per_us` is section 7's variable and the boot calibration that fills it has no
 *     unit in the sheet. It is declared here and defined in game_tick.c; while it is zero,
 *     the delay uses the ceiling, which over-waits and therefore still satisfies ET-09. */

#include "hda.h"

#include <stdint.h>

#include "pci.h"
#include "pmm.h"
#include "vmm.h"

hda_controller_t *g_hda;

/* F-117's ring, section 7 style: data, written by the handler and read by whoever consumes
 * a completion. Its storage lives here because F-110 is the unit that builds it -- the same
 * split nvme.c keeps, where the ring and the handler are one file. */
ring_queue_t g_hda_completion_ring;

static uint8_t g_hda_indices[HDA_COMPLETION_RING];

/* the one controller, statically: a single audio function per machine in v1 */
static hda_controller_t g_hda_storage;

/* section 7's calibration, written by the boot and read here. Zero means "not measured
 * yet", which is why the ceiling below exists. */
extern uint64_t g_tsc_per_us;

/* the window, through a volatile pointer so no access is cached or folded. x86 orders
 * stores to uncached memory, so the only barrier needed is the compiler's. */
static volatile uint8_t *hda_window(void)
{
    return g_hda != 0 ? g_hda->bar : (volatile uint8_t *)0;
}

static uint8_t hda_read8(uint32_t off)
{
    return *(volatile uint8_t *)(hda_window() + off);
}

static uint16_t hda_read16(uint32_t off)
{
    return *(volatile uint16_t *)(hda_window() + off);
}

static uint32_t hda_read32(uint32_t off)
{
    return *(volatile uint32_t *)(hda_window() + off);
}

static void hda_write8(uint32_t off, uint8_t value)
{
    *(volatile uint8_t *)(hda_window() + off) = value;
}

static void hda_write16(uint32_t off, uint16_t value)
{
    *(volatile uint16_t *)(hda_window() + off) = value;
}

static void hda_write32(uint32_t off, uint32_t value)
{
    *(volatile uint32_t *)(hda_window() + off) = value;
}

static void hda_barrier(void)
{
    __asm__ volatile ("" : : : "memory");
}

static uint64_t hda_rdtsc(void)
{
    uint32_t low = 0;
    uint32_t high = 0;

    __asm__ volatile ("rdtsc" : "=a"(low), "=d"(high));

    return ((uint64_t)high << 32) | (uint64_t)low;
}

/* a physical run seen through the direct map: the rings are written by the CPU and read by
 * the controller, so the driver needs both views and only this one is addressable. */
static void *hda_phys_window(uint64_t phys)
{
    return (void *)(uintptr_t)(DIRECT_MAP_BASE + phys);
}

/* the mandatory post-reset wait, ET-09. It is a floor: a shorter wait is a controller that
 * is still resetting when the first command is written. `g_tsc_per_us` when calibrated, the
 * ceiling otherwise -- both cases wait at least 521 µs, because the ceiling assumes a core
 * ten times faster than any that exists.
 *
 * Not static: F-114 resets a stream and needs the same 2 µs, and a second copy of the
 * calibration rule in the other file would be a second place to get it wrong. */
void hda_delay_us(uint32_t us)
{
    uint64_t per_us = g_tsc_per_us != 0 ? g_tsc_per_us : HDA_TSC_PER_US_CEILING;
    uint64_t end = hda_rdtsc() + (uint64_t)us * per_us;

    while (hda_rdtsc() < end) {
        __asm__ volatile ("pause");
    }
}

geos_status_t hda_reset(void)
{
    if (hda_window() == 0) {
        return GEO_E_NODEV;
    }

    /* CRST low, then confirmed low: the bit is the controller's statement that it has
     * stopped, and a write alone is not evidence */
    uint32_t gctl = hda_read32(HDA_GCTL);

    hda_write32(HDA_GCTL, gctl & ~HDA_GCTL_CRST);

    uint32_t i = 0;
    for (; i < HDA_POLL_LIMIT; ++i) {
        if ((hda_read32(HDA_GCTL) & HDA_GCTL_CRST) == 0U) {
            break;
        }
    }

    if (i == HDA_POLL_LIMIT) {
        return GEO_E_TIMEOUT;
    }

    /* and back up, the same way */
    hda_write32(HDA_GCTL, hda_read32(HDA_GCTL) | HDA_GCTL_CRST);

    for (i = 0; i < HDA_POLL_LIMIT; ++i) {
        if ((hda_read32(HDA_GCTL) & HDA_GCTL_CRST) != 0U) {
            break;
        }
    }

    if (i == HDA_POLL_LIMIT) {
        return GEO_E_TIMEOUT;
    }

    /* the controller is out of reset, and is not yet able to answer: ET-09's 521 µs */
    hda_delay_us(HDA_RESET_US);

    return GEO_OK;
}

geos_status_t hda_corb_init(void)
{
    if (g_hda == 0 || hda_window() == 0) {
        return GEO_E_NODEV;
    }

    /* one frame each: 256 commands of four bytes is 1 KiB and 256 responses of eight is
     * 2 KiB, so both fit with room, and a frame is 4 KiB aligned which satisfies the 128
     * byte alignment the interface asks for without an extra rounding step */
    phys_addr_t corb_phys = pmm_alloc_frame();
    if (corb_phys == 0) {
        return GEO_E_NOMEM;
    }

    phys_addr_t rirb_phys = pmm_alloc_frame();
    if (rirb_phys == 0) {
        pmm_free_frame(corb_phys);
        return GEO_E_NOMEM;
    }

    if (((corb_phys | rirb_phys) & (uint64_t)(HDA_RING_ALIGN - 1U)) != 0U) {
        pmm_free_frame(corb_phys);
        pmm_free_frame(rirb_phys);
        return GEO_E_INVAL;
    }

    uint32_t *corb = (uint32_t *)hda_phys_window(corb_phys);
    uint64_t *rirb = (uint64_t *)hda_phys_window(rirb_phys);

    /* a stale command in the ring is a verb nobody sent, answered when the pointer wraps */
    for (uint32_t i = 0; i < HDA_CORB_ENTRIES; ++i) {
        corb[i] = 0U;
    }

    for (uint32_t i = 0; i < HDA_RIRB_ENTRIES; ++i) {
        rirb[i] = 0U;
    }

    g_hda->corb = corb;
    g_hda->rirb = rirb;
    g_hda->corb_phys = (uint64_t)corb_phys;
    g_hda->rirb_phys = (uint64_t)rirb_phys;
    g_hda->corb_wp = 0U;
    g_hda->rirb_rp = 0U;

    /* base addresses first, both halves, then the pointers: a controller told to run before
     * it has an address reads whatever the reset value points at */
    hda_write32(HDA_CORBLBASE, (uint32_t)(corb_phys & 0xFFFFFFFFULL));
    hda_write32(HDA_CORBUBASE, (uint32_t)(corb_phys >> 32));
    hda_write32(HDA_RIRBLBASE, (uint32_t)(rirb_phys & 0xFFFFFFFFULL));
    hda_write32(HDA_RIRBUBASE, (uint32_t)(rirb_phys >> 32));

    hda_write16(HDA_CORBWP, 0U);
    hda_write16(HDA_RIRBWP, 0U);   /* zero clears the response pointer */

    /* both rings live, responses not interrupting: F-113 polls, and an interrupt per verb
     * would be a handler firing inside the poll that is waiting for its own answer.
     *
     * These two are byte registers, not words: CORBCTL is at 0x4C and RIRBCTL at 0x5C, and
     * a 32 bit write there lands on the status and size registers behind them and is dropped
     * by the controller -- which is exactly how the first run of this demo failed. */
    hda_write8(HDA_CORBCTL, HDA_CORBCTL_RUN);
    hda_write8(HDA_RIRBCTL, HDA_RIRBCTL_DMAEN);

    hda_barrier();

    /* the two enables are read back: a ring that did not start is a driver whose every verb
     * would time out, and reporting it here is reporting it with the reason in hand */
    if ((hda_read8(HDA_CORBCTL) & HDA_CORBCTL_RUN) == 0U ||
        (hda_read8(HDA_RIRBCTL) & HDA_RIRBCTL_DMAEN) == 0U) {
        return GEO_E_NODEV;
    }

    return GEO_OK;
}

geos_status_t hda_codec_cmd(uint8_t codec, uint16_t verb, uint16_t payload, uint32_t *resp)
{
    if (resp == 0) {
        return GEO_E_INVAL;
    }

    if (g_hda == 0 || g_hda->corb == 0) {
        return GEO_E_NODEV;
    }

    /* a command word is codec (31:28), node (27:20), verb (19:8), payload (7:0). The verbs
     * whose low byte is zero -- the converter format is the one used here -- carry sixteen
     * bits of payload in 15:0, which only fits because the verb leaves that space empty.
     * Anything else with a payload wider than a byte is refused rather than truncated.
     *
     * The node comes from the four spare bits of the sheet's sixteen bit `verb`: a verb id
     * is twelve bits, and every converter verb has to name the converter. See HDA_VERB_NODE
     * in the header. */
    uint16_t verb_id = HDA_VERB_ID(verb);

    if ((verb_id & 0xFFU) != 0U && payload > 0xFFU) {
        return GEO_E_INVAL;
    }

    uint32_t entry = ((uint32_t)(codec & 0x0FU) << 28) |
                     ((uint32_t)HDA_VERB_NODE_OF(verb) << 20) |
                     ((uint32_t)verb_id << 8) |
                     (uint32_t)payload;

    uint16_t wp = g_hda->corb_wp;

    g_hda->corb[wp] = entry;

    /* the command is in memory before the pointer names it, or the controller reads a word
     * that is still on its way */
    hda_barrier();

    g_hda->corb_wp = (uint16_t)((wp + 1U) & HDA_WP_MASK);

    hda_write16(HDA_CORBWP, g_hda->corb_wp);

    /* the answer is there when the response pointer leaves the read pointer. The pointer is
     * eight bits plus the "response received" flag, so it is the low byte that is compared */
    uint16_t rp = g_hda->rirb_rp;
    uint32_t i = 0;

    for (; i < HDA_POLL_LIMIT; ++i) {
        if ((uint16_t)(hda_read16(HDA_RIRBWP) & HDA_WP_MASK) != rp) {
            break;
        }
    }

    if (i == HDA_POLL_LIMIT) {
        return GEO_E_TIMEOUT;
    }

    /* the entry is 64 bits: the answer in 31:0, the answering codec's address above it */
    uint64_t answer = g_hda->rirb[rp];

    g_hda->rirb_rp = (uint16_t)((rp + 1U) & HDA_WP_MASK);

    *resp = (uint32_t)(answer & 0xFFFFFFFFULL);

    return GEO_OK;
}

void hda_init(void)
{
    g_hda = 0;

    /* the sheet gives this unit no argument, so the function is found here: multimedia
     * audio, class 0x04 subclass 0x03 */
    pci_device_t *device = pci_find_class(0x04U, 0x03U);

    if (device == 0) {
        return;
    }

    if (pci_enable_device(device) != GEO_OK) {
        return;
    }

    pci_bar_t bar;

    if (pci_bar_read(device, 0, &bar) != GEO_OK || bar.is_mmio == 0 || bar.size == 0U) {
        return;
    }

    if (vmm_map_mmio((virt_addr_t)HDA_BAR_VIRT, bar.base, bar.size, GEO_FALSE) != GEO_OK) {
        return;
    }

    g_hda = &g_hda_storage;
    g_hda->bar = (volatile uint8_t *)(uintptr_t)HDA_BAR_VIRT;
    g_hda->codec_mask = 0U;
    g_hda->corb_wp = 0U;
    g_hda->rirb_rp = 0U;
    g_hda->streams = 0U;
    g_hda->lock = 0U;
    g_hda->corb_phys = 0U;
    g_hda->rirb_phys = 0U;
    g_hda->corb = 0;
    g_hda->rirb = 0;

    /* GCAP bits 11:8 are the output stream count. A controller with none cannot play, and
     * the sheet's whole audio path is playback, so it is refused here rather than at the
     * first stream configuration. */
    uint16_t gcap = hda_read16(HDA_GCAP);

    g_hda->streams = (uint16_t)((gcap & HDA_GCAP_OSS_MASK) >> HDA_GCAP_OSS_SHIFT);

    if (g_hda->streams == 0U) {
        return;
    }

    /* the driver is usable from here only if both of these answered; a partial failure
     * leaves `corb` null, and every later unit refuses on that one field */
    if (hda_reset() != GEO_OK) {
        return;
    }

    if (hda_corb_init() != GEO_OK) {
        return;
    }

    /* which codecs are on the link. Read after the reset, because CRST clears it. */
    g_hda->codec_mask = (uint16_t)(hda_read16(HDA_STATESTS) & 0x7FFFU);

    /* stream interrupts enabled at the controller, no codec interrupt: F-117 answers the
     * buffer completion, which is the only event this milestone has a use for. Bit 31 is
     * the controller's own enable and the four group bits are per stream group. */
    hda_write32(HDA_INTCTL, HDA_INTCTL_GIE | HDA_INTCTL_CIE | HDA_INTCTL_ISIE);
    hda_barrier();

    /* the ring F-117 fills is built before the vector that points at it, and the vector is
     * registered here because the handler it names exists -- registering a vector with no
     * handler is a panic, and a vector nobody registered is a completion nobody hears */
    if (ring_queue_init(&g_hda_completion_ring, g_hda_indices, HDA_COMPLETION_RING,
                        (uint16_t)sizeof(uint8_t)) == GEO_OK) {
        (void)isr_register(VEC_AUDIO, hda_irq);
    }
}
