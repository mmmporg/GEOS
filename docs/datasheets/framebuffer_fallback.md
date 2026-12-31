# The fallback: a framebuffer that always exists

No unit of the sheet owns this, and it is what makes "unknown GPU" a non-event instead of a
boot failure. It is the third backend of `gpu_select` (`../gpu_audio_backends.md`) and the only
one that has to work on **every** machine.

## Where the framebuffer comes from

Two sources, in this order, and both are already reachable from the boot path of this kernel:

1. **The multiboot2 framebuffer tag** (type 8): `framebuffer_addr`, `framebuffer_pitch`,
   `framebuffer_width`, `framebuffer_height`, `framebuffer_bpp`, `framebuffer_type`. GRUB only
   emits it if it was asked to set a video mode, and today it is not: `tools/iso/grub.cfg` is
   three lines (`timeout`, `default`, and a bare `multiboot2 /boot/geos.elf`), with no
   `set gfxpayload` and no video request in the multiboot2 line. So the first thing the
   framebuffer unit has to change is that file -- asking for a mode and keeping it -- and only
   then does tag type 8 exist to be read.
2. **UEFI GOP** `FramebufferBase`, when the machine boots by UEFI and GRUB hands over a linear
   framebuffer it owns. Same tag, same fields.

There is **no** VBE BIOS call in this kernel and there will not be: the ram is already mapped,
protected mode is where we live, and going back to real mode to ask a BIOS for a mode is a
driver for a machine that does not exist any more. VBE Core 3.0 is therefore only the document
that explains what the tag's fields mean.

## What a backend must do with it

- `init`: remember `addr`, `pitch`, `width`, `height`, `bpp`; map the region with
  `vmm_map_mmio(..., wc = GEO_TRUE)` -- WC because a framebuffer written byte by byte through
  uncached mapping is an order of magnitude slower and there is no reason to pay it.
- `ring_init`: there is no ring. Zero the structure and set a "no ring" flag; the interface
  allows it, and every caller must handle it (that is what the flag is for).
- `submit`: refuse with `GEO_E_NODEV` -- a machine with this backend cannot take a command
  buffer, and a lie here would surface as a corrupt screen three units later.
- `fence_wait`: always complete. There is no fence and waiting for one would be waiting for a
  signal that cannot arrive.
- `present`: a blit, `height` rows of `width * (bpp/8)` bytes, copying from the surface the
  engine drew into. That is F-123's "enqueue the present command" answered literally, minus the
  queue.

## The one thing to get right

**Pitch is not width.** `framebuffer_pitch` is bytes per row and is usually larger than
`width * bytes_per_pixel`; a present that assumes equality shears the image on exactly the
machines whose firmware pads the scanline. Every row copy uses the pitch, and the last row is
not read past its length.

Second: `framebuffer_type` = 1 is direct RGB, = 0 is indexed (palette), = 2 is EGA text. This
kernel only accepts 1 and refuses anything else with `GEO_E_NODEV` rather than drawing into a
text buffer -- refusing is a boot that says why, guessing is a black screen.

## What this buys

- A machine with no recognised GPU **still boots, still shows text, still runs the engine in
  software**, at whatever the firmware set up. The kernel never has a "graphics" single point of
  failure.
- It gives F-118 … F-123 something to be tested against in QEMU's `-vga std` when virtio-gpu is
  not in the image, so `gpu_select` itself is testable without a GPU at all.
