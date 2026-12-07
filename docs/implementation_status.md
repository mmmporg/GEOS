# Implementation status

State of the repository, updated at the end of every unit (AR-10, PD-09).

## M0 - boot, image, serial

| Unit | Function | File | Test | State |
| :--- | :--- | :--- | :--- | :--- |
| F-001 | `_start` | `boot/asm/boot.asm` | `tests/unit_test.sh F-001` | green |
| F-002 | `enable_sse` | `boot/asm/boot.asm` | `tests/unit_test.sh F-002` | green |
| F-003 | `build_page_tables` | `boot/asm/paging.asm` | `tests/unit_test.sh F-003` | green |
| F-004 | `enable_long_mode` | `boot/asm/paging.asm` | not written | pending |

## Working environment

The repository was created from the five reference documents only. No prior source
tree was available, so nothing existing had to be confronted with the cahier des
charges section 5, and none of the listed deviations applied: there was no `abi/`,
no `kernel/exec/`, no `direct_` audio naming to rename, no duplicate docs.

Directories listed in the target tree but not yet needed by any written unit are
created empty and filled when their milestone opens.

Toolchain: `x86_64-elf` binutils 2.42 and gcc 14.2.0, built from GNU sources by
`tools/build_cross_toolchain.sh` into `~/cross`, no libstdc++ (ADR-11). `make`
refuses to run without it unless `CROSS=` is passed explicitly.

## Verified

Reference build machine, image built with the cross toolchain and no fallback:

- `make` produces `build/geos.elf`, ELF64, three segments: R+X, R, R+W. No RWX.
- `grub-file --is-x86-multiboot2 build/geos.elf` accepts the image.
- `make iso` produces `build/geos.iso` (4.9 MiB), booted in QEMU.
- `tests/global_test.sh`: F-001 green, no triple fault, no vector 8; F-002 green,
  `CR0=0x00000033` and `CR4=0x00000600` read from the QEMU monitor; F-003 green,
  the PML4, the three PDPTs and the three page directories are read back from
  physical memory: entries 0, 256 and 511 point at three distinct PDPTs, each
  PDPT[0] carries a present, writable, non huge pointer to its own directory,
  and entry 511 of a directory maps physical `0x3fe00000` with the huge bit.

Not yet verified: F-004 and beyond, nothing written.

## Notes on F-003

The three windows on the first gibibyte (identity, direct map at
`0xFFFF800000000000`, kernel at `0xFFFFFFFF80000000`) each own a page directory
instead of sharing one. The content is identical today, but the identity map is
meant to disappear after the jump to Long Mode while the two others stay, so
sharing would have to be undone later.

The tables are read with `xp` (physical dump) through the QEMU monitor, so the
test observes what the CPU would walk and not what the source claims. The image
is still linked at 1 MiB and not relocated, so symbol values are physical
addresses until F-004 attaches the higher half.