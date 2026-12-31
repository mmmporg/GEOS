/* The demo of F-110 to F-117: the controller found, stopped, given its command rings, asked a
 * verb, and then laid out a playback stream and started it.
 *
 * This file was written after the driver, not before it, and that is the one place this block
 * breaks PD-03. The reason is recorded because it will happen again with device drivers: the
 * behaviour of the emulated controller had to be discovered before a test could assert
 * anything about it, and the first six assumptions below were wrong. What stands here is
 * therefore an instrument, not a proof, until the codec path answers somewhere.
 *
 * What each key is the evidence of:
 *
 *   - sctl, sstr, sbdle, sfmt: the four structures at the widths section 2.4 and 2.5 give
 *     them. A driver whose register block is 128 bytes and whose descriptor is 16 proves
 *     nothing about the layout a codec reads, so the numbers are printed.
 *   - found, id, pid: a function of class 0x04/0x03 exists, and which one it is.
 *   - init: hda_init got as far as building the command ring -- reset and ring both answered.
 *   - streams, gcap, statests, barphys, barsize: the output stream count, the raw capability
 *     word, which codecs answered the reset, and where the window is.
 *   - reset, reseticks, crst: a second reset under command, the TSC the 521 µs of ET-09 cost,
 *     and CRST read back from the window rather than taken from the status.
 *   - wiped: after a reset the command ring no longer runs. This is the evidence that the
 *     reset reached the device, and it is why F-112 runs after F-111 and not before.
 *   - recorb, corbctl, rirbctl, calign: the two rings enabled (run, DMA), and their physical
 *     addresses 128 byte aligned.
 *   - verb1, vid, verb2, nodes: one root verb and its answer. `codec` is 1 when the codec
 *     answered at all; on the emulator available here it is 0 and everything downstream that
 *     needs a converter is reported rather than claimed.
 *   - verbbad, verbnull: a payload too wide for a verb whose low byte is not zero, and a null
 *     answer pointer, both refused before the ring sees them.
 *   - corbwp, corbmem: the command pointer moved and the command word is in the ring in
 *     memory -- the driver's side of a verb, independent of whether the device consumes it.
 *   - dac, daccap: the node found by asking every node what kind of widget it is; the first
 *     output converter is the only thing a playback stream can be attached to.
 *   - setstr, setfmt: the two verbs that make that converter listen.
 *   - sconfig, framebytes, bdle_align: the stream laid out -- 4 bytes per frame at 48 kHz
 *     stereo 16 bit, its descriptor list 128 byte aligned.
 *   - badfmt, sbad, badalign: a 44.1 kHz format, a null stream and an odd buffer address all
 *     refused.
 *   - swrite, lvi, cbl: one buffer of 4096 bytes accepted, the last descriptor index and the
 *     byte count the controller was told.
 *   - start, runbit: SDnCTL.RUN set, read back from the descriptor.
 *   - bcics: the controller finished reading the list. This is the only proof that the
 *     descriptors were right, and it is what a codec that never answers costs.
 *   - irq1, irqidx, irq2: the handler, called as the vector would call it, pushed the stream
 *     index into the ring, and the ring gives it back exactly once. On a completion that never
 *     came, the pop is empty and says so.
 *   - swrun: a write while the stream runs is refused.
 *   - clean: reached only if every step answered the way this file expects. On an emulator
 *     whose HDA never consumes a command it stays 0, and that is the honest verdict. */

#ifdef HDA_DEMO

#include <stdint.h>

#include "cpu_local.h"
#include "gdt_tss.h"
#include "hda.h"
#include "idt.h"
#include "kernel/kernel_main.h"
#include "kernel/port.h"
#include "pci.h"
#include "pmm.h"
#include "scheduler.h"
#include "serial.h"
#include "vmm.h"

/* the two MCFG windows QEMU's firmware uses, tried in the order the other demos try them:
 * MCFG is not parsed yet, so the base is the one that answers */
#define DEMO_MCFG_Q35 0xB0000000ULL
#define DEMO_MCFG_PC  0xE0000000ULL

#define DEMO_CLASS_MULTIMEDIA 0x04U
#define DEMO_SUBCLASS_AUDIO   0x03U

/* the node range F-113's four bits can name */
#define DEMO_NODE_FIRST 0x02U
#define DEMO_NODE_LAST  0x0FU

/* the one stream this demo runs, and its tag: the same number, because a tag is what the codec
 * was told and a stream number is what the descriptor carries */
#define DEMO_STREAM 1U

/* 1024 frames of 48 kHz stereo 16 bit is 4096 bytes and 21.3 ms of audio */
#define DEMO_PCM_BYTES 4096U

/* five hundred million TSC ticks is between a tenth and half a second on every core between 1
 * and 5 GHz: more than twenty times the buffer, and still bounded */
#define DEMO_WAIT_TICKS 500000000ULL

#define DEMO_SD_STS      0x03U
#define DEMO_SD_STS_BCIS (1U << 2)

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

static uint64_t demo_rdtsc(void)
{
    uint32_t low = 0;
    uint32_t high = 0;

    __asm__ volatile ("rdtsc" : "=a"(low), "=d"(high));

    return ((uint64_t)high << 32) | (uint64_t)low;
}

void demo_hda_run(void)
{
    serial_init(0x3F8);
    cpu_local_init(0);
    gdt_init();
    tss_init(0);
    idt_init();

    pmm_init(kernel_boot_info);
    vmm_init();
    scheduler_init(0);

    /* the four widths first: compile time facts, and a wrong one cannot be read as anything */
    demo_key("sctl", sizeof(hda_controller_t));
    demo_key("sstr", sizeof(hda_stream_t));
    demo_key("sbdle", sizeof(hda_bdle_t));
    demo_key("sfmt", sizeof(audio_format_t));

    uint64_t candidates[2] = { DEMO_MCFG_Q35, DEMO_MCFG_PC };

    for (uint32_t i = 0; i < 2U; i++) {
        pci_init(candidates[i]);
        pci_enumerate(0, 0);

        if (g_pci_count != 0U) {
            break;
        }
    }

    /* ---- F-110: the controller ---- */
    hda_init();

    pci_device_t *device = pci_find_class(DEMO_CLASS_MULTIMEDIA, DEMO_SUBCLASS_AUDIO);

    demo_key("found", device != 0 ? 1U : 0U);

    if (device == 0 || g_hda == 0) {
        demo_key("clean", 0U);
        return;
    }

    demo_key("id", ((uint32_t)device->vendor << 16) | device->device);
    demo_key("init", g_hda->corb != 0 ? 1U : 0U);

    if (g_hda->corb == 0) {
        demo_key("clean", 0U);
        return;
    }

    pci_bar_t bar0;

    if (pci_bar_read(device, 0, &bar0) == GEO_OK) {
        demo_key("barphys", bar0.base);
        demo_key("barsize", bar0.size);
    }

    demo_key("streams", g_hda->streams);
    demo_key("gcap", *(volatile uint16_t *)(g_hda->bar + HDA_GCAP));
    demo_key("statests", g_hda->codec_mask);

    if (g_hda->streams == 0U) {
        demo_key("clean", 0U);
        return;
    }

    /* ---- F-111: stop and start under command, and the wait ET-09 requires ---- */
    uint64_t before = demo_rdtsc();

    demo_key_status("reset", hda_reset());
    demo_key("reseticks", demo_rdtsc() - before);
    demo_key("crst", (*(volatile uint32_t *)(g_hda->bar + HDA_GCTL) & HDA_GCTL_CRST) != 0U ? 1U : 0U);

    /* a reset is a reset: the ring built by F-110 no longer runs and its pointers are back at
     * zero. Evidence that the reset reached the device, and the reason F-112 follows it. */
    demo_key("wiped", *(volatile uint8_t *)(g_hda->bar + HDA_CORBCTL));

    /* ---- F-112: the command rings ---- */
    /* both are byte registers, 0x4C and 0x5C, with the status and size bytes behind them; a
     * 32 bit write there lands on those and is dropped, which is how the first run of this
     * demo lost both enables */
    demo_key_status("recorb", hda_corb_init());
    demo_key("corbctl", *(volatile uint8_t *)(g_hda->bar + HDA_CORBCTL));
    demo_key("rirbctl", *(volatile uint8_t *)(g_hda->bar + HDA_RIRBCTL));
    demo_key("calign", ((g_hda->corb_phys | g_hda->rirb_phys) & 127ULL) == 0U ? 1U : 0U);

    /* ---- F-113: verbs ---- */
    uint32_t answer = 0;
    geos_status_t ran = hda_codec_cmd(0U, HDA_VERB_GET_PARAMETER, HDA_PARAM_VENDOR_ID, &answer);

    demo_key_status("verb1", ran);
    demo_key("vid", answer);
    /* did the codec answer at all: 1 or 0, and nothing below it is claimed without it */
    demo_key("codec", ran == GEO_OK ? 1U : 0U);

    answer = 0;
    demo_key_status("verb2", hda_codec_cmd(0U, HDA_VERB_GET_PARAMETER, HDA_PARAM_NODE_COUNT, &answer));
    demo_key("nodes", answer);

    answer = 0;
    demo_key_status("verbbad", hda_codec_cmd(0U, HDA_VERB_SET_CONVERTER_STREAM, 0x1234U, &answer));
    demo_key_status("verbnull", hda_codec_cmd(0U, HDA_VERB_GET_PARAMETER, 0U, 0));

    /* the driver's half of a verb, independent of the device: the pointer moved and the
     * command word is in the ring in memory */
    demo_key("corbwp", *(volatile uint16_t *)(g_hda->bar + HDA_CORBWP));
    demo_key("corbmem", (uint32_t)g_hda->corb[0]);

    /* ---- the converter: ask every node what it is ---- */
    uint32_t cap = 0;
    uint8_t dac = 0U;

    for (uint8_t node = DEMO_NODE_FIRST; node <= DEMO_NODE_LAST; ++node) {
        uint32_t widget = 0;

        if (hda_codec_cmd(0U, HDA_VERB_NODE(node) | HDA_VERB_GET_PARAMETER,
                          HDA_PARAM_AUDIO_WIDGET_CAP, &widget) != GEO_OK) {
            continue;
        }

        /* a node that is not there answers zero, which would look like an output converter:
         * a present widget always has something in its capability word */
        if (widget == 0U) {
            continue;
        }

        if (((widget & HDA_WIDGET_TYPE_MASK) >> HDA_WIDGET_TYPE_SHIFT) == HDA_WIDGET_TYPE_DAC) {
            dac = node;
            cap = widget;
            break;
        }
    }

    demo_key("dac", dac);
    demo_key("daccap", cap);

    /* the audio format v1 fixes, and the same word the descriptor will carry */
    audio_format_t format = { 0 };

    format.rate = AUDIO_RATE_V1;
    format.channels = AUDIO_CHANNELS_V1;
    format.bits = AUDIO_BITS_V1;

    if (dac != 0U) {
        /* the tag in bits 3:0 and the channel count minus one in bits 7:4, then the converter's
         * format in the sixteen bits verb 0x200 leaves for it */
        demo_key_status("setstr", hda_codec_cmd(0U, HDA_VERB_NODE(dac) | HDA_VERB_SET_CONVERTER_STREAM,
                                                (uint16_t)(((AUDIO_CHANNELS_V1 - 1U) << 4) | DEMO_STREAM),
                                                0));
        demo_key_status("setfmt", hda_codec_cmd(0U, HDA_VERB_NODE(dac) | HDA_VERB_SET_STREAM_FORMAT,
                                                0x0011U, 0));
    }

    /* ---- F-114: the stream descriptor ---- */
    static hda_stream_t stream;

    demo_key_status("sconfig", hda_stream_config(&stream, DEMO_STREAM, format));
    demo_key("framebytes", stream.frame_bytes);
    demo_key("bdle_align", (stream.bdle_phys & 127ULL) == 0U ? 1U : 0U);

    audio_format_t wrong = format;
    wrong.rate = 44100U;
    demo_key_status("badfmt", hda_stream_config(&stream, DEMO_STREAM, wrong));
    demo_key_status("sbad", hda_stream_config(0, DEMO_STREAM, format));

    /* ---- F-115: one buffer of samples ---- */
    phys_addr_t pcm_phys = pmm_alloc_frame();

    if (pcm_phys == 0) {
        demo_key("clean", 0U);
        return;
    }

    uint8_t *pcm = (uint8_t *)(uintptr_t)(DIRECT_MAP_BASE + pcm_phys);

    /* a ramp rather than silence: the samples are not compared here, but a buffer that was
     * never written should be distinguishable from one that was */
    for (uint32_t i = 0; i < DEMO_PCM_BYTES; ++i) {
        pcm[i] = (uint8_t)(i & 0xFFU);
    }

    demo_key_status("swrite", hda_stream_write(&stream, pcm, DEMO_PCM_BYTES));
    demo_key("lvi", *(volatile uint16_t *)(stream.bar + HDA_SD_BASE + DEMO_STREAM * HDA_SD_STRIDE +
                                           HDA_SD_LVI));
    demo_key("cbl", *(volatile uint32_t *)(stream.bar + HDA_SD_BASE + DEMO_STREAM * HDA_SD_STRIDE +
                                           HDA_SD_CBL));
    demo_key_status("badalign", hda_stream_write(&stream, pcm + 1, DEMO_PCM_BYTES));

    /* ---- F-116: run ---- */
    hda_stream_start(&stream);
    demo_key("runbit", (*(volatile uint32_t *)(stream.bar + HDA_SD_BASE + DEMO_STREAM * HDA_SD_STRIDE +
                                               HDA_SD_CTL) & HDA_SD_CTL_RUN) != 0U ? 1U : 0U);

    /* ---- F-117: the completion the descriptors asked for ---- */
    volatile uint8_t *status = stream.bar + HDA_SD_BASE + DEMO_STREAM * HDA_SD_STRIDE + DEMO_SD_STS;
    uint64_t deadline = demo_rdtsc() + DEMO_WAIT_TICKS;
    uint64_t bcics = 0U;

    while (demo_rdtsc() < deadline) {
        if ((*status & DEMO_SD_STS_BCIS) != 0U) {
            bcics = 1U;
            break;
        }
    }

    demo_key("bcics", bcics);

    /* the handler is called as the vector would call it, with the bit still set: that is the
     * state the interrupt is raised in */
    hda_irq(0);

    uint8_t completed = 0xFFU;

    demo_key("irq1", ring_queue_pop(&g_hda_completion_ring, &completed) != GEO_FALSE ? 1U : 0U);
    demo_key("irqidx", completed);
    demo_key("irq2", ring_queue_pop(&g_hda_completion_ring, &completed) != GEO_FALSE ? 1U : 0U);

    demo_key_status("swrun", hda_stream_write(&stream, pcm, DEMO_PCM_BYTES));

    /* the whole block is green only when the codec answered and the completion came */
    demo_key("clean", (ran == GEO_OK && bcics != 0U) ? 1U : 0U);
}

#else

typedef int hda_demo_not_built_t;

#endif /* HDA_DEMO */
