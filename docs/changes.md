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

## F-002 - `enable_sse`

- `boot/asm/boot.asm` - new procedure `enable_sse`, called from `_start` once the
  stack is owned and before the deliberate halt. Clears `CR0.EM`, sets `CR0.MP` and
  `CR0.NE`, then sets `CR4.OSFXSR` and `CR4.OSXMMEXCPT`.
- `tests/unit_test.sh` - `unit_f002` drives the QEMU monitor on stdin, waits for the
  halt, then reads `CR0` and `CR4` with `info registers`. No guest-side debug code:
  the check observes the real CPU state, not a copy the kernel could fake.

Contract notes:

- `enable_sse` runs in 32-bit protected mode only; in Long Mode the bits are already
  set, so the procedure is never called twice.
- The first run of `unit_f002` failed on a test bug, not on the code: a POSIX shell
  rejects a hexadecimal literal after `-eq`, so the masks are now compared as
  decimals. Observed values were already correct, `CR0=0x33` and `CR4=0x600`.

## Build: cross toolchain and W^X segments

- `tools/build_cross_toolchain.sh` - builds `x86_64-elf` binutils 2.42 and gcc 14.2.0
  from GNU sources, the osdev.org procedure, installed into `~/cross`.
  No libstdc++: ADR-11 gives the C++ runtime to `lib/geosrt`.
- `boot/linker.ld` - explicit `PHDRS`, so the image carries three segments:
  `text` (R+X), `rodata` (R), `data` (R+W). Without it, ld 2.42 emits a single
  RWX load segment, which violates EP-11.

Contract notes:

- `make` now fails if `x86_64-elf-ld` is absent instead of silently linking with
  host tools. `CROSS=` remains the only escape hatch, for a host smoke build.
- Verified on the reference build machine: `make`, `make iso` and
  `tests/global_test.sh` all pass with the cross toolchain and no fallback.
- The `rodata` segment is empty until the first read-only data lands (F-015,
  serial strings); ld places it at address 0 with size 0 until then.

## F-003 - `build_page_tables`

- `boot/asm/paging.asm` - new unit. Seven tables in `.bss`, each 4 KiB aligned and
  zeroed before use: one PML4, three PDPTs and three page directories. Each
  directory maps the first gibibyte as 512 frames of 2 MiB, present, writable,
  huge. PML4 entries 0, 256 and 511 hand the three windows to their own PDPT:
  identity at `0`, direct map at `0xFFFF800000000000`, kernel at
  `0xFFFFFFFF80000000`. Nothing is allocated, the tables are static storage.
- `boot/asm/boot.asm` - `build_page_tables` declared `extern` and called after
  `enable_sse`, before the deliberate halt.
- `tests/unit_test.sh` - `unit_f003`. Two static checks through `readelf -sW`
  (every table symbol present and 4 KiB aligned) and four runtime checks through
  the QEMU monitor `xp` command, which dumps physical memory: the three PML4
  entries point at three distinct PDPTs, each PDPT[0] is present, writable, non
  huge and points at its own directory, and entry 511 of a directory maps
  `0x3fe00000` with the huge bit.

Contract notes:

- The three windows each own a directory. Content is identical today, but the
  identity map disappears after the jump to Long Mode while the two others stay,
  so sharing would have to be undone later.
- The tables are only built here, not activated: `CR3` takes the PML4 in F-004,
  which is also where the image relocates to `0xFFFFFFFF80000000`. Until then
  symbol values are physical addresses, which is what lets the test dump them.
- Two test bugs found and fixed, both in the test and not in the code: the
  monitor writes through a tty, so every line ends with a carriage return that
  must be stripped before the numbers reach the shell arithmetic; and dash
  rejects a hexadecimal literal on the right of `-eq`, so the presence, write and
  huge mask is compared as `131`.
- `boot/asm/paging.asm` carries a `.note.GNU-stack` section, otherwise ld warns
  that the object implies an executable stack.