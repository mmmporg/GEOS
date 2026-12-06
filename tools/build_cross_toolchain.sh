#!/usr/bin/env bash
# Builds the x86_64-elf cross toolchain from GNU sources, the osdev.org procedure.
# Installs into $PREFIX (default ~/cross), no libstdc++ on purpose: ADR-11 gives
# the C++ runtime to lib/geosrt, a hosted standard library has no place in a kernel.
#
# Usage: sh tools/build_cross_toolchain.sh [prefix]

set -eu

PREFIX="${1:-$HOME/cross}"
TARGET=x86_64-elf
BINUTILS=2.42
GCC=14.2.0
MIRROR="${GNU_MIRROR:-https://mirrors.aliyun.com/gnu}"
JOBS="$(nproc 2>/dev/null || echo 2)"
SRC="$HOME/src/cross-src"

build_binutils() {
    local tb="binutils-$BINUTILS"
    tar xf "$tb.tar.xz"
    mkdir -p "build-$tb" && cd "build-$tb"
    "../$tb/configure" --target="$TARGET" --prefix="$PREFIX" \
        --with-sysroot --disable-nls --disable-werror
    make -j"$JOBS"
    make install
    cd .. && rm -rf "build-$tb" "$tb"
}

build_gcc() {
    local tg="gcc-$GCC"
    tar xf "$tg.tar.xz"
    mkdir -p "build-$tg" && cd "build-$tg"
    "../$tg/configure" --target="$TARGET" --prefix="$PREFIX" \
        --disable-nls --enable-languages=c,c++ --without-headers
    make -j"$JOBS" all-gcc
    make install-gcc
    make -j"$JOBS" all-target-libgcc
    make install-target-libgcc
    cd .. && rm -rf "build-$tg" "$tg"
}

mkdir -p "$SRC"
cd "$SRC"

# sources are fetched once, a rerun after a failure does not download again
[ -f "binutils-$BINUTILS.tar.xz" ] || \
    curl -sSL -O "$MIRROR/binutils/binutils-$BINUTILS.tar.xz"
[ -f "gcc-$GCC.tar.xz" ] || \
    curl -sSL -O "$MIRROR/gcc/gcc-$GCC/gcc-$GCC.tar.xz"

build_binutils
build_gcc

"$PREFIX/bin/$TARGET-gcc" --version | head -1
printf 'cross toolchain ready in %s\n' "$PREFIX"