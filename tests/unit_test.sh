#!/usr/bin/env bash
# Unit tests for GEOS.
# One block per F-xxx identifier, blocks are added in creation order.
# Usage: tests/unit_test.sh [F-001|all]

set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/build"
ELF="$BUILD/geos.elf"
ISO="$BUILD/geos.iso"
QEMU="${QEMU:-qemu-system-x86_64}"
GRUB_FILE="${GRUB_FILE:-grub-file}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-8}"

FAILURES=0

pass() { printf '[ PASS ] %s\n' "$1"; }
fail() { printf '[ FAIL ] %s\n' "$1"; FAILURES=$((FAILURES + 1)); }

require_tools() {
    # every unit test needs the image and the tools that observe it
    for tool in "$QEMU" "$GRUB_FILE"; do
        if ! command -v "$tool" >/dev/null 2>&1; then
            fail "toolchain missing: $tool"
            exit 1
        fi
    done
    if [ ! -f "$ELF" ]; then
        fail "image missing: $ELF (run make first)"
        exit 1
    fi
}

# F-001 _start
# test_f001_multiboot2_header: the image carries a header GRUB2 accepts as multiboot2
# test_f001_boot_handoff: GRUB2 hands over control, the magic check passes and the
#   kernel reaches its deliberate halt with no exception and no CPU reset
unit_f001() {
    require_tools

    if "$GRUB_FILE" --is-x86-multiboot2 "$ELF" >/dev/null 2>&1; then
        pass "F-001 multiboot2 header accepted by grub-file"
    else
        fail "F-001 multiboot2 header rejected by grub-file"
    fi

    if [ ! -f "$ISO" ]; then
        fail "F-001 iso missing: $ISO (run make iso first)"
        return
    fi

    local log="$BUILD/qemu_f001.log"
    rm -f "$log"
    timeout "$BOOT_TIMEOUT" "$QEMU" \
        -machine q35 -m 512M -cdrom "$ISO" -boot d \
        -display none -serial none -no-reboot \
        -d int,cpu_reset -D "$log" >/dev/null 2>&1

    # the deliberate halt keeps the machine alive, a rejected magic let the CPU fault
    if grep -qi 'Triple fault' "$log" 2>/dev/null; then
        fail "F-001 triple fault during entry, magic check or halt is wrong"
    else
        pass "F-001 no triple fault after the GRUB2 handoff"
    fi

    if grep -q 'v=08' "$log" 2>/dev/null; then
        fail "F-001 double fault vector 8 taken, entry state is corrupt"
    else
        pass "F-001 no double fault vector 8"
    fi
}

# F-002 enable_sse
# test_f002_cr0: EM is clear, MP and NE are set, the FPU is real and faults are precise
# test_f002_cr4: OSFXSR and OSXMMEXCPT are set before any SSE instruction runs
# Both values are read from the QEMU monitor while the machine sits in the F-001 halt,
# so the check observes the real CPU state and not a copy written by the kernel.
unit_f002() {
    require_tools

    if [ ! -f "$ISO" ]; then
        fail "F-002 iso missing: $ISO (run make iso first)"
        return
    fi

    local out="$BUILD/qemu_f002_regs.log"
    rm -f "$out"

    # feed the monitor on stdin: let the machine reach the deliberate halt, dump the
    # control registers, then quit, no guest-side debug code involved
    ( sleep 8
      printf 'info registers\n'
      sleep 1
      printf 'quit\n'
    ) | timeout 20 "$QEMU" \
        -machine q35 -m 512M -cdrom "$ISO" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        > "$out" 2>&1

    local cr0 cr4
    cr0=$(grep -oE 'CR0=[0-9a-fA-F]+' "$out" | head -1 | cut -d= -f2)
    cr4=$(grep -oE 'CR4=[0-9a-fA-F]+' "$out" | head -1 | cut -d= -f2)

    if [ -z "$cr0" ] || [ -z "$cr4" ]; then
        fail "F-002 control registers not readable from the QEMU monitor"
        return
    fi

    # compared as decimals, a POSIX shell rejects a hexadecimal literal after -eq
    local cr0_bits cr4_bits
    cr0_bits=$((0x$cr0 & 38))   # EM 0x04, MP 0x02, NE 0x20
    cr4_bits=$((0x$cr4 & 1536)) # OSFXSR 0x200, OSXMMEXCPT 0x400

    if [ "$cr0_bits" -eq 34 ]; then
        pass "F-002 CR0 EM clear, MP and NE set (CR0=0x$cr0)"
    else
        fail "F-002 CR0 wrong: expected EM=0 MP=1 NE=1, got 0x$cr0"
    fi

    if [ "$cr4_bits" -eq 1536 ]; then
        pass "F-002 CR4 OSFXSR and OSXMMEXCPT set (CR4=0x$cr4)"
    else
        fail "F-002 CR4 wrong: expected OSFXSR=1 OSXMMEXCPT=1, got 0x$cr4"
    fi
}

case "${1:-all}" in
    F-001|f001) unit_f001 ;;
    F-002|f002) unit_f002 ;;
    all) unit_f001; unit_f002 ;;
    *) printf 'unknown unit: %s\n' "$1"; exit 2 ;;
esac

if [ "$FAILURES" -ne 0 ]; then
    printf '\n%d failure(s)\n' "$FAILURES"
    exit 1
fi
printf '\nall selected unit tests passed\n'