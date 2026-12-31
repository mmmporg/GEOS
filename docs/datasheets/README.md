# Datasheet extracts

Each file here is an **extract**, not a copy: the minimum a driver of this kernel needs,
taken from a public source, with the section it came from. The original document stays the
authority; we go back to it when a specific field blocks a unit, and never before.

| File | Source | Units it serves | Fetched |
| :--- | :--- | :--- | :--- |
| `hda_controller_registers.md` | Intel High Definition Audio Specification rev 1.0a, §3.3 | F-110 … F-117 | 2026-12-31 |
| `hda_codec_discovery.md` | same, §7.1 (codec states) and §7.3 (verbs) | F-110, F-113, and the generic walk added on top | 2026-12-31 |
| `virtio_gpu.md` | Virtual I/O Device (VIRTIO) v1.2, §5.7 (GPU device) | F-118 … F-123, backend of reference | 2026-12-31 |
| `framebuffer_fallback.md` | VESA VBE Core 3.0 / UEFI GOP, as reached through the multiboot2 framebuffer tag | the always-there backend of F-118 … F-123 | — |

## Provenance rule, and what that means for the reader

A line quoted from a fetched document is followed by its section. A line that is **not** in
the source, or that I could not verify in the fetch, carries an explicit
`[to verify: §x]`. Those markers are the list of things to check in the original PDF the day
a unit refuses to work; they are not decoration, and nothing in `kernel/` may depend on an
unverified value without a comment saying so.

The three documents below are **public and free**. Everything that is vendor-specific and
not public -- the codec on the machine, the register manual of a real GPU -- is listed in
`../owner_inputs_required.md`, which is handed over at the end of the kernel, not now.
