# Implementation status

State of the repository, updated at the end of every unit (AR-10, PD-09).

## M0 - boot, image, serial

| Unit | Function | File | Test | State |
| :--- | :--- | :--- | :--- | :--- |
| F-001 | `_start` | `boot/asm/boot.asm` | `tests/unit_test.sh F-001` | green |
| F-002 | `enable_sse` | `boot/asm/boot.asm` | `tests/unit_test.sh F-002` | green |
| F-003 | `build_page_tables` | `boot/asm/paging.asm` | not written | pending |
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
  `CR0=0x00000033` and `CR4=0x00000600` read from the QEMU monitor.

Not yet verified: F-003 and beyond, nothing written.