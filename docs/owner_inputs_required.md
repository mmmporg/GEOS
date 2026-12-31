# What only the owner can supply (deferred to the end of the kernel)

Nothing here blocks a single unit today. This file is the hand-over list: what the kernel
cannot get from a public source, why, and the exact form to give it in. It is reported again
at the end of kernel development, per the owner's instruction, and not before -- the public
extracts in `datasheets/` are what the work actually consumes.

## 1. The codec of each machine

**Why:** the controller is standard (Intel HDA 1.0a, public) and the codec describes itself, so
the generic walk should work. What it cannot invent is the *quirk* set: EAPD on a laptop
speaker, jack presence through GPIO, a bogus pin config default written by the BIOS, a verb the
codec answers "not supported".

**How to get it, on the target machine, two commands:**

```
cat /proc/asound/card*/codec#* | head -n 20     # Vendor Id, Codec Id, and the whole widget dump
lspci -nn | grep -i audio                       # controller vendor:device
```

**What to hand over:** the full `codec#*` dump (text, it is the datasheet-free description) and,
if the vendor's PDF is available, the **datasheet of that exact codec** (Realtek ALC2xx/3xx,
Conexant CX205xx/207xx, AD198x, STAC92xx, VT17xx, CS42Lxx). The dump is the mandatory part;
the PDF is the convenience.

## 2. The GPU of the machine that matters

**Why:** there is no vendor-neutral command standard for graphics. The framebuffer backend
keeps the machine bootable without it (see `datasheets/framebuffer_fallback.md`), but
acceleration needs the register manual of that family.

**How to identify it:**

```
lspci -nnk | grep -A3 -i 'vga\|3d\|display'
```

**What to hand over, by vendor -- the honest version:**

| Vendor | Document | Notes |
| :--- | :--- | :--- |
| Intel | **PRM** for the exact generation: Vol. 1 (core), **Vol. 2 (command reference: `MI_*`, blitter/render packets)**, Vol. 4 (engine registers), Vol. 5 (MMIO and memory views). Plus the "Opensource HD Graphics PRM" page of the platform | public PDFs; I can fetch them once the generation is known |
| AMD | **RDNA/CDNA ISA Reference Guide** + the `amdgpu` register headers of the generation (in the Linux tree, public) | the headers are the register map; the ISA is only needed for shaders |
| NVIDIA | **no official manual exists.** The only corpus is **envytools** (`rnndb`: MMIO lists and rules, `nvkm`, `nvdisasm`) plus nouveau's "devinit / PMC / PGRAPH" notes | reverse-engineered, not a datasheet; say so and I will plan accordingly |
| Any | the PCI `vendor:device` and, if the card came with one, the board's schematic-level doc | — |

For each manual, the four things that must be extractable: **register offsets and bits**, the
**init sequence**, the **ring packet format**, and the **fence/interrupt semantics**. A manual
that has the first two but not the last two cannot produce F-120 … F-123 on that hardware.

## 3. Optional, only if a target machine has no HDA at all

USB Audio Class 1.0/2.0 + USB 2.0 (public), which is a completely different path and a module
of its own (no unit of the sheet covers USB audio). Not needed unless a machine is USB-only.

## What is already public and therefore not on this list

- Intel HDA 1.0a -- extracted in `datasheets/hda_controller_registers.md` and
  `datasheets/hda_codec_discovery.md`.
- VIRTIO v1.2 §5.7 (virtio-gpu) -- extracted in `datasheets/virtio_gpu.md`.
- The multiboot2 framebuffer tag, UEFI GOP, VESA VBE 3.0 -- summarised in
  `datasheets/framebuffer_fallback.md`.
- PCI/PCIe configuration space -- already implemented (F-094 … F-101), no document needed.
