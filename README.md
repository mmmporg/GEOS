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
    tools/          build_iso.sh, sync_tree.sh, test_fast.sh, iso/grub.cfg
    docs/           single source of documentation

## Build

Requires NASM, a `x86_64-elf` cross toolchain, `grub-mkrescue`, and `qemu-system-x86_64`.
Scripts are POSIX shell.

    make            # build/geos.elf
    make iso        # build/geos.iso
    make check      # unit tests
    sh tests/global_test.sh

When the repository sits on a share -- 9p under WSL, SMB, a network mount -- compile on
a local copy instead: a demo variant costs 2 s there against 10 s on the share, and
nothing at all when only one source file moved.

    tools/test_fast.sh f049        # mirror to $HOME/geos, build there, run one unit
    tools/test_fast.sh f045 f046   # several units, one invocation each
    tools/test_fast.sh all         # the whole set

## Rules

Code and comments in English, discussion in French. See `rules.txt` and `docs/cahier-des-charges.md`.
One function at a time, test written before the code.