/* GEOS HDA.
 * F-110 to F-117: the audio controller the engine feeds, and the two paths that reach it --
 * a verb ring the codecs answer on, and one or more DMA streams that move samples without
 * the CPU touching them again.
 *
 * The controller is a 32-bit register block (BAR0) plus a pair of rings in memory:
 * commands go out through CORB and answers come back through RIRB, both addressed by
 * physical address and both advanced by a write pointer the driver owns. Everything a
 * codec can be asked -- what widgets it has, what stream a converter belongs to, what
 * format that converter runs -- is a verb on that ring, which is why F-113 is the door
 * every other codec operation goes through.
 *
 * A stream is a descriptor in the same BAR (SD_BASE, one 0x20 block per stream) pointing at
 * a buffer descriptor list: the controller reads the list, then reads the sample pages by
 * their physical address, and raises a completion interrupt when the entry marked `ioc` is
 * done. The CPU writes the list and rings nothing else -- which is the whole reason audio
 * can be submitted from a game frame.
 *
 * Sheet gaps, recorded rather than hidden:
 *   - section 3.7 gives `HDA_SD_BASE` and says "pas 0x20"; the per-stream stride is 0x20
 *     and no constant names it, so `HDA_SD_STRIDE` is added here.
 *   - section 3.7 names no `HDA_GCTL` bit, no `CORBCTL`/`RIRBCTL` bits and no `SDnCTL`
 *     bits. The bits used are named below, each with the encoding it implements.
 *   - section 2.4 gives `hda_controller_t` 128 bytes for seven fields that need 32; the
 *     physical addresses of the two rings and the stream count are the driver's own and
 *     are kept, and the rest is alignment.
 *   - section 2.4 gives `hda_stream_t` 96 bytes `aligned(128)`; the alignment rounds the
 *     object to 128, and `frame_bytes`, `stream_id` and `cbl` are kept so that a write does
 *     not have to recompute them per buffer.
 *   - `g_tsc_per_us` is section 7's, written by the boot calibration no unit of the sheet
 *     owns yet, so it is zero and F-111 falls back to a documented ceiling. */

#ifndef GEOS_HDA_H
#define GEOS_HDA_H

#include <stdint.h>

#include "fastpath_audio.h"
#include "isr.h"
#include "kernel/port.h"
#include "ring_queue.h"
#include "status.h"

/* ---- the register map, as offsets from BAR0 ---- */

#define HDA_GCAP     0x00U   /* u16: stream counts and capabilities */
#define HDA_GCTL     0x08U   /* u32: CRST */
#define HDA_STATESTS 0x0EU   /* u16: one bit per codec that answered */
#define HDA_INTCTL   0x20U   /* u32: global interrupt enables */
#define HDA_CORBLBASE 0x40U
#define HDA_CORBUBASE 0x44U
#define HDA_CORBWP   0x48U
#define HDA_CORBRP   0x4AU
#define HDA_CORBCTL  0x4CU
#define HDA_CORBSTS  0x4DU
#define HDA_CORBSIZE 0x4EU
#define HDA_RIRBLBASE 0x50U
#define HDA_RIRBUBASE 0x54U
#define HDA_RIRBWP   0x58U
#define HDA_RIRBCTL  0x5CU
#define HDA_RIRBSTS  0x5DU
#define HDA_RIRBSIZE 0x5EU

/* one stream descriptor per stream, 0x20 apart, from HDA_SD_BASE. The offsets below are
 * relative to a stream's own base and are what F-114 to F-116 write. */
#define HDA_SD_BASE   0x80U
#define HDA_SD_STRIDE 0x20U

#define HDA_SD_CTL  0x00U   /* u32: SRST, RUN, IOCE, tag, stream number, direction */
#define HDA_SD_STS  0x03U   /* u8:  BCIS, FIFOE, DESE */
#define HDA_SD_LPIB 0x04U   /* u32: byte position inside the buffer */
#define HDA_SD_CBL  0x08U   /* u32: the transfer length, bytes, multiple of a frame */
#define HDA_SD_LVI  0x0CU   /* u16: last valid descriptor index */
#define HDA_SD_FIFOW 0x10U
#define HDA_SD_FIFOS 0x12U
#define HDA_SD_FMT  0x14U   /* u16: the stream format, the same word verb 0x200 carries */
#define HDA_SD_BDPL 0x18U   /* u32: buffer descriptor list, low half */
#define HDA_SD_BDPU 0x1CU   /* u32: high half */

/* GCTL: bit 0 resets the whole controller. Writing it to zero and polling it back to zero
 * is how a reset is confirmed; the specification's mandatory wait after it is ET-09. */
#define HDA_GCTL_CRST (1U << 0)

/* INTCTL: bit 31 enables the controller's interrupt line at all, bits 3:0 enable the four
 * stream groups (one bit per group of eight streams). Bit 30 would enable codec interrupts,
 * and stays clear: no unit of the sheet asks a codec to interrupt. */
#define HDA_INTCTL_GIE  (1U << 31)
#define HDA_INTCTL_CIE  (1U << 30)
#define HDA_INTCTL_ISIE 0xFU

/* CORBCTL bit 0: the command ring runs. RIRBCTL bit 1: the response ring is DMA'd into
 * memory, bit 0: an interrupt per response (left clear, responses are polled). */
#define HDA_CORBCTL_RUN    (1U << 0)
#define HDA_RIRBCTL_INTCTL (1U << 0)
#define HDA_RIRBCTL_DMAEN  (1U << 1)

/* both write pointers are eight bits wide; RIRBWP bit 15 is the "response received" flag
 * and is read only. Writing zero to RIRBWP clears the pointer. */
#define HDA_WP_MASK    0xFFU
#define HDA_RIRBWP_SOL (1U << 15)

/* SDnCTL bits. The stream tag and the stream number are what tie a descriptor to the
 * converter the codec was told to listen to: the codec is given the tag by verb 0x706, and
 * misses every buffer whose descriptor is tagged otherwise. */
#define HDA_SD_CTL_SRST      (1U << 0)
#define HDA_SD_CTL_RUN       (1U << 1)
#define HDA_SD_CTL_IOCE      (1U << 2)
#define HDA_SD_TAG_SHIFT     4U
#define HDA_SD_TAG_MASK      (0xFU << HDA_SD_TAG_SHIFT)
#define HDA_SD_STRM_SHIFT    20U
#define HDA_SD_STRM_MASK     (0xFU << HDA_SD_STRM_SHIFT)
#define HDA_SD_DIR_INPUT     (1U << 24)

/* SDnSTS bits: buffer completion, FIFO error, descriptor error. */
#define HDA_SD_STS_BCIS  (1U << 2)
#define HDA_SD_STS_FIFOE (1U << 3)
#define HDA_SD_STS_DESE  (1U << 4)

/* GCAP bits 15:12 are the input stream count, 11:8 the output ones. v1 plays, so only the
 * output count is used, and it caps the stream index a caller may name. */
#define HDA_GCAP_OSS_MASK  (0xFU << 8)
#define HDA_GCAP_OSS_SHIFT 8U
#define HDA_MAX_STREAMS    16U

/* the mandatory wait after CRST rises (ET-09, 521 µs). It is a floor, so the delay below
 * must never be shorter; see HDA_TSC_PER_US_CEILING. */
#define HDA_RESET_US 521U

/* A TSC tick budget that is never too short: 10 ticks per microsecond is a 10 GHz core,
 * which no x86_64 part reaches. Waiting that many ticks therefore waits at least the
 * requested time on every machine, and longer on slower ones -- the only direction a floor
 * may be missed in. Replaced by `g_tsc_per_us` as soon as the boot calibrates it. */
#define HDA_TSC_PER_US_CEILING 10000ULL

/* the two rings: 256 entries each, which is what section 5.6 asks for. The command entry is
 * 32 bits, the response 64. */
#define HDA_CORB_ENTRIES 256U
#define HDA_RIRB_ENTRIES 256U
#define HDA_RING_ALIGN   128U

/* the buffer descriptor list: 256 entries of 16 bytes is one 4 KiB frame, which is also
 * the 128 byte alignment the interface asks for. One entry never carries more than 16 KiB,
 * a bound this driver chooses so that a miscalculated length cannot describe the whole of
 * RAM in one descriptor. */
#define HDA_BDL_ENTRIES    256U
#define HDA_BDLE_MAX_BYTES 0x4000U
#define HDA_BDLE_IOC       (1U << 0)

/* the verbs this milestone sends, and the parameter ids it reads. A verb occupies bits
 * 19:8 and its payload bits 7:0, except for the two whose verb id ends in a zero byte:
 * those carry a 16-bit payload in bits 15:0, and `hda_codec_cmd` refuses to fold anything
 * else into that space. */
#define HDA_VERB_GET_PARAMETER        0xF00U
#define HDA_VERB_SET_STREAM_FORMAT    0x200U
#define HDA_VERB_SET_CONVERTER_STREAM 0x706U

/* F-113's signature has no node parameter, and every converter verb has to name one. The
 * sheet's `verb` is sixteen bits wide while a verb id is twelve, so the four spare bits are
 * the node id: HDA_VERB_NODE(2) | HDA_VERB_SET_STREAM_FORMAT. Converter nodes on real codecs
 * sit between 0x02 and 0x0F; a node beyond fifteen cannot be named and is refused rather
 * than silently addressed as node zero. */
#define HDA_VERB_NODE(node) (((uint16_t)(node) & 0xFU) << 12)
#define HDA_VERB_ID(verb)   ((uint16_t)((verb) & 0x0FFFU))
#define HDA_VERB_NODE_OF(verb) ((uint8_t)(((verb) >> 12) & 0xFU))

#define HDA_PARAM_VENDOR_ID        0x00U
#define HDA_PARAM_NODE_COUNT       0x04U
#define HDA_PARAM_AUDIO_WIDGET_CAP 0x09U

/* AUDIO_WIDGET_CAP bits 23:20 are the widget type; zero is an output converter, which is
 * the only one a playback stream can be attached to. */
#define HDA_WIDGET_TYPE_MASK  0x00F00000U
#define HDA_WIDGET_TYPE_SHIFT 20U
#define HDA_WIDGET_TYPE_DAC   0x0U

#define HDA_NODE_ROOT 0x00U

/* how long any register poll may spin before the device is called dead. A codec answers a
 * verb in tens of microseconds; a million reads of a mapped register is far past that. */
#define HDA_POLL_LIMIT 0x100000U

/* the response ring F-117 fills: one byte per completed stream, 256 slots. */
#define HDA_COMPLETION_RING 256U

/* the window in the kernel half, next to PCI's and NVMe's. One controller, one address. */
#define HDA_BAR_VIRT 0xFFFF930000000000ULL

/* audio completion. Section 3.5 names `VEC_AUDIO 0x43` and the tree still has no header for
 * the vector table, so the constant is defined by its only user, as VEC_NVME and VEC_PS2
 * are. */
#define VEC_AUDIO 0x43U

/* section 2.4: one buffer descriptor, 16 bytes. `address` is physical and 128 byte aligned,
 * `length` is a whole number of frames, and `ioc` asks for a completion when the entry is
 * consumed. */
typedef struct __attribute__((packed)) {
    uint64_t address;
    uint32_t length;
    uint32_t ioc;
} hda_bdle_t;

GEOS_STATIC_ASSERT(sizeof(hda_bdle_t) == 16, "hda_bdle_t is 16 bytes");

/* section 2.4: one controller, 128 bytes, the sheet's seven fields plus this driver's own.
 * The two ring addresses are kept because the controller is told them physically and the
 * trip back through the direct map is a page walk a verb does not need. */
typedef struct __attribute__((aligned(64))) {
    volatile uint8_t *bar;   /* 0  mapped register window */
    uint16_t codec_mask;     /* 8  STATESTS, one bit per codec present */
    uint16_t corb_wp;        /* 10 the command ring's write pointer */
    uint16_t rirb_rp;        /* 12 the response ring's read pointer */
    uint16_t streams;        /* 14 output streams GCAP reports */
    uint32_t lock;           /* 16 */
    uint64_t corb_phys;      /* 24 */
    uint64_t rirb_phys;      /* 32 */
    uint32_t *corb;          /* 40 through the direct map */
    uint64_t *rirb;          /* 48 */
    uint8_t pad[72];         /* 56 */
} hda_controller_t;

GEOS_STATIC_ASSERT(sizeof(hda_controller_t) == 128, "hda_controller_t is 128 bytes");

/* section 2.4: one stream, 96 bytes of fields `aligned(128)`, which makes the object 128.
 * `position` is the index last written, `entries` how many of the 256 a stream has. */
typedef struct __attribute__((aligned(128))) {
    uint8_t index;            /* 0   the stream number in SDnCTL */
    uint8_t running;          /* 1   SDnCTL.RUN as last written */
    uint16_t entries;         /* 2    descriptors in the list */
    uint32_t position;        /* 4   last descriptor index */
    uint64_t bdle_phys;       /* 8   the list, 128 byte aligned */
    hda_bdle_t *bdle;         /* 16  the same list through the direct map */
    volatile uint8_t *bar;    /* 24  the window, so a write needs no global */
    uint16_t frame_bytes;     /* 32  channels * bits / 8, the length granule */
    uint16_t stream_id;       /* 34  the tag the codec is told by verb 0x706 */
    uint32_t cbl;             /* 36  SDnCBL as last written */
    uint8_t pad[52];          /* 40 */
} hda_stream_t;

GEOS_STATIC_ASSERT(sizeof(hda_stream_t) == 128,
                   "hda_stream_t is 96 bytes of fields, 128 byte aligned");

extern hda_controller_t *g_hda;

/* F-110. Finds the controller the way F-102 finds the disk -- by class 0x04/0x03, which is
 * why this unit takes no argument -- enables the function, maps BAR0 uncached, resets,
 * brings the command rings up, and records which codecs answered STATESTS.
 *
 * Void, as the sheet gives it: a machine with no audio controller is a machine whose engine
 * plays nothing, not a boot that fails. A partial failure leaves `g_hda` null, so every
 * later unit refuses instead of writing through an unmapped window, and the demo prints
 * which step gave up. */
void hda_init(void);

/* F-111. GCTL.CRST low, poll it low; high, poll it high; then the mandatory 521 µs. Bounded
 * at both ends: a controller that will not stop, or will not start, is reported. */
geos_status_t hda_reset(void);

/* F-112. Two contiguous frames for CORB and RIRB, 128 byte aligned by construction (a frame
 * is 4 KiB), both write pointers zeroed, `CORBCTL.RUN` and `RIRBCTL.DMAEN` set. */
geos_status_t hda_corb_init(void);

/* F-113. One verb, one answer. Writes the command at `corb_wp`, advances the pointer, then
 * polls `RIRBWP` -- the controller writes an answer and moves that pointer; a response that
 * never arrives is `GEO_E_TIMEOUT`. `resp` receives the answer's low 32 bits.
 *
 * A payload wider than eight bits is only accepted for the verbs whose low byte is zero,
 * because only there can the interface fold sixteen bits into the command word. */
geos_status_t hda_codec_cmd(uint8_t codec, uint16_t verb, uint16_t payload, uint32_t *resp);

/* F-114. Resets the stream, allocates its descriptor list, and writes SDnCTL (tag, stream
 * number, direction) and the format. SDnCBL is left at zero: the byte count is a property of
 * the buffer, and F-115 is the unit that has one. */
geos_status_t hda_stream_config(hda_stream_t *stream, uint8_t stream_id, audio_format_t format);

/* F-115. Splits `len` bytes into descriptors, marks the last one `ioc`, points SDnLVI at it
 * and writes SDnCBL. The buffer must already be DMA safe: a 128 byte aligned physical run,
 * which is the sheet's own invariant for `hda_bdle_t.address`. Refused while the stream runs,
 * because rewriting a list the controller is walking is a desynchronised stream, not a
 * smaller one. */
geos_status_t hda_stream_write(hda_stream_t *stream, const void *pcm, uint32_t len);

/* F-116. SDnCTL.RUN, once every descriptor is in memory. */
void hda_stream_start(hda_stream_t *stream);

/* F-117. The stream interrupt: for every stream the controller reports, clears the buffer
 * completion bit and pushes the stream index into `g_hda_completion_ring`. Bounded by the
 * stream count, so a controller that keeps answering cannot hold the handler. */
void hda_irq(interrupt_frame_t *frame);

/* section 7 does not name this ring, but F-117's contract ("pousse l'index consommé dans
 * l'anneau") is a ring, and the NVMe half names its own. Single producer: the handler. */
extern ring_queue_t g_hda_completion_ring;

/* Internal, not a unit: a TSC spin of at least `us` microseconds, shared by F-111 (the
 * 521 µs after a controller reset) and F-114 (the 2 µs a stream stays in reset). It is here
 * because both files have to obey the same floor, and two copies of a floor is two chances
 * to shorten it. */
void hda_delay_us(uint32_t us);

#endif /* GEOS_HDA_H */
