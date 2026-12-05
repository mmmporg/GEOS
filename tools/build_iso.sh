#!/usr/bin/env bash
# Builds build/geos.iso from build/geos.elf, the single image builder of the project.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/build"
STAGE="$BUILD/iso"

rm -rf "$STAGE"
mkdir -p "$STAGE/boot/grub"

cp "$BUILD/geos.elf" "$STAGE/boot/geos.elf"
cp "$ROOT/tools/iso/grub.cfg" "$STAGE/boot/grub/grub.cfg"

grub-mkrescue -o "$BUILD/geos.iso" "$STAGE" >/dev/null

printf 'built %s\n' "$BUILD/geos.iso"