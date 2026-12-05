# Changes

One entry per unit added, newest last.

## F-001 - `_start`

New files:

- `boot/asm/boot.asm` - multiboot2 header, 32-bit entry, magic check on `0x36D76289`,
  8259 masking, temporary boot stack, deliberate halt.
- `boot/linker.ld` - first linker script, image loaded at 1 MiB, ELF64 container.
  Higher-half relocation (`0xFFFFFFFF80000000`) arrives with F-003/F-004.
- `Makefile` - NASM and ld, targets `all`, `iso`, `check`, `clean`.
- `tools/build_iso.sh`, `tools/iso/grub.cfg` - single image builder.
- `tests/unit_test.sh`, `tests/global_test.sh` - the two fixed test scripts.
- `README.md`, `rules.txt` - root kept to the three allowed files.
- `docs/` - the five reference documents plus the two Mermaid diagrams.

Decisions applied: ADR-01 (GRUB2 + multiboot2), ADR-02 partial (ELF64 container from
the start, so no format change at Long Mode), ADR-15 (`docs/` single source).

Contract notes:

- `_start` does not return and does not call anything yet; the halt is part of its
  contract for this unit.
- An invalid magic jumps to address 0 on purpose, so the failure is a visible fault
  rather than a silent freeze.
- `EAX` is compared before `AL` is used to write the PIC mask words, otherwise the
  magic would be destroyed by the mask value.