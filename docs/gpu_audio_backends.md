# GPU and audio backends: one interface, several backends, and a floor

Two decisions in this file, made before the first line of F-118 and of the audio walk.

## Decision 1 -- a GPU is an op table, not a driver

The sheet gives F-118 … F-123 the shape of *a* driver: `gpu_init(pci_device_t*)`,
`gpu_ring_init`, `gpu_submit`, `gpu_fence_wait`, `gpu_irq`, `gpu_present`. Those signatures
stay -- they are the units -- but their **bodies become dispatchers**, and the actual hardware
handling moves behind:

```c
typedef struct {
    const char *name;                  /* "virtio-gpu", "intel-gen9", "framebuffer" */
    geos_status_t (*init)(pci_device_t *dev);
    geos_status_t (*ring_init)(gpu_ring_t *ring, uint32_t capacity);
    geos_status_t (*submit)(gpu_ring_t *ring, uint32_t head, uint32_t tail);
    geos_status_t (*fence_wait)(gpu_fence_t *fence, uint64_t seq);
    void          (*irq)(interrupt_frame_t *frame);
    geos_status_t (*present)(gpu_ring_t *ring);
} gpu_ops_t;
```

`gpu_select(pci_device_t *)` walks a registration table, in this order:

1. **virtio-gpu** (PCI vendor `0x1AF4`, device `0x0010` modern / `0x1000 + 16` legacy) -- the
   backend of reference, and the only one with a published command set
   (`datasheets/virtio_gpu.md`).
2. **a vendor backend**, when the vendor/device pair is in its table. None exists yet; the
   table is empty and that is an honest state, not a placeholder.
3. **the framebuffer backend** -- always present, always last, never refuses to init
   (`datasheets/framebuffer_fallback.md`).

The consequence, and the reason for the whole file: **an unknown GPU is not a failure.** It is
the framebuffer backend, a working screen in software, and `gpu_submit` answering `GEO_E_NODEV`
instead of pretending.

### Units this adds (numbers provisional until each is written)

| Unit | Function | File | Why it is not in the sheet |
| :--- | :--- | :--- | :--- |
| F-157 † | `geos_status_t gpu_backend_register(const gpu_ops_t *ops)` | `drivers/gpu/gpu_device.c` | boot-time registration, the same pattern as `syscall_register`; the sheet assumes one GPU driver |
| F-158 † | `const gpu_ops_t *gpu_backend_find(pci_device_t *dev)` | idem | the selection policy, which the sheet never names |
| F-159 † | `geos_status_t fb_probe(mb2_info_t *info, framebuffer_info_t *out)` | `drivers/gpu/framebuffer.c` | reads the multiboot2 framebuffer tag; no unit of the sheet owns graphics without a GPU |
| F-160 † | `geos_status_t fb_present_rect(const framebuffer_info_t *, const void *src, uint32_t x, uint32_t y, uint32_t w, uint32_t h)` | idem | the pitch-aware blit that is `present` when there is no queue |

`gpu_init` keeps F-118 and calls `gpu_backend_find`; F-119 … F-123 forward to the selected ops
and refuse `GEO_E_NODEV` where the backend has nothing to forward to. No signature of the sheet
changes, so nothing downstream has to know a backend exists.

## Decision 2 -- audio gets a generic walk, and the datasheet is a quirk table

The controller (F-110 … F-117) is standard, and already written against the standard. What is
missing is the layer above it: **which widgets to program**. Two new pieces, and neither can be
tested anywhere but a real machine:

| Unit | Function | File | What it does |
| :--- | :--- | :--- | :--- |
| F-161 † | `uint32_t hda_widget_type(uint32_t caps)` | `drivers/audio/hda/hda_codec.c` | decodes bits 31:20 of the widget capability so no caller shifts bits by hand |
| F-162 † | `geos_status_t hda_codec_discover(hda_codec_t *codec, uint8_t codec_addr)` | idem | the walk of `datasheets/hda_codec_discovery.md`: root → AFG → widgets → connection list → pin config defaults; refuses `GEO_E_NODEV` when `STATESTS` says the line is empty |
| F-163 † | `geos_status_t hda_path_select(hda_codec_t *codec, uint8_t pin, uint8_t *converter)` | idem | walks one output pin's connection list down to a converter and programs stream + format |
| F-164 † | `const hda_quirk_t *hda_quirk_find(uint16_t vendor, uint16_t device)` | `hda_quirks.c` | the table of `datasheets/hda_codec_discovery.md` §"What goes in the quirk table instead"; empty today |

**Every one of those four is written, built and unit-tested, and every one of them is marked
`pendant: test sur la machine Arch`** until the real codec answers. That is the owner's rule:
audio additions stay in waiting-for-hardware state, whatever they are. The unit tests can prove
the *walk logic* against a fabricated widget tree (a table of canned `GET PARAMETER` answers),
which is what makes the code reviewable before the machine exists; they cannot prove the codec.

## The order of work, and what blocks what

1. **F-159 / F-160** (framebuffer probe + blit): unblocks everything, testable in QEMU with
   `-vga std`, and gives the engine a screen without any GPU at all.
2. **F-157 / F-158 + F-118 … F-123** on virtio-gpu: the first real ring and the first real
   fence of this kernel, testable with `-vga virtio`.
3. **F-161 … F-164** (audio walk + quirks): written, unit-tested against canned codec answers,
   then waiting for the machine.
4. **A vendor GPU backend**: waiting for the vendor manual (`owner_inputs_required.md`), and
   only after the ring interface has been proven by virtio.
