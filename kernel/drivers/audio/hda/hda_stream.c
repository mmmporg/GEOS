/* GEOS HDA streams, F-114 to F-117: one playback stream, its descriptor list, and the
 * completion interrupt that says the list has been read.
 *
 * A stream is four registers and a list. The registers say which stream tag the codec
 * listens to, the length to move and the last descriptor to read; the list says where the
 * bytes are. Nothing here copies samples: the controller fetches them by physical address,
 * which is the whole reason a game frame can hand over a buffer and go on building the next
 * one.
 *
 * The list is written once per buffer and the last entry alone carries `ioc`, so exactly one
 * completion arrives per submission. Marking several would ring the interrupt several times
 * for one buffer, and the ring F-117 fills carries stream indices, not buffer positions --
 * a second identical index would be indistinguishable from a second buffer.
 *
 * Sheet gaps, recorded rather than hidden:
 *   - section 2.4's `hda_stream_t` has no field for the bytes per frame, and F-115 needs one
 *     to split a buffer into whole frames; `frame_bytes` is added and explained in the
 *     header.
 *   - the format word (SDnFMT) is not named by any constant in section 3.7, so the encoding
 *     is written below, bit by bit, where it is built.
 *   - F-114 is told to fill SDnCBL, and it has no length to fill it with: the count belongs
 *     to a buffer, so it is zero here and F-115 writes it. */

#include "hda.h"

#include <stdint.h>

#include "pmm.h"
#include "vmm.h"

/* the base of a stream's own register block. Every descriptor is the same 0x20 apart, which
 * is what HDA_SD_BASE alone does not say. */
static uint32_t hda_sd_base(uint8_t index)
{
    return HDA_SD_BASE + (uint32_t)index * HDA_SD_STRIDE;
}

static uint32_t hda_sd_read32(hda_stream_t *stream, uint32_t off)
{
    return *(volatile uint32_t *)(stream->bar + hda_sd_base(stream->index) + off);
}

static void hda_sd_write16(hda_stream_t *stream, uint32_t off, uint16_t value)
{
    *(volatile uint16_t *)(stream->bar + hda_sd_base(stream->index) + off) = value;
}

static void hda_sd_write32(hda_stream_t *stream, uint32_t off, uint32_t value)
{
    *(volatile uint32_t *)(stream->bar + hda_sd_base(stream->index) + off) = value;
}

/* the sample size field of a format word: bits 6:4, four values of a fixed table and one
 * for 32 bit samples. A size the table does not have cannot be encoded, which is why the
 * caller checks first and this function never returns a guess. */
static uint16_t hda_size_code(uint8_t bits)
{
    switch (bits) {
    case 8U:  return 0U;
    case 16U: return 1U;
    case 20U: return 2U;
    case 24U: return 3U;
    case 32U: return 4U;
    default:  return 0xFFFFU;
    }
}

/* one stream's format word: bit 14 selects the 44.1 kHz base, bits 13:11 and 10:8 the
 * multiplier and divisor around it, bits 6:4 the sample size and bits 3:0 channels minus
 * one. v1 runs at 48 kHz, so the base rate bit, the multiplier and the divisor are all zero
 * and the word is the two counts it takes to describe the samples. */
static uint16_t hda_format_word(audio_format_t format)
{
    uint16_t size = hda_size_code(format.bits);

    if (size == 0xFFFFU) {
        return 0U;
    }

    return (uint16_t)((uint16_t)(size << 4) | (uint16_t)(format.channels - 1U));
}

geos_status_t hda_stream_config(hda_stream_t *stream, uint8_t stream_id, audio_format_t format)
{
    if (stream == 0) {
        return GEO_E_INVAL;
    }

    if (g_hda == 0 || g_hda->bar == 0 || g_hda->corb == 0) {
        return GEO_E_NODEV;
    }

    if (stream_id >= HDA_MAX_STREAMS || stream_id >= g_hda->streams) {
        return GEO_E_INVAL;
    }

    /* the three things a format word cannot express wrongly and silently: a rate it has no
     * divider for, a channel count the field cannot hold, a sample size with no code */
    if (format.rate != AUDIO_RATE_V1 || format.channels == 0U || format.channels > 8U) {
        return GEO_E_INVAL;
    }

    if (hda_size_code(format.bits) == 0xFFFFU) {
        return GEO_E_INVAL;
    }

    stream->index = stream_id;
    /* the tag and the stream number are the same number in v1: one stream, one codec
     * converter, and the verb that tells the converter which tag to listen to is given the
     * same value by the caller */
    stream->stream_id = stream_id;
    stream->frame_bytes = (uint16_t)((uint16_t)format.channels * (uint16_t)(format.bits / 8U));
    stream->running = 0U;
    stream->position = 0U;
    stream->cbl = 0U;
    stream->bar = g_hda->bar;

    /* the descriptor list: one frame holds all 256 entries of 16 bytes, and a frame is 4 KiB
     * aligned, which is more than the 128 byte alignment the interface asks for */
    if (stream->bdle == 0) {
        phys_addr_t bdle_phys = pmm_alloc_frame();

        if (bdle_phys == 0) {
            return GEO_E_NOMEM;
        }

        hda_bdle_t *list = (hda_bdle_t *)(uintptr_t)(DIRECT_MAP_BASE + bdle_phys);

        for (uint32_t i = 0; i < HDA_BDL_ENTRIES; ++i) {
            list[i].address = 0U;
            list[i].length = 0U;
            list[i].ioc = 0U;
        }

        stream->bdle = list;
        stream->bdle_phys = (uint64_t)bdle_phys;
        stream->entries = (uint16_t)HDA_BDL_ENTRIES;
    }

    /* reset first, and confirmed: a stream still running while its registers are rewritten
     * is a stream reading a descriptor list that is half the new one */
    hda_sd_write32(stream, HDA_SD_CTL, HDA_SD_CTL_SRST);
    hda_delay_us(2U);
    hda_sd_write32(stream, HDA_SD_CTL, 0U);

    uint32_t i = 0;
    for (; i < HDA_POLL_LIMIT; ++i) {
        if ((hda_sd_read32(stream, HDA_SD_CTL) & HDA_SD_CTL_SRST) == 0U) {
            break;
        }
    }

    if (i == HDA_POLL_LIMIT) {
        return GEO_E_TIMEOUT;
    }

    /* the list, then the length and the last index, then the format and the tag. CBL is zero
     * until a buffer is written: the controller moves what it is told, and told zero it
     * moves nothing. */
    hda_sd_write32(stream, HDA_SD_BDPL, (uint32_t)(stream->bdle_phys & 0xFFFFFFFFULL));
    hda_sd_write32(stream, HDA_SD_BDPU, (uint32_t)(stream->bdle_phys >> 32));
    hda_sd_write32(stream, HDA_SD_CBL, 0U);
    hda_sd_write16(stream, HDA_SD_LVI, 0U);
    hda_sd_write16(stream, HDA_SD_FMT, hda_format_word(format));

    /* output direction (bit 24 clear), the tag in 7:4, the stream number in 23:20, and the
     * completion interrupt enabled so that the last descriptor of a list raises one */
    hda_sd_write32(stream, HDA_SD_CTL,
                   HDA_SD_CTL_IOCE |
                   ((uint32_t)stream->stream_id << HDA_SD_TAG_SHIFT) |
                   ((uint32_t)stream->index << HDA_SD_STRM_SHIFT));

    return GEO_OK;
}

geos_status_t hda_stream_write(hda_stream_t *stream, const void *pcm, uint32_t len)
{
    if (stream == 0 || pcm == 0 || len == 0U) {
        return GEO_E_INVAL;
    }

    if (stream->bdle == 0) {
        return GEO_E_NODEV;
    }

    /* rewriting a list the controller is walking is a desynchronised stream, not a shorter
     * one: the run has to be stopped first (F-116 starts it, this only refuses) */
    if (stream->running != 0U) {
        return GEO_E_BUSY;
    }

    /* whole frames only: a descriptor that ends in half a frame is the codec playing a
     * sample it never received */
    if ((len % stream->frame_bytes) != 0U) {
        return GEO_E_INVAL;
    }

    /* the controller reads physical memory, so the buffer has to be something the direct map
     * reaches, and section 2.4 requires every descriptor address to be 128 byte aligned */
    if ((uintptr_t)pcm < (uintptr_t)DIRECT_MAP_BASE) {
        return GEO_E_INVAL;
    }

    if (((uintptr_t)pcm & 127U) != 0U) {
        return GEO_E_INVAL;
    }

    uint32_t offset = 0U;
    uint16_t count = 0U;

    while (offset < len) {
        if (count >= stream->entries) {
            /* the list is full: the caller submits what is left as the next buffer, which is
             * what a completion tells it to do */
            return GEO_E_BUSY;
        }

        uint32_t remaining = len - offset;
        /* 16 KiB is the bound this driver keeps per entry; it is a multiple of 128, so the
         * next address stays aligned without a rounding step, and the final entry may be
         * shorter because it is the tail and nothing follows it */
        uint32_t chunk = remaining > HDA_BDLE_MAX_BYTES ? HDA_BDLE_MAX_BYTES : remaining;

        stream->bdle[count].address = (uint64_t)(((uintptr_t)pcm + offset) - (uintptr_t)DIRECT_MAP_BASE);
        stream->bdle[count].length = chunk;
        stream->bdle[count].ioc = 0U;

        offset += chunk;
        count++;
    }

    /* one completion per buffer: the flag on the last entry only, so the interrupt cannot
     * arrive before the samples it is about have been read */
    stream->bdle[count - 1U].ioc = HDA_BDLE_IOC;

    /* every descriptor in memory before the registers name them */
    __asm__ volatile ("" : : : "memory");

    hda_sd_write16(stream, HDA_SD_LVI, (uint16_t)(count - 1U));
    hda_sd_write32(stream, HDA_SD_CBL, len);

    stream->position = (uint32_t)(count - 1U);
    stream->cbl = len;

    return GEO_OK;
}

void hda_stream_start(hda_stream_t *stream)
{
    if (stream == 0 || stream->bdle == 0 || stream->bar == 0) {
        return;
    }

    /* every descriptor is already in memory; this write is the one that makes the controller
     * read them, which is why it comes last and alone */
    uint32_t ctl = hda_sd_read32(stream, HDA_SD_CTL);

    hda_sd_write32(stream, HDA_SD_CTL, (ctl & ~HDA_SD_CTL_SRST) | HDA_SD_CTL_RUN);

    stream->running = 1U;
}

void hda_irq(interrupt_frame_t *frame)
{
    (void)frame;

    if (g_hda == 0 || g_hda->bar == 0) {
        return;
    }

    /* bounded by the stream count the controller reported: sixteen reads at most, so the
     * handler ends whatever the device does (EP-04) */
    uint16_t streams = g_hda->streams;

    if (streams > (uint16_t)HDA_MAX_STREAMS) {
        streams = (uint16_t)HDA_MAX_STREAMS;
    }

    for (uint16_t i = 0; i < streams; ++i) {
        uint32_t base = hda_sd_base((uint8_t)i);
        volatile uint8_t *status = g_hda->bar + base + HDA_SD_STS;
        uint8_t bits = *status;

        if ((bits & (HDA_SD_STS_BCIS | HDA_SD_STS_FIFOE | HDA_SD_STS_DESE)) == 0U) {
            continue;
        }

        /* write one to clear: the bit is held until software says it saw it, and an
         * unclear bit is an interrupt that fires again immediately */
        *status = bits;

        uint8_t index = (uint8_t)i;

        /* dropped when the ring is full: a handler does not wait */
        (void)ring_queue_push(&g_hda_completion_ring, &index);
    }
}
