# GEOS

Bare-metal x86_64 operating system hosting a game engine on top of it.

Performance of the engine arbitrates every code decision. Nothing in the frame loop may be unpredictable.
The single boundary between kernel and engine is the `abi/` directory.

## Layout

    abi/            unique contract shared by kernel and engine
    boot/           multiboot2 entry, assembly transition to Long Mode, linker script
    kernel/         monolithic kernel, higher half
    fastpath/       pure shared hot path, no kernel include, no MMIO
    lib/geosrt/     freestanding C++ runtime
    userland/engine/  Ring 3 game engine
    tests/          unit_test.sh, global_test.sh, abi_check.c
    tools/          build_iso.sh, iso/grub.cfg
    docs/           single source of documentation

## Build

Requires NASM, a `x86_64-elf` cross toolchain, `grub-mkrescue`, and `qemu-system-x86_64`.
Scripts are POSIX shell.

    make            # build/geos.elf
    make iso        # build/geos.iso
    make check      # unit tests
    sh tests/global_test.sh

## Rules

Code and comments in English, discussion in French. See `rules.txt` and `docs/cahier-des-charges.md`.
One function at a time, test written before the code.