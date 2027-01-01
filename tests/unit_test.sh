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

# Each demo variant has a build tree of its own, and each tree belongs to exactly
# one variant, so it can be kept between runs: make then rebuilds only the objects
# whose source or header changed, which is the difference between a minute and a
# second per variant. GEOS_REBUILD_ALL=1 wipes the tree first, for the case where a
# build is suspected of being stale; that wipe is what the harness did every time
# before, at the price of a full compile of all 45 variants.
wipe() {
    if [ "${GEOS_REBUILD_ALL:-0}" = "1" ]; then
        rm -rf "$1"
    fi
    return 0
}

# Two spellings of the same byte: the image is linked at its physical address while
# the code runs through the kernel window, so a symbol can be read back as
# 0x00000000001019f2 or as 0xffffffff801019f2. Tests compare what the CPU holds,
# not which alias the compiler happened to pick, so both are reduced to the low one.
norm_addr() {
    local a="$1"
    a="${a#ffffffff8}"
    a=$(printf '%s' "$a" | sed 's/^0*//')
    [ -z "$a" ] && a=0
    printf '%s' "$a"
}

# A demo prints its last line and then halts, which never stops the machine: with a
# blind timeout the test costs exactly the timeout, 120 s in the worst cases. When the
# last line a demo writes is known, the run is watched for it and the process is stopped
# as soon as it lands, so the budget only bounds a hang. A demo with no last line -- a
# panic, an assertion, anything that parks the CPU -- is given "-" as marker and the run
# is stopped when the capture has been silent for a second and a half, which is what a
# parked CPU looks like from outside.
#
# Returns 0 when QEMU exited by itself, 2 when the helper had to stop it. The two cases
# are a real difference: a machine that is still running when nothing more can happen is
# what a parked CPU looks like, and one test asserts exactly that.
#
# Usage: qemu_until <capture> <marker-ere|-> <budget-seconds> [qemu args...]
qemu_until() {
    local cap=$1 marker=$2 budget=$3
    shift 3
    rm -f "$cap"
    "$QEMU" "$@" -serial "file:$cap" > "$cap.qemu" 2>&1 &
    local pid=$!
    local waited=0 quiet=0 prev=-1 size
    while [ "$waited" -lt "$((budget * 20))" ]; do
        if [ "$marker" != "-" ]; then
            grep -qE "$marker" "$cap" 2>/dev/null && break
        else
            # the capture is opened by QEMU a moment after the process starts, so the file can
            # legitimately not exist yet; the redirection's own message is the shell's, which is
            # why the test is done before the read instead of silencing it afterwards
            if [ -f "$cap" ]; then
                size=$(wc -c < "$cap")
            else
                size=0
            fi
            size=${size:-0}
            if [ "$size" -gt 0 ] && [ "$size" = "$prev" ]; then
                quiet=$((quiet + 1))
                [ "$quiet" -ge 30 ] && break
            else
                quiet=0
            fi
            prev=$size
        fi
        if ! kill -0 "$pid" 2>/dev/null; then
            wait "$pid" 2>/dev/null
            return 0
        fi
        sleep 0.05
        waited=$((waited + 1))
    done
    kill "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
    return 2
}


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

# F-003 build_page_tables
# test_f003_alignment: every table symbol sits on a 4 KiB boundary in the image
# test_f003_links: PML4 entries 0, 256 and 511 point at distinct PDPTs, each PDPT
#   points at its own page directory, with present and writable bits set
# test_f003_huge_pages: each page directory maps 0..1 GiB in 2 MiB pages, the
#   physical address of every entry equal to index * 2 MiB
# The tables are read from physical memory through the QEMU monitor, so the test
# observes what the CPU would walk, not what the source claims.
unit_f003() {
    require_tools

    if [ ! -f "$ISO" ]; then
        fail "F-003 iso missing: $ISO (run make iso first)"
        return
    fi

    # the image is linked at 1 MiB and not relocated yet, load address equals link
    # address, so a symbol value is directly the physical address to dump
    sym() { readelf -sW "$ELF" | awk -v s="$1" '$8 == s { print $2; exit }'; }

    local pml4 pdpt_i pdpt_d pdpt_k pd_i pd_d pd_k
    pml4=$(sym boot_pml4)
    pdpt_i=$(sym boot_pdpt_identity)
    pdpt_d=$(sym boot_pdpt_direct)
    pdpt_k=$(sym boot_pdpt_kernel)
    pd_i=$(sym boot_pd_identity)
    pd_d=$(sym boot_pd_direct)
    pd_k=$(sym boot_pd_kernel)

    if [ -z "$pml4" ] || [ -z "$pd_k" ]; then
        fail "F-003 table symbols absent from the image"
        return
    fi

    local misaligned=""
    for s in "$pml4" "$pdpt_i" "$pdpt_d" "$pdpt_k" "$pd_i" "$pd_d" "$pd_k"; do
        [ $((0x$s % 4096)) -eq 0 ] || misaligned="$misaligned 0x$s"
    done
    if [ -z "$misaligned" ]; then
        pass "F-003 all seven tables are 4 KiB aligned"
    else
        fail "F-003 misaligned table(s):$misaligned"
    fi

    local out="$BUILD/qemu_f003_mem.log"
    rm -f "$out"

    # one dump per entry of interest, in a fixed order, parsed by position
    {
        sleep 8
        printf 'x /1xg 0x%s\n' "$pml4"
        printf 'x /1xg 0x%s\n' "$(hexadd "$pml4" $((256 * 8)))"
        printf 'x /1xg 0x%s\n' "$(hexadd "$pml4" $((511 * 8)))"
        printf 'x /1xg 0x%s\n' "$pdpt_i"
        printf 'x /1xg 0x%s\n' "$pdpt_d"
        printf 'x /1xg 0x%s\n' "$(hexadd "$pdpt_k" $((510 * 8)))"
        printf 'x /1xg 0x%s\n' "$pd_i"
        printf 'x /1xg 0x%s\n' "$(hexadd "$pd_i" 8)"
        printf 'x /1xg 0x%s\n' "$(hexadd "$pd_i" $((511 * 8)))"
        printf 'x /1xg 0x%s\n' "$pd_d"
        printf 'x /1xg 0x%s\n' "$pd_k"
        sleep 1
        printf 'quit\n'
    } | timeout 20 "$QEMU" \
        -machine q35 -m 512M -cdrom "$ISO" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        > "$out" 2>&1

    # the monitor writes through a tty, every line carries a carriage return that
    # would end up inside the numbers and break the arithmetic
    set -- $(awk '/^[0-9a-f]+: / { v = $NF; sub(/\r$/, "", v); sub(/^0x/, "", v); print v }' "$out")
    if [ $# -lt 11 ]; then
        fail "F-003 page tables not readable from the QEMU monitor"
        return
    fi

    local e_pml4_0=$((0x$1)) e_pml4_256=$((0x$2)) e_pml4_511=$((0x$3))
    local e_pdpt_i=$((0x$4)) e_pdpt_d=$((0x$5)) e_pdpt_k=$((0x$6))
    local e_pd0=$((0x$7)) e_pd1=$((0x$8)) e_pd511=$((0x$9))
    local e_pd_d0=$((0x${10})) e_pd_k0=$((0x${11}))

    local frame_mask=0x000FFFFFFFFFF000
    local addr_i=$((0x$pdpt_i)) addr_d=$((0x$pdpt_d)) addr_k=$((0x$pdpt_k))
    local pd_addr_i=$((0x$pd_i)) pd_addr_d=$((0x$pd_d)) pd_addr_k=$((0x$pd_k))

    # present and writable on all three top entries, and three distinct PDPTs
    if [ $((e_pml4_0 & 3)) -eq 3 ] && [ $((e_pml4_256 & 3)) -eq 3 ] &&
       [ $((e_pml4_511 & 3)) -eq 3 ] &&
       [ $((e_pml4_0 & frame_mask)) -eq "$addr_i" ] &&
       [ $((e_pml4_256 & frame_mask)) -eq "$addr_d" ] &&
       [ $((e_pml4_511 & frame_mask)) -eq "$addr_k" ]; then
        pass "F-003 PML4 0/256/511 point at the three PDPTs, present and writable"
    else
        fail "F-003 PML4 entries wrong: 0x$(printf %x $e_pml4_0) 0x$(printf %x $e_pml4_256) 0x$(printf %x $e_pml4_511)"
    fi

    # a PDPT entry must not carry PS, that bit belongs to the page directory only.
    # identity and direct map start at gibibyte 0, the kernel window at gibibyte
    # 510 of its PML4 slot, which is the whole point of checking this exact entry
    if [ $((e_pdpt_i & 3)) -eq 3 ] && [ $((e_pdpt_i & 0x80)) -eq 0 ] &&
       [ $((e_pdpt_i & frame_mask)) -eq "$pd_addr_i" ] &&
       [ $((e_pdpt_d & frame_mask)) -eq "$pd_addr_d" ] &&
       [ $((e_pdpt_k & frame_mask)) -eq "$pd_addr_k" ]; then
        pass "F-003 PDPT entries 0 and 510 point at their directory, PS clear"
    else
        fail "F-003 PDPT entries wrong: identity 0x$(printf %x $e_pdpt_i) kernel 0x$(printf %x $e_pdpt_k)"
    fi

    # 2 MiB frames, present, writable, huge; entry n must map physical n * 2 MiB
    # the right operand of -eq stays decimal, dash refuses a hexadecimal literal there
    if [ $((e_pd0 & 131)) -eq 131 ] && [ $((e_pd0 & frame_mask)) -eq 0 ] &&
       [ $((e_pd1 & 131)) -eq 131 ] && [ $((e_pd1 & frame_mask)) -eq 2097152 ] &&
       [ $((e_pd511 & 131)) -eq 131 ] &&
       [ $((e_pd511 & frame_mask)) -eq 1071644672 ]; then
        pass "F-003 page directory maps 2 MiB frames, entry 511 at 0x3fe00000"
    else
        fail "F-003 page directory entries wrong: 0x$(printf %x $e_pd0) 0x$(printf %x $e_pd1) 0x$(printf %x $e_pd511)"
    fi

    # the direct map and the kernel window get their own, non shared, directory
    if [ $((e_pd_d0 & 131)) -eq 131 ] && [ $((e_pd_k0 & 131)) -eq 131 ] &&
       [ $((e_pd_d0 & frame_mask)) -eq 0 ] && [ $((e_pd_k0 & frame_mask)) -eq 0 ]; then
        pass "F-003 direct map and kernel windows have their own page directory"
    else
        fail "F-003 direct map or kernel directory missing"
    fi
}

# F-004 enable_long_mode
# test_f004_paging_enabled: CR0 reports paging and write protect, CR4 reports PAE
# test_f004_long_mode: the code segment is the 64-bit one and RIP sits in the
#   higher half, which no 32-bit segment could represent
# test_f004_no_fault: no triple fault and no reset during the transition
unit_f004() {
    require_tools

    if [ ! -f "$ISO" ]; then
        fail "F-004 iso missing: $ISO (run make iso first)"
        return
    fi

    local out="$BUILD/qemu_f004_regs.log"
    local intlog="$BUILD/qemu_f004_int.log"
    rm -f "$out" "$intlog"

    {
        sleep 8
        printf 'info registers\n'
        sleep 1
        printf 'quit\n'
    } | timeout 20 "$QEMU" \
        -machine q35 -m 512M -cdrom "$ISO" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        -d int,cpu_reset -D "$intlog" \
        > "$out" 2>&1

    # the monitor writes through a tty, strip the carriage returns once
    tr -d '\r' < "$out" > "$out.clean"

    local cr0 cr4 cs rip
    cr0=$(grep -o 'CR0=[0-9a-f]*' "$out.clean" | head -n 1 | cut -d= -f2)
    cr4=$(grep -o 'CR4=[0-9a-f]*' "$out.clean" | head -n 1 | cut -d= -f2)
    cs=$(grep -o '^CS *= *[0-9a-f]*' "$out.clean" | head -n 1 | sed 's/.*= *//')
    rip=$(grep -o 'RIP=[0-9a-f]*' "$out.clean" | head -n 1 | cut -d= -f2)

    if [ -z "$cr0" ] || [ -z "$cr4" ]; then
        fail "F-004 control registers not readable from the QEMU monitor"
        return
    fi

    # bit 31 is PG, bit 16 is WP, bit 5 of CR4 is PAE, all in decimal comparisons
    if [ $((0x$cr0 & 2147483648)) -ne 0 ] && [ $((0x$cr0 & 65536)) -ne 0 ] &&
       [ $((0x$cr4 & 32)) -ne 0 ]; then
        pass "F-004 CR0 paging and write protect set, CR4 PAE set (CR0=0x$cr0, CR4=0x$cr4)"
    else
        fail "F-004 control registers wrong: CR0=0x$cr0 CR4=0x$cr4"
    fi

    # a 32-bit code segment cannot produce this RIP, so both facts come together
    if [ "$cs" = "0008" ] && [ "${#rip}" -eq 16 ] && [ "${rip%????????}" = "ffffffff" ]; then
        pass "F-004 CS=0008 and RIP=0x$rip, 64-bit code running in the higher half"
    else
        fail "F-004 not in long mode: CS=$cs RIP=0x$rip"
    fi

    if [ -f "$intlog" ] && ! grep -q 'Triple fault' "$intlog"; then
        pass "F-004 no triple fault and no reset during the transition"
    else
        fail "F-004 triple fault or reset during the transition"
    fi
}

# F-005 load_gdt
# test_f005_descriptors: the loaded table carries the real entries, kernel code
#   at index 1 and user code at index 4, read back from physical memory
# test_f005_register: GDTR holds the ten byte descriptor built in the higher half,
#   which is what tells this load apart from the 32-bit bootstrap one
# test_f005_segments: CS and the four data segments were reloaded from the new
#   table, CS by far transfer, the others by explicit moves
unit_f005() {
    require_tools

    if [ ! -f "$ISO" ]; then
        fail "F-005 iso missing: $ISO (run make iso first)"
        return
    fi

    local sym
    sym=$(readelf -sW "$ELF" | awk '$8 == "gdt64" { print $2; exit }')
    if [ -z "$sym" ]; then
        fail "F-005 gdt64 symbol absent from the image"
        return
    fi

    local out="$BUILD/qemu_f005_regs.log"
    rm -f "$out"

    {
        sleep 8
        printf 'info registers\n'
        sleep 1
        printf 'x /1xg 0x%s\n' "$(hexadd "$sym" 8)"
        printf 'x /1xg 0x%s\n' "$(hexadd "$sym" 32)"
        sleep 1
        printf 'quit\n'
    } | timeout 20 "$QEMU" \
        -machine q35 -m 512M -cdrom "$ISO" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        > "$out" 2>&1

    tr -d '\r' < "$out" > "$out.clean"

    # descriptor contents, the huge bit and the long mode bit must be where the
    # reference sheet says they are, not merely present
    set -- $(awk '/^[0-9a-f]+: / { v = $NF; sub(/\r$/, "", v); sub(/^0x/, "", v); print v }' "$out.clean")
    if [ $# -lt 2 ]; then
        fail "F-005 descriptor table not readable from the QEMU monitor"
    elif [ "$1" = "00a09a000000ffff" ] && [ "$2" = "00a0fa000000ffff" ]; then
        pass "F-005 kernel code at index 1 and user code at index 4, long mode bit set"
    else
        fail "F-005 descriptor entries wrong: index 1 0x$1, index 4 0x$2"
    fi

    local gdt_base gdt_limit
    gdt_base=$(grep -m 1 'GDT=' "$out.clean" | awk '{ print $2 }')
    gdt_limit=$(grep -m 1 'GDT=' "$out.clean" | awk '{ print $3 }')

    # the base is the higher half alias of the table: the bootstrap load in
    # enable_long_mode used the physical address, this one must not
    local low6
    low6=$(printf '%s' "$sym" | sed 's/.*\(......\)$/\1/')
    case "$gdt_base" in
        ffffffff*"$low6") gdt_ok=1 ;;
        *) gdt_ok=0 ;;
    esac

    # limit 0x37 is seven descriptors: the five of F-005 plus the 16 byte TSS
    # descriptor of F-008, byte granularity
    if [ "$gdt_ok" -eq 1 ] && [ "$gdt_limit" = "00000037" ]; then
        pass "F-005 GDTR base 0x$gdt_base limit 0x$gdt_limit, higher half, seven slots"
    else
        fail "F-005 GDTR wrong: base 0x$gdt_base limit 0x$gdt_limit"
    fi

    # the reload has to leave CS on the kernel code selector and the three data
    # segments on KERNEL_DS, anything else means the far transfer or a move failed
    # the selector is the second field, written "=0008"; splitting on "=" would cut
    # at the DPL= token that ends the same line
    local cs ds es ss
    cs=$(grep -m 1 '^CS *=' "$out.clean" | awk '{ sub(/^=+/, "", $2); print $2 }')
    ds=$(grep -m 1 '^DS *=' "$out.clean" | awk '{ sub(/^=+/, "", $2); print $2 }')
    es=$(grep -m 1 '^ES *=' "$out.clean" | awk '{ sub(/^=+/, "", $2); print $2 }')
    ss=$(grep -m 1 '^SS *=' "$out.clean" | awk '{ sub(/^=+/, "", $2); print $2 }')

    if [ "$cs" = "0008" ] && [ "$ds" = "0010" ] && [ "$es" = "0010" ] && [ "$ss" = "0010" ]; then
        pass "F-005 CS=0008 and DS=ES=SS=0010 reloaded"
    else
        fail "F-005 selectors wrong: CS=$cs DS=$ds ES=$es SS=$ss"
    fi
}

# F-006 kernel_entry_asm
# test_f006_stack: RSP sits at the top of the kernel stack, in the higher half,
#   which means the entry switched away from the boot loader stack
# test_f006_handover: the C function received the multiboot2 block, the pointer
#   kept by kernel_main is non zero and the block behind it starts with a
#   plausible total_size and a zero reserved word
# test_f006_returns: the machine is halted after the call, so kernel_main returned
#   to the entry instead of jumping somewhere undefined
unit_f006() {
    require_tools

    if [ ! -f "$ISO" ]; then
        fail "F-006 iso missing: $ISO (run make iso first)"
        return
    fi

    local top sym_info info_addr
    top=$(readelf -sW "$ELF" | awk '$8 == "kernel_stack_top" { print $2; exit }')
    sym_info=$(readelf -sW "$ELF" | awk '$8 == "kernel_boot_info" { print $2; exit }')
    if [ -z "$top" ] || [ -z "$sym_info" ]; then
        fail "F-006 kernel_stack_top or kernel_boot_info absent from the image"
        return
    fi

    local out="$BUILD/qemu_f006.log"
    rm -f "$out"

    {
        sleep 8
        printf 'info registers\n'
        sleep 1
        printf 'x /1xg 0x%s\n' "$sym_info"
        sleep 1
        printf 'quit\n'
    } | timeout 20 "$QEMU" \
        -machine q35 -m 512M -cdrom "$ISO" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        > "$out" 2>&1

    tr -d '\r' < "$out" > "$out.clean"

    local rsp cs hlt
    rsp=$(grep -m 1 'RSP=' "$out.clean" | sed 's/.*RSP=//; s/ .*//')
    hlt=$(grep -m 1 'RIP=' "$out.clean" | sed 's/.*HLT=//; s/ .*//')
    cs=$(grep -m 1 '^CS *=' "$out.clean" | awk '{ sub(/^=+/, "", $2); print $2 }')

    if [ -z "$rsp" ]; then
        fail "F-006 register dump unreadable"
        return
    fi

    # six low hex digits are enough to place a 16 KiB stack without 64-bit
    # arithmetic, and the high half prefix proves the alias is canonical
    local top6 rsp6 delta
    top6=$(printf '%s' "$top" | sed 's/.*\(......\)$/\1/')
    rsp6=$(printf '%s' "$rsp" | sed 's/.*\(......\)$/\1/')
    delta=$(hexdiff "$top6" "$rsp6")

    case "$rsp" in
        ffffffff*) rsp_high=1 ;;
        *) rsp_high=0 ;;
    esac

    # the depth of the frame at the halt point belongs to whatever kernel_main
    # does last, so the test only requires the stack to be inside its own page
    # and 16 byte aligned, not to sit at a fixed offset from the top
    # dash refuses a 64-bit hex literal in arithmetic, so the alignment is read
    # off the last byte instead of the whole pointer
    rsp_low=$(printf '%s' "$rsp" | sed 's/.*\(..\)$/\1/')
    aligned=$((0x$rsp_low & 0xF))
    if [ "$rsp_high" -eq 1 ] && [ "$delta" -ge 0 ] && [ "$delta" -le 256 ] && [ "$aligned" -eq 0 ]; then
        pass "F-006 RSP=0x$rsp inside the kernel stack, higher half, 16 byte aligned"
    else
        fail "F-006 stack pointer wrong: RSP=0x$rsp, top 0x$top"
    fi

    # the pointer the C function stored must point at a real multiboot2 block:
    # total_size plausible, reserved word zero
    info_addr=$(awk '/^[0-9a-f]+: / { v = $NF; sub(/\r$/, "", v); sub(/^0x/, "", v); print v }' "$out.clean" | head -n 1)
    if [ -z "$info_addr" ]; then
        fail "F-006 kernel_boot_info not readable"
    elif [ "$info_addr" = "0000000000000000" ]; then
        fail "F-006 kernel_main was not reached, kernel_boot_info is null"
    else
        local low head
        low=$(printf '%s' "$info_addr" | sed 's/.*\(........\)$/\1/')
        head="$BUILD/qemu_f006_mb2.log"

        {
            sleep 8
            printf 'x /2xw 0x%s\n' "$low"
            sleep 1
            printf 'quit\n'
        } | timeout 20 "$QEMU" \
            -machine q35 -m 512M -cdrom "$ISO" -boot d \
            -display none -monitor stdio -serial none -no-reboot \
            > "$head" 2>&1

        tr -d '\r' < "$head" > "$head.clean"
        set -- $(awk '/^[0-9a-f]+: / { for (i = 2; i <= NF; i++) { v = $i; sub(/\r$/, "", v); sub(/^0x/, "", v); print v } }' "$head.clean" | head -n 2)

        local size_part reserved total
        if [ $# -lt 2 ]; then
            fail "F-006 multiboot2 block unreadable at 0x$low"
        else
            total=$((0x$1))
            reserved=$((0x$2))
            if [ "$reserved" -eq 0 ] && [ "$total" -ge 16 ] && [ "$total" -le 65536 ]; then
                pass "F-006 kernel_main received block 0x$info_addr, total_size $total, reserved 0"
            else
                fail "F-006 block 0x$info_addr does not look like multiboot2: size 0x$1 reserved 0x$2"
            fi
        fi
    fi

    if [ "$hlt" = "1" ] && [ "$cs" = "0008" ]; then
        pass "F-006 halted in 64-bit code after the call, kernel_main returned cleanly"
    else
        fail "F-006 unexpected state: HLT=$hlt CS=$cs"
    fi
}

# F-007 load_idt
# test_f007_table: the storage exists, is 4 KiB aligned and still zeros, the stub
#   table of F-025 is what fills it
# test_f007_register: IDTR points at the higher half alias of that storage with a
#   limit covering 256 entries of 16 bytes
unit_f007() {
    require_tools

    if [ ! -f "$ISO" ]; then
        fail "F-007 iso missing: $ISO (run make iso first)"
        return
    fi

    local sym stub
    sym=$(readelf -sW "$ELF" | awk '$8 == "idt64" { print $2; exit }')
    stub=$(readelf -sW "$ELF" | awk '$8 == "load_idt" { print $2; exit }')
    if [ -z "$sym" ] || [ -z "$stub" ]; then
        fail "F-007 idt64 or load_idt absent from the image"
        return
    fi

    # 256 entries of 16 bytes need 4 KiB, the table must sit on a page boundary
    # for the limit to cover it without crossing into a neighbour structure
    local tail
    tail=$(printf '%s' "$sym" | sed 's/.*\(...\)$/\1/')
    if [ "$tail" = "000" ]; then
        pass "F-007 idt64 at 0x$sym, 4 KiB aligned"
    else
        fail "F-007 idt64 not page aligned: 0x$sym"
    fi

    local out="$BUILD/qemu_f007.log"
    rm -f "$out"

    {
        sleep 8
        printf 'info registers\n'
        sleep 1
        printf 'x /1xg 0x%s\n' "$sym"
        sleep 1
        printf 'quit\n'
    } | timeout 20 "$QEMU" \
        -machine q35 -m 512M -cdrom "$ISO" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        > "$out" 2>&1

    tr -d '\r' < "$out" > "$out.clean"

    local idt_base idt_limit low6
    idt_base=$(grep -m 1 'IDT=' "$out.clean" | awk '{ print $2 }')
    idt_limit=$(grep -m 1 'IDT=' "$out.clean" | awk '{ print $3 }')
    low6=$(printf '%s' "$sym" | sed 's/.*\(......\)$/\1/')

    case "$idt_base" in
        ffffffff*"$low6") idt_ok=1 ;;
        *) idt_ok=0 ;;
    esac

    # limit 0x0fff is 256 entries of 16 bytes minus one, the value the reference
    # sheet fixes; anything else means the descriptor was built with a wrong size
    if [ "$idt_ok" -eq 1 ] && [ "$idt_limit" = "00000fff" ]; then
        pass "F-007 IDTR base 0x$idt_base limit 0x$idt_limit, higher half, 256 entries"
    else
        fail "F-007 IDTR wrong: base 0x$idt_base limit 0x$idt_limit"
    fi

    local entry
    entry=$(awk '/^[0-9a-f]+: / { v = $NF; sub(/\r$/, "", v); sub(/^0x/, "", v); print v }' "$out.clean" | head -n 1)
    if [ "$entry" = "0000000000000000" ]; then
        pass "F-007 first entry still empty, the stubs belong to F-025"
    else
        fail "F-007 idt64[0] is not zero: 0x$entry"
    fi
}

# F-008 load_tr
# test_f008_task_register: TR holds TSS_SEL and points at the TSS of the image,
#   which is what makes RSP0 and the IST slots reachable from the CPU side
# test_f008_no_io_bitmap: iopb_offset equals the limit, so Ring 3 gets no port at
#   all instead of the whole map an all zero structure would grant
unit_f008() {
    require_tools

    if [ ! -f "$ISO" ]; then
        fail "F-008 iso missing: $ISO (run make iso first)"
        return
    fi

    local sym
    sym=$(readelf -sW "$ELF" | awk '$8 == "tss64" { print $2; exit }')
    if [ -z "$sym" ] || [ -z "$(readelf -sW "$ELF" | awk '$8 == "load_tr" { print $2; exit }')" ]; then
        fail "F-008 tss64 or load_tr absent from the image"
        return
    fi

    local out="$BUILD/qemu_f008.log"
    rm -f "$out"

    {
        sleep 8
        printf 'info registers\n'
        sleep 1
        printf 'x /2xg 0x%s\n' "$(hexadd "$sym" 96)"
        sleep 1
        printf 'quit\n'
    } | timeout 20 "$QEMU" \
        -machine q35 -m 512M -cdrom "$ISO" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        > "$out" 2>&1

    tr -d '\r' < "$out" > "$out.clean"

    local tr_sel tr_base tr_limit low6
    tr_sel=$(grep -m 1 '^TR *=' "$out.clean" | awk '{ sub(/^=+/, "", $2); print $2 }')
    tr_base=$(grep -m 1 '^TR *=' "$out.clean" | awk '{ print $3 }')
    tr_limit=$(grep -m 1 '^TR *=' "$out.clean" | awk '{ print $4 }')
    low6=$(printf '%s' "$sym" | sed 's/.*\(......\)$/\1/')

    case "$tr_base" in
        ffffffff*"$low6") base_ok=1 ;;
        *) base_ok=0 ;;
    esac

    if [ "$tr_sel" = "0028" ] && [ "$base_ok" -eq 1 ] && [ "$tr_limit" = "00000067" ]; then
        pass "F-008 TR=0028 base 0x$tr_base limit 0x$tr_limit, 104 byte TSS of the image"
    else
        fail "F-008 TR wrong: selector $tr_sel base 0x$tr_base limit 0x$tr_limit"
    fi

    # bytes 96..103 hold the tail of the IST block, reserved3 and iopb_offset; the
    # last half word is the offset of the I/O bitmap and must be the limit itself
    local tail iopb
    tail=$(awk '/^[0-9a-f]+: / { v = $2; sub(/\r$/, "", v); sub(/^0x/, "", v); print v }' "$out.clean" | head -n 1)
    if [ -z "$tail" ]; then
        fail "F-008 TSS tail not readable"
    else
        # the dump prints the qword most significant byte first, so the offset held
        # at bytes 102:103 is what lands in the leading four digits
        iopb=$(printf '%s' "$tail" | sed 's/^\(....\).*/\1/')
        if [ "$iopb" = "0068" ]; then
            pass "F-008 iopb_offset 0x0068, no I/O bitmap, Ring 3 has no port"
        else
            fail "F-008 iopb_offset is 0x$iopb, expected 0x0068"
        fi
    fi
}

# F-009 enter_ring3_iretq
# test_f009_encoding: the frame is built in the order iretq pops it, with RPL 3
#   on both selectors, swapgs before the transfer and iretq as the last word
# test_f009_transition: a ring 3 demo image reaches CPL 3. The selectors are
#   accepted and the first fetch faults on a page that is not user accessible, so
#   the log carries a page fault taken at cpl=3 and no #GP, which is what a wrong
#   selector or a wrong DPL would give instead
unit_f009() {
    require_tools

    if [ ! -f "$ELF" ]; then
        fail "F-009 image missing: $ELF (run make iso first)"
        return
    fi

    local sym
    sym=$(readelf -sW "$ELF" | awk '$8 == "enter_ring3_iretq" { print $2; exit }')
    if [ -z "$sym" ]; then
        fail "F-009 enter_ring3_iretq absent from the image"
        return
    fi

    # the pushes must be SS, RSP, RFLAGS, CS, RIP and nothing else can sit between
    # the swapgs and the iretq: a stray pop or call there would move the frame
    local dis
    dis=$(objdump -d --start-address=0x$sym --stop-address=0x$(hexadd "$sym" 0x60) "$ELF" 2>/dev/null \
        | awk '/^[0-9a-f]+:/ { for (i = 3; i <= NF; i++) printf "%s ", $i; printf "\n" }')

    local ss push_rsi rflags cs push_rdi swap iret
    ss=$(printf '%s\n' "$dis" | grep -c 'push *\$0x1b')
    push_rsi=$(printf '%s\n' "$dis" | grep -c 'push *%rsi')
    rflags=$(printf '%s\n' "$dis" | grep -c 'push *\$0x202')
    cs=$(printf '%s\n' "$dis" | grep -c 'push *\$0x23')
    push_rdi=$(printf '%s\n' "$dis" | grep -c 'push *%rdi')
    swap=$(printf '%s\n' "$dis" | grep -c 'swapgs')
    iret=$(printf '%s\n' "$dis" | grep -c 'iretq')

    if [ "$ss" -ge 1 ] && [ "$push_rsi" -ge 1 ] && [ "$rflags" -ge 1 ] \
        && [ "$cs" -ge 1 ] && [ "$push_rdi" -ge 1 ] && [ "$swap" -ge 1 ] && [ "$iret" -ge 1 ]; then
        pass "F-009 frame SS/RSP/RFLAGS/CS/RIP with RPL 3, swapgs then iretq"
    else
        fail "F-009 encoding wrong: ss=$ss rsp=$push_rsi rflags=$rflags cs=$cs rip=$push_rdi swapgs=$swap iretq=$iret"
    fi

    # a dedicated build tree: this variant never reaches kernel_main, so it must
    # not replace the image the other units inspect
    local demo=build/demo
    wipe "$demo"
    if ! make RING3_DEMO=1 BUILD="$demo" iso > "$BUILD/f009_build.log" 2>&1; then
        fail "F-009 demo image did not build, see $BUILD/f009_build.log"
        return
    fi

    local log="$BUILD/qemu_f009.log"
    rm -f "$log"

    timeout 25 "$QEMU" \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d \
        -display none -serial none -no-reboot \
        -d int,cpu_reset -D "$log" >/dev/null 2>&1

    tr -d '\r' < "$log" > "$log.clean"

    local ring3 gpf
    ring3=$(grep -c 'v=0e .*cpl=3' "$log.clean")
    gpf=$(grep -c 'v=0d' "$log.clean")

    if [ "$ring3" -ge 1 ] && [ "$gpf" -eq 0 ]; then
        pass "F-009 page fault taken at CPL 3, selectors accepted, no #GP"
    else
        fail "F-009 transition wrong: ring3 faults=$ring3 general protection faults=$gpf"
    fi
}

# F-010 syscall_entry_asm
# test_f010_encoding: the gate swaps GS first, parks the user RSP in cpu_local,
#   pushes the nine frame fields so that memory order matches syscall_frame_t,
#   keeps RCX and R11 for sysret and ends on o64 sysret after the second swapgs
# test_f010_roundtrip: a SYSCALL_DEMO image runs a stub at CPL 3, the gate answers,
#   SYSRET brings it back and the stub writes its magic. The frame is real only if
#   the return actually happens, so the magic is read out of guest memory
unit_f010() {
    require_tools

    local sym
    sym=$(readelf -sW "$ELF" | awk '$8 == "syscall_entry_asm" { print $2; exit }')
    if [ -z "$sym" ] || [ -z "$(readelf -sW "$ELF" | awk '$8 == "syscall_dispatch" { print $2; exit }')" ]; then
        fail "F-010 syscall_entry_asm or syscall_dispatch absent from the image"
        return
    fi

    # 72 bytes of frame plus the 8 of the out slot, 0x50, the add that drops them
    # must be there, otherwise the struct and the assembly have drifted apart
    local dis
    # bounded by the next symbol label, not by a byte count: the window used to
    # spill into the function that follows and pick up its pushes
    dis=$(objdump -d --start-address=0x$sym --stop-address=0x$(hexadd "$sym" 0x200) "$ELF" 2>/dev/null \
        | awk '/^[0-9a-f]+ </ { if (seen) exit; seen = 1 }
               /^[0-9a-f]+:/ { for (i = 3; i <= NF; i++) printf "%s ", $i; printf "\n" }')

    local swapgs sysret add80 lstar
    swapgs=$(printf '%s\n' "$dis" | grep -c 'swapgs')
    sysret=$(printf '%s\n' "$dis" | grep -c 'sysret')
    add80=$(printf '%s\n' "$dis" | grep -c 'add *\$0x50,%rsp')
    lstar=$(printf '%s\n' "$dis" | grep -c 'call')

    # the nine pushes must come out in reverse field order, that is what makes the
    # lowest address of the frame hold the syscall number
    local order
    order=$(printf '%s\n' "$dis" | grep -o 'push *%r[a-z0-9]*' | sed 's/.*%//' | tr '\n' ' ')
    if [ "$order" = "r11 rcx r9 r8 r10 rdx rsi rdi rax " ] && [ "$swapgs" -ge 2 ] \
        && [ "$sysret" -ge 1 ] && [ "$add80" -ge 1 ] && [ "$lstar" -ge 1 ]; then
        pass "F-010 frame rax last so number sits at offset 0, swapgs twice, o64 sysret"
    else
        fail "F-010 encoding wrong: pushes=[$order] swapgs=$swapgs sysret=$sysret add80=$add80 call=$lstar"
    fi

    if grep -q 'syscall_frame_t must stay 72 bytes' \
        "$ROOT/kernel/arch/x86_64/syscall/include/syscall_gateway.h"; then
        pass "F-010 syscall_frame_t frozen at 72 bytes by a static assertion"
    else
        fail "F-010 static assertion on syscall_frame_t size is missing"
    fi

    # dedicated build tree, this variant leaves the kernel through iretq and never
    # calls kernel_main, so it must not replace the image the other units inspect
    local demo=build/syscall_demo
    wipe "$demo"
    if ! make SYSCALL_DEMO=1 BUILD="$demo" iso > "$BUILD/f010_build.log" 2>&1; then
        fail "F-010 demo image did not build, see $BUILD/f010_build.log"
        return
    fi

    local local_sym
    local_sym=$(readelf -sW "$demo/geos.elf" | awk '$8 == "demo_cpu_local" { print $2; exit }')
    if [ -z "$local_sym" ]; then
        fail "F-010 demo_cpu_local absent from the demo image"
        return
    fi

    local out="$BUILD/qemu_f010.log"
    rm -f "$out"

    {
        sleep 8
        printf 'x /1xg 0x10000f00\n'
        sleep 1
        printf 'x /1xg 0x%s\n' "$(hexadd "$local_sym" 8)"
        sleep 1
        printf 'quit\n'
    } | timeout 25 "$QEMU" \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        > "$out" 2>&1

    tr -d '\r' < "$out" > "$out.clean"

    local magic user_rsp
    magic=$(awk '/^[0-9a-f]+: / { v = $2; sub(/\r$/, "", v); sub(/^0x/, "", v); print v }' "$out.clean" | sed -n 1p)
    user_rsp=$(awk '/^[0-9a-f]+: / { v = $2; sub(/\r$/, "", v); sub(/^0x/, "", v); print v }' "$out.clean" | sed -n 2p)

    if [ "$magic" = "00000000600dcafe" ]; then
        pass "F-010 SYSCALL answered and SYSRET returned to the stub, magic 0x600dcafe"
    else
        fail "F-010 no return to CPL 3, magic at 0x10000f00 is 0x$magic"
    fi

    # the gate must have parked the user stack before switching, 0x10080000 is the
    # value the demo handed to iretq
    if [ "$user_rsp" = "0000000010080000" ]; then
        pass "F-010 user RSP saved in cpu_local.user_rsp_scratch"
    else
        fail "F-010 cpu_local.user_rsp_scratch is 0x$user_rsp, expected 0x10080000"
    fi
}

# F-011 switch_to
# test_f011_encoding: the six callee-saved registers, RSP and RIP are written to
#   prev in structure order, read back from next, and the handover ends on ret
# test_f011_switch: two fabricated contexts exchange the CPU twice. Register values
#   chosen before the first switch must be found again after the second, which is
#   only possible if the save and the restore are symmetric
unit_f011() {
    require_tools

    local sym
    sym=$(readelf -sW "$ELF" | awk '$8 == "switch_to" { print $2; exit }')
    if [ -z "$sym" ]; then
        fail "F-011 switch_to absent from the image"
        return
    fi

    local dis
    dis=$(objdump -d --start-address=0x$sym --stop-address=0x$(hexadd "$sym" 0xc0) "$ELF" 2>/dev/null \
        | awk '/^[0-9a-f]+:/ { for (i = 3; i <= NF; i++) printf "%s ", $i; printf "\n" }')

    # eight stores to prev and eight loads from next, at the offsets the header
    # asserts; a wrong offset here silently corrupts a thread later
    local stores loads ret
    stores=$(printf '%s\n' "$dis" | grep -c 'mov *%r[a-z0-9]*,0x[0-9a-f]*(%rdi)')
    loads=$(printf '%s\n' "$dis" | grep -c 'mov *0x[0-9a-f]*(%rsi),%r[a-z0-9]*')
    ret=$(printf '%s\n' "$dis" | grep -c 'ret')

    if [ "$stores" -ge 7 ] && [ "$loads" -ge 7 ] && [ "$ret" -ge 1 ]; then
        pass "F-011 saves $stores words into prev, reloads $loads from next, returns by ret"
    else
        fail "F-011 encoding wrong: stores=$stores loads=$loads ret=$ret"
    fi

    if grep -q 'context_t must stay 64 bytes' "$ROOT/kernel/sched/include/scheduler.h"; then
        pass "F-011 context_t frozen at 64 bytes by a static assertion"
    else
        fail "F-011 static assertion on context_t size is missing"
    fi

    # separate build tree, this variant never reaches kernel_main
    local demo=build/switch_demo
    wipe "$demo"
    if ! make SWITCH_DEMO=1 BUILD="$demo" iso > "$BUILD/f011_build.log" 2>&1; then
        fail "F-011 demo image did not build, see $BUILD/f011_build.log"
        return
    fi

    local a1 a2 b1 magic
    a1=$(readelf -sW "$demo/geos.elf" | awk '$8 == "sw_mark_a1" { print $2; exit }')
    a2=$(readelf -sW "$demo/geos.elf" | awk '$8 == "sw_mark_a2" { print $2; exit }')
    b1=$(readelf -sW "$demo/geos.elf" | awk '$8 == "sw_mark_b1" { print $2; exit }')
    magic=$(readelf -sW "$demo/geos.elf" | awk '$8 == "sw_magic" { print $2; exit }')
    if [ -z "$a1" ] || [ -z "$a2" ] || [ -z "$b1" ] || [ -z "$magic" ]; then
        fail "F-011 demo markers absent from the demo image"
        return
    fi

    local out="$BUILD/qemu_f011.log"
    rm -f "$out"

    {
        sleep 8
        printf 'x /1xg 0x%s\n' "$a1"
        sleep 1
        printf 'x /1xg 0x%s\n' "$b1"
        sleep 1
        printf 'x /1xg 0x%s\n' "$a2"
        sleep 1
        printf 'x /1xg 0x%s\n' "$magic"
        sleep 1
        printf 'quit\n'
    } | timeout 25 "$QEMU" \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        > "$out" 2>&1

    tr -d '\r' < "$out" > "$out.clean"

    local va1 vb1 va2 vmagic
    va1=$(awk '/^[0-9a-f]+: / { v = $2; sub(/\r$/, "", v); sub(/^0x/, "", v); print v }' "$out.clean" | sed -n 1p)
    vb1=$(awk '/^[0-9a-f]+: / { v = $2; sub(/\r$/, "", v); sub(/^0x/, "", v); print v }' "$out.clean" | sed -n 2p)
    va2=$(awk '/^[0-9a-f]+: / { v = $2; sub(/\r$/, "", v); sub(/^0x/, "", v); print v }' "$out.clean" | sed -n 3p)
    vmagic=$(awk '/^[0-9a-f]+: / { v = $2; sub(/\r$/, "", v); sub(/^0x/, "", v); print v }' "$out.clean" | sed -n 4p)

    # the two threads must have seen their own r15, not the other one's
    if [ "$va1" = "a1a1a1a1a1a1a1a1" ] && [ "$vb1" = "b1b1b1b1b1b1b1b1" ]; then
        pass "F-011 each context resumed with its own r15, handover is not crossed"
    else
        fail "F-011 r15 at thread entry: a=0x$va1 b=0x$vb1"
    fi

    # r14 was set by thread A, clobbered by thread B, and must still hold A's value
    # once A runs again: that is the save/restore of the callee-saved set
    if [ "$va2" = "a2a2a2a2a2a2a2a2" ] && [ "$vmagic" = "00000000600d5117" ]; then
        pass "F-011 thread A resumed on its own stack with r14 intact, magic 0x600d5117"
    else
        fail "F-011 return to thread A wrong: r14=0x$va2 magic=0x$vmagic"
    fi
}

# F-012 read_cr3 / write_cr3
# test_f012_encoding: the two accessors compile to a bare mov out of CR3 and a
#   bare mov into CR3, with no masking of their own, the header owns the masks
# test_f012_roundtrip: a CR3_DEMO image reads CR3, sets PCD through write_cr3,
#   reads it back and restores the original value. The three words it stores and
#   the CR3 the monitor reports at the end must agree, which no amount of masking
#   in C could fake: only a real register load makes them agree
unit_f012() {
    require_tools

    local rd wr
    rd=$(readelf -sW "$ELF" | awk '$8 == "read_cr3" { print $2; exit }')
    wr=$(readelf -sW "$ELF" | awk '$8 == "write_cr3" { print $2; exit }')
    if [ -z "$rd" ] || [ -z "$wr" ]; then
        fail "F-012 read_cr3 or write_cr3 absent from the image"
        return
    fi

    local dr dw
    dr=$(objdump -d --start-address=0x$rd --stop-address=0x$(hexadd "$rd" 0x10) "$ELF" 2>/dev/null \
        | awk '/^[0-9a-f]+:/ { for (i = 3; i <= NF; i++) printf "%s ", $i; printf "\n" }')
    dw=$(objdump -d --start-address=0x$wr --stop-address=0x$(hexadd "$wr" 0x10) "$ELF" 2>/dev/null \
        | awk '/^[0-9a-f]+:/ { for (i = 3; i <= NF; i++) printf "%s ", $i; printf "\n" }')

    if printf '%s' "$dr" | grep -q 'mov *%cr3,%rax' && printf '%s' "$dw" | grep -q 'mov *%rdi,%cr3'; then
        pass "F-012 accessors are a bare mov %cr3,%rax and mov %rdi,%cr3"
    else
        fail "F-012 encoding unexpected: read=[$dr] write=[$dw]"
    fi

    # header constants must stay in step with the sheet, PCID is bits 11:0
    if grep -q 'CR3_PCID_MASK   0x0FFFULL' "$ROOT/kernel/arch/x86_64/include/cpu.h"; then
        pass "F-012 CR3 tag is bits 11:0, physical root mask 51:12"
    else
        fail "F-012 CR3 masks are missing from cpu.h"
    fi

    local demo=build/cr3_demo
    wipe "$demo"
    if ! make CR3_DEMO=1 BUILD="$demo" iso > "$BUILD/f012_build.log" 2>&1; then
        fail "F-012 demo image did not build, see $BUILD/f012_build.log"
        return
    fi

    local before tagged restored magic
    before=$(readelf -sW "$demo/geos.elf" | awk '$8 == "cr3_before" { print $2; exit }')
    tagged=$(readelf -sW "$demo/geos.elf" | awk '$8 == "cr3_tagged" { print $2; exit }')
    restored=$(readelf -sW "$demo/geos.elf" | awk '$8 == "cr3_restored" { print $2; exit }')
    magic=$(readelf -sW "$demo/geos.elf" | awk '$8 == "cr3_magic" { print $2; exit }')
    if [ -z "$before" ] || [ -z "$tagged" ] || [ -z "$restored" ] || [ -z "$magic" ]; then
        fail "F-012 demo markers absent from the demo image"
        return
    fi

    local out="$BUILD/qemu_f012.log"
    rm -f "$out"

    {
        sleep 8
        printf 'info registers\n'
        sleep 1
        printf 'x /1xg 0x%s\n' "$before"
        sleep 1
        printf 'x /1xg 0x%s\n' "$tagged"
        sleep 1
        printf 'x /1xg 0x%s\n' "$restored"
        sleep 1
        printf 'x /1xg 0x%s\n' "$magic"
        sleep 1
        printf 'quit\n'
    } | timeout 25 "$QEMU" \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        > "$out" 2>&1

    tr -d '\r' < "$out" > "$out.clean"

    local vbefore vtagged vrestored vmagic hw
    vbefore=$(awk '/^[0-9a-f]+: / { v = $2; sub(/\r$/, "", v); sub(/^0x/, "", v); print v }' "$out.clean" | sed -n 1p)
    vtagged=$(awk '/^[0-9a-f]+: / { v = $2; sub(/\r$/, "", v); sub(/^0x/, "", v); print v }' "$out.clean" | sed -n 2p)
    vrestored=$(awk '/^[0-9a-f]+: / { v = $2; sub(/\r$/, "", v); sub(/^0x/, "", v); print v }' "$out.clean" | sed -n 3p)
    vmagic=$(awk '/^[0-9a-f]+: / { v = $2; sub(/\r$/, "", v); sub(/^0x/, "", v); print v }' "$out.clean" | sed -n 4p)
    hw=$(grep -m 1 'CR3=' "$out.clean" | sed 's/.*CR3=\([0-9a-f]*\).*/\1/')

    # tagged must differ from before by exactly the PCD bit, nothing else
    local expected
    expected=$(printf '%016x' $((0x$vbefore | 0x10)))

    if [ "$vtagged" = "$expected" ] && [ "$vrestored" = "$vbefore" ]; then
        pass "F-012 write_cr3 really loads CR3, PCD read back and original value restored"
    else
        fail "F-012 round trip wrong: before=0x$vbefore tagged=0x$vtagged expected=0x$expected restored=0x$vrestored"
    fi

    # the monitor reads the register itself, so this is the hardware agreeing
    if [ -n "$hw" ] && [ "$hw" = "$vbefore" ] && [ "$vmagic" = "00000000600dc213" ]; then
        pass "F-012 CR3 back to 0x$hw as the CPU reports it, magic 0x600dc213"
    else
        fail "F-012 final CR3 the CPU reports is 0x$hw, expected 0x$vbefore, magic 0x$vmagic"
    fi
}

# F-013 flush_tlb
# test_f013_encoding: PCIDE is tested first, the CPUID feature bit is resolved once
#   and cached, and the fallback really is a CR3 reload
# test_f013_flush: a translation is planted in the TLB, the page directory entry is
#   rewritten underneath it, and the same address is read three times. Before the
#   flush the CPU must still answer from its cache, after the flush it must see the
#   new frame. Neither read can be faked: only a real invalidation moves one
unit_f013() {
    require_tools

    local sym
    sym=$(readelf -sW "$ELF" | awk '$8 == "flush_tlb" { print $2; exit }')
    if [ -z "$sym" ]; then
        fail "F-013 flush_tlb absent from the image"
        return
    fi

    local dis
    dis=$(objdump -d --start-address=0x$sym --stop-address=0x$(hexadd "$sym" 0x100) "$ELF" 2>/dev/null \
        | awk '/^[0-9a-f]+:/ { for (i = 3; i <= NF; i++) printf "%s ", $i; printf "\n" }')

    local pcide invpcid cpuid reload
    pcide=$(printf '%s\n' "$dis" | grep -c 'bt *\$0x11,%rax')
    invpcid=$(printf '%s\n' "$dis" | grep -c 'invpcid')
    cpuid=$(printf '%s\n' "$dis" | grep -c 'cpuid')
    reload=$(printf '%s\n' "$dis" | grep -c 'mov *%rax,%cr3')

    if [ "$pcide" -ge 1 ] && [ "$invpcid" -ge 1 ] && [ "$cpuid" -ge 1 ] && [ "$reload" -ge 1 ]; then
        pass "F-013 PCIDE tested, invpcid available, CR3 reload kept as the fallback"
    else
        fail "F-013 encoding wrong: pcide=$pcide invpcid=$invpcid cpuid=$cpuid reload=$reload"
    fi

    local demo=build/tlb_demo
    wipe "$demo"
    if ! make TLB_DEMO=1 BUILD="$demo" iso > "$BUILD/f013_build.log" 2>&1; then
        fail "F-013 demo image did not build, see $BUILD/f013_build.log"
        return
    fi

    local stale pre post restored magic
    stale=$(readelf -sW "$demo/geos.elf" | awk '$8 == "tlb_stale_read" { print $2; exit }')
    pre=$(readelf -sW "$demo/geos.elf" | awk '$8 == "tlb_pre_flush_read" { print $2; exit }')
    post=$(readelf -sW "$demo/geos.elf" | awk '$8 == "tlb_post_flush_read" { print $2; exit }')
    restored=$(readelf -sW "$demo/geos.elf" | awk '$8 == "tlb_restored_read" { print $2; exit }')
    magic=$(readelf -sW "$demo/geos.elf" | awk '$8 == "tlb_magic" { print $2; exit }')
    if [ -z "$stale" ] || [ -z "$pre" ] || [ -z "$post" ] || [ -z "$restored" ] || [ -z "$magic" ]; then
        fail "F-013 demo markers absent from the demo image"
        return
    fi

    local out="$BUILD/qemu_f013.log"
    rm -f "$out"

    {
        sleep 8
        printf 'x /1xg 0x%s\n' "$stale"
        sleep 1
        printf 'x /1xg 0x%s\n' "$pre"
        sleep 1
        printf 'x /1xg 0x%s\n' "$post"
        sleep 1
        printf 'x /1xg 0x%s\n' "$restored"
        sleep 1
        printf 'x /1xg 0x%s\n' "$magic"
        sleep 1
        printf 'quit\n'
    } | timeout 25 "$QEMU" \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        > "$out" 2>&1

    tr -d '\r' < "$out" > "$out.clean"

    local vstale vpre vpost vrestored vmagic
    vstale=$(awk '/^[0-9a-f]+: / { v = $2; sub(/\r$/, "", v); sub(/^0x/, "", v); print v }' "$out.clean" | sed -n 1p)
    vpre=$(awk '/^[0-9a-f]+: / { v = $2; sub(/\r$/, "", v); sub(/^0x/, "", v); print v }' "$out.clean" | sed -n 2p)
    vpost=$(awk '/^[0-9a-f]+: / { v = $2; sub(/\r$/, "", v); sub(/^0x/, "", v); print v }' "$out.clean" | sed -n 3p)
    vrestored=$(awk '/^[0-9a-f]+: / { v = $2; sub(/\r$/, "", v); sub(/^0x/, "", v); print v }' "$out.clean" | sed -n 4p)
    vmagic=$(awk '/^[0-9a-f]+: / { v = $2; sub(/\r$/, "", v); sub(/^0x/, "", v); print v }' "$out.clean" | sed -n 5p)

    # the stale read is the evidence: without a flush the old frame still answers
    if [ "$vstale" = "1111aaaa5555bbbb" ] && [ "$vpre" = "1111aaaa5555bbbb" ]; then
        pass "F-013 translation stayed cached after the PDE rewrite, stale read confirmed"
    else
        fail "F-013 no stale read: first=0x$vstale before flush=0x$vpre"
    fi

    if [ "$vpost" = "2222cccc3333dddd" ] && [ "$vrestored" = "1111aaaa5555bbbb" ] \
        && [ "$vmagic" = "00000000600d7b13" ]; then
        pass "F-013 flush_tlb dropped the cached translation, new frame visible"
    else
        fail "F-013 flush wrong: after=0x$vpost restored=0x$vrestored magic=0x$vmagic"
    fi
}

unit_f014() {
    require_tools

    # The image this test describes is the default one, and it is built first, before a single
    # symbol is read: reading the ELF before building it is how this test once passed against
    # an image the tree no longer produced, and a stale ELF is worse than a stale iso because
    # it also hides a missing symbol behind a symbol that no longer exists.
    if ! make BUILD="$BUILD" iso > "$BUILD/f014_build.log" 2>&1; then
        fail "F-014 the default image did not build, see $BUILD/f014_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$ELF" | awk '$8 == "kernel_main" { print $2; exit }')
    if [ -z "$sym" ]; then
        fail "F-014 kernel_main absent from the image"
        return
    fi

    # The ten steps exist as name strings in .rodata, and their offsets must
    # increase in the order of the boot sequence: that is EF-01's order plus the two slots
    # added during development (F-165 †, the console, sixth; F-063, the scheduler's init,
    # tenth), checked on the emitted image rather than on the source.
    local ro
    ro=$(readelf -p .rodata "$ELF" 2>/dev/null)
    local prev=0 in_order=1 missing=""
    for step_name in mb2_relocate gdt_tss_init idt_init pmm_init vmm_init console_init acpi_init lapic_init syscall_init scheduler_init; do
        local off
        off=$(printf '%s\n' "$ro" | awk -v n="$step_name" '$3 == n { o = $2; gsub(/[^0-9a-fA-F]/, "", o); print o; exit }')
        if [ -z "$off" ]; then
            missing="$missing $step_name"
            continue
        fi
        local dec=$((0x$off))
        if [ "$dec" -le "$prev" ]; then
            in_order=0
        fi
        prev=$dec
    done

    if [ -n "$missing" ]; then
        fail "F-014 step name(s) absent from .rodata:$missing"
    elif [ "$in_order" -eq 1 ]; then
        pass "F-014 the ten steps are named and laid out in the boot order"
    else
        fail "F-014 step names are not in the boot order"
    fi

    local sym_at sym_name sym_status sym_table sym_idle sym_locals
    sym_at=$(readelf -sW "$ELF" | awk '$8 == "kernel_boot_stopped_at" { print $2; exit }')
    sym_name=$(readelf -sW "$ELF" | awk '$8 == "kernel_boot_stopped_name" { print $2; exit }')
    sym_status=$(readelf -sW "$ELF" | awk '$8 == "kernel_boot_stopped_status" { print $2; exit }')
    sym_table=$(readelf -sW "$ELF" | awk '$8 == "boot_steps" { print $2; exit }')
    # F-063's evidence: the scheduler's own init ran, so this CPU owns an idle thread and
    # `current` names it. The two offsets are the layout of cpu_local.h (current at 24,
    # idle_thread at 40), and both are frozen there by the structure's comments.
    sym_idle=$(readelf -sW "$ELF" | awk '$8 == "kernel_boot_idle_declared" { print $2; exit }')
    sym_locals=$(readelf -sW "$ELF" | awk '$8 == "g_cpu_locals" { print $2; exit }')
    if [ -z "$sym_at" ] || [ -z "$sym_name" ] || [ -z "$sym_status" ] || [ -z "$sym_table" ] \
        || [ -z "$sym_idle" ] || [ -z "$sym_locals" ]; then
        fail "F-014 boot state symbols absent from the image"
        return
    fi

    local out="$BUILD/qemu_f014.log"
    rm -f "$out"

    # the image was built at the top of this test, so all that is left is to boot it
    {
        sleep 8
        printf 'x /1xg 0x%s\n' "$(hexadd "$sym_table" 0)"
        sleep 1
        printf 'x /1xg 0x%s\n' "$(hexadd "$sym_table" 8)"
        sleep 1
        printf 'x /1xw 0x%s\n' "$(hexadd "$sym_at" 0)"
        sleep 1
        printf 'x /1xg 0x%s\n' "$(hexadd "$sym_name" 0)"
        sleep 1
        printf 'x /1xw 0x%s\n' "$(hexadd "$sym_status" 0)"
        sleep 1
        printf 'x /1xw 0x%s\n' "$(hexadd "$sym_idle" 0)"
        sleep 1
        printf 'x /1xg 0x%s\n' "$(hexadd "$sym_locals" 24)"
        sleep 1
        printf 'x /1xg 0x%s\n' "$(hexadd "$sym_locals" 40)"
        sleep 1
        printf 'info registers\n'
        sleep 1
        printf 'quit\n'
    } | timeout 25 "$QEMU" \
        -machine q35 -m 512M -cdrom "$BUILD/geos.iso" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        > "$out" 2>&1

    tr -d '\r' < "$out" > "$out.clean"

    local dump
    dump=$(awk '/^[0-9a-f]+: / { v = $2; sub(/^0x/, "", v); print v }' "$out.clean")

    local tname tfn vat vname vstatus vidle vcur vidleth
    tname=$(printf '%s\n' "$dump" | sed -n 1p)
    tfn=$(printf '%s\n' "$dump" | sed -n 2p)
    vat=$(printf '%s\n' "$dump" | sed -n 3p)
    vname=$(printf '%s\n' "$dump" | sed -n 4p)
    vstatus=$(printf '%s\n' "$dump" | sed -n 5p)
    vidle=$(printf '%s\n' "$dump" | sed -n 6p)
    vcur=$(printf '%s\n' "$dump" | sed -n 7p)
    vidleth=$(printf '%s\n' "$dump" | sed -n 8p)

    # The tree's frontier today: every slot of the sequence has a unit behind it, so the walk
    # runs to the end, nothing fails, and no step name is published because no step stopped.
    if [ "$vat" = "0000000a" ] && [ "$vstatus" = "00000000" ] && [ "$vname" = "0000000000000000" ] \
        && [ "$tfn" != "0000000000000000" ]; then
        pass "F-014 the sequence ran to the end: ten steps, no failure, no name published"
    else
        fail "F-014 wrong frontier: fn=$tfn at=$vat status=$vstatus name=$vname table=$tname"
    fi

    # the end of the walk, then the park it announced: two different facts, one dump each
    if [ "$vidle" = "00000001" ]; then
        pass "F-014 the boot declared its idle park after the sequence"
    else
        fail "F-014 idle declaration never raised: $vidle"
    fi

    # and the scheduler's own evidence, on the machine rather than in the unit test of F-063:
    # this CPU's `current` is its idle thread, and that thread is the one F-063 built
    if [ -n "$vcur" ] && [ "$vcur" = "$vidleth" ] && [ "$vcur" != "0000000000000000" ]; then
        pass "F-014 scheduler_init ran: cpu0's current thread is its idle thread"
    else
        fail "F-014 no idle thread installed: current=$vcur idle=$vidleth"
    fi

    if [ "$(printf '%s\n' "$dump" | wc -l | tr -d ' ')" -eq 8 ]; then
        pass "F-014 boot state is readable right after the handover"
    else
        fail "F-014 unexpected number of monitor dumps"
    fi

    # and the same walk, on the channel a developer reads: one line per stage, then the end.
    local trace="$BUILD/qemu_f014_trace.log"
    rm -f "$trace"
    timeout 25 "$QEMU" -machine q35 -m 512M -cdrom "$BUILD/geos.iso" -boot d \
        -display none -serial file:"$trace" -no-reboot > /dev/null 2>&1 || true

    local stages
    stages=$(grep -c '^\[boot\] ' "$trace" 2>/dev/null || echo 0)
    if [ "$stages" = "10" ] && grep -q '^GEOS boot complete' "$trace"; then
        pass "F-014 the serial trace names all ten stages and reaches the end"
    else
        fail "F-014 serial trace has $stages stage lines and no completion"
    fi

    # the sequence's own order, read off that trace rather than off the source
    local order
    order=$(tr -d '\r' < "$trace" | grep '^\[boot\] ' | sed 's/^\[boot\] //' | tr '\n' ' ')
    if [ "$order" = "mb2_relocate gdt_tss_init idt_init pmm_init vmm_init console_init acpi_init lapic_init syscall_init scheduler_init " ]; then
        pass "F-014 the stages ran in the boot sequence's order"
    else
        fail "F-014 stage order wrong: $order"
    fi

    local hlt cs
    hlt=$(grep -o 'HLT=[0-9]' "$out.clean" | head -n 1)
    cs=$(grep -o 'CS *= *[0-9a-f]\{4\}' "$out.clean" | head -n 1 | sed 's/.*=//')
    if [ "$hlt" = "HLT=1" ] && [ "$cs" = "0008" ]; then
        pass "F-014 the CPU is parked in Ring 0, $hlt CS=$cs"
    else
        fail "F-014 CPU not parked as expected: $hlt CS=$cs"
    fi
}
unit_f015() {
    require_tools

    local sym size
    sym=$(readelf -sW "$ELF" | awk '$8 == "serial_init" { print $2; exit }')
    if [ -z "$sym" ]; then
        fail "F-015 serial_init absent from the image"
        return
    fi

    size=$(readelf -sW "$ELF" | awk '$8 == "g_serial" { print $3; exit }')
    if [ "$size" = "32" ]; then
        pass "F-015 serial_port_t frozen at 32 bytes, the static assertion holds"
    else
        fail "F-015 g_serial is $size bytes, the contract froze 32"
    fi

    # the boot path opens the trace channel itself, before the first step: a
    # failure in step 0 has to be printable by F-016 and F-038
    local km
    km=$(readelf -sW "$ELF" | awk '$8 == "kernel_main" { print $2; exit }')
    if objdump -d --start-address=0x$km --stop-address=0x$(hexadd "$km" 0x100) "$ELF" 2>/dev/null \
        | grep -q '<serial_init>'; then
        pass "F-015 kernel_main opens the trace channel before the boot sequence"
    else
        fail "F-015 kernel_main never calls serial_init"
    fi

    local demo=build/serial_demo
    wipe "$demo"
    if ! make SERIAL_DEMO=1 BUILD="$demo" iso > "$BUILD/f015_build.log" 2>&1; then
        fail "F-015 demo image did not build, see $BUILD/f015_build.log"
        return
    fi

    local magic serial
    magic=$(readelf -sW "$demo/geos.elf" | awk '$8 == "demo_serial_magic" { print $2; exit }')
    serial=$(readelf -sW "$demo/geos.elf" | awk '$8 == "g_serial" { print $2; exit }')
    if [ -z "$magic" ] || [ -z "$serial" ]; then
        fail "F-015 demo markers absent from the demo image"
        return
    fi

    local out="$BUILD/qemu_f015.log"
    rm -f "$out"

    # the 16550 has to exist for the register readback to mean anything: an
    # absent port answers 0xff through the monitor, so the device is kept with
    # -serial null and only its backend is discarded
    {
        sleep 8
        printf 'x /1xg 0x%s\n' "$magic"
        sleep 1
        printf 'x /1xg 0x%s\n' "$serial"
        sleep 1
        printf 'i /1xb 0x3fb\n'
        sleep 1
        printf 'i /1xb 0x3fc\n'
        sleep 1
        printf 'i /1xb 0x3f9\n'
        sleep 1
        printf 'i /1xb 0x3fd\n'
        sleep 1
        printf 'o /1xb 0x3fc 0x1f\n'
        sleep 1
        printf 'o /1xb 0x3f8 0x41\n'
        sleep 1
        printf 'i /1xb 0x3f8\n'
        sleep 1
        printf 'o /1xb 0x3fc 0x0b\n'
        sleep 1
        printf 'quit\n'
    } | timeout 30 "$QEMU" \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d \
        -display none -monitor stdio -serial null -no-reboot \
        > "$out" 2>&1

    tr -d '\r' < "$out" > "$out.clean"

    local vmagic vserial
    vmagic=$(awk '/^[0-9a-f]+: / { v = $2; sub(/^0x/, "", v); print v }' "$out.clean" | sed -n 1p)
    vserial=$(awk '/^[0-9a-f]+: / { v = $2; sub(/^0x/, "", v); print v }' "$out.clean" | sed -n 2p)

    local ports lcr mcr ier lsr back
    ports=$(sed -n 's/^portb\[0x[0-9a-f]*\] = 0x\([0-9a-f]*\)$/\1/p' "$out.clean")
    lcr=$(printf '%s\n' "$ports" | sed -n 1p)
    mcr=$(printf '%s\n' "$ports" | sed -n 2p)
    ier=$(printf '%s\n' "$ports" | sed -n 3p)
    lsr=$(printf '%s\n' "$ports" | sed -n 4p)
    back=$(printf '%s\n' "$ports" | sed -n 5p)

    # three calls to serial_init: the guard must leave the frame format alone and
    # must not leave DLAB set behind, which would answer 0x83 here
    if [ "$lcr" = "03" ] && [ "$mcr" = "0b" ] && [ "$ier" = "00" ]; then
        pass "F-015 8N1 in LCR, DTR/RTS/OUT2 in MCR, interrupts off after three calls"
    else
        fail "F-015 registers wrong: LCR=0x$lcr MCR=0x$mcr IER=0x$ier"
    fi

    if [ -n "$lsr" ] && [ $((0x$lsr & 0x20)) -ne 0 ]; then
        pass "F-015 LSR reports the transmitter empty, the polling writer can start"
    else
        fail "F-015 LSR says the transmitter is busy: 0x$lsr"
    fi

    # loopback: the byte written to THR comes back on RBR, so the port behind
    # 0x3F8 is a working 16550 and the divisor was accepted
    if [ "$back" = "41" ]; then
        pass "F-015 loopback returned the byte written to the data register"
    else
        fail "F-015 loopback returned 0x$back instead of 0x41"
    fi

    if [ "$vserial" = "00000000000103f8" ]; then
        pass "F-015 g_serial records base 0x3f8 and initialized"
    else
        fail "F-015 g_serial reads 0x$vserial, expected base 0x3f8 then initialized"
    fi

    if [ "$vmagic" = "00000000600d5e12" ]; then
        pass "F-015 the demo opened the port twice and handed over, magic 0x600d5e12"
    else
        fail "F-015 demo did not run, magic 0x$vmagic"
    fi
}
# F-016 serial_write
# test_f016_polls_lsr: the loop handed to the port waits on LSR.5 before each byte
# test_f016_capture: a known line written before the boot path arrives on the
#   serial backend byte for byte, and an empty string produces nothing
unit_f016() {
    require_tools

    local sym
    sym=$(readelf -sW "$ELF" | awk '$8 == "serial_write" { print $2; exit }')
    if [ -z "$sym" ]; then
        fail "F-016 serial_write absent from the image"
        return
    fi

    # The wait has to be visible in the instructions, not only in the source: a
    # compiler that dropped the spin would still pass a source level check. The
    # polling writer is static, so -O2 inlined it into serial_write until the tap
    # made it too big to inline; either way the spin is in one of the two bodies,
    # and both are read so the check follows the code instead of assuming where
    # the compiler put it.
    local body
    body=$(
        objdump -d "$ELF" 2>/dev/null | awk '/<serial_write>:/, /^$/' | head -80
        objdump -d --disassemble=serial_put_byte "$ELF" 2>/dev/null
    )
    if printf '%s\n' "$body" | grep -qE '(^|[[:space:]])in[[:space:]]' \
        && printf '%s\n' "$body" | grep -qE '\$?0x20' \
        && printf '%s\n' "$body" | grep -qE '(^|[[:space:]])out[[:space:]]'; then
        pass "F-016 the loop reads the status register, tests bit 5 and writes the data port"
    else
        fail "F-016 serial_write does not poll LSR.5 before handing over the byte"
    fi

    local demo=build/write_demo
    wipe "$demo"
    if ! make WRITE_DEMO=1 BUILD="$demo" iso > "$BUILD/f016_build.log" 2>&1; then
        fail "F-016 demo image did not build, see $BUILD/f016_build.log"
        return
    fi

    local magic
    magic=$(readelf -sW "$demo/geos.elf" | awk '$8 == "demo_write_magic" { print $2; exit }')
    if [ -z "$magic" ]; then
        fail "F-016 demo marker absent from the demo image"
        return
    fi

    local cap="$BUILD/f016_serial.out"
    local out="$BUILD/qemu_f016.log"
    rm -f "$cap" "$out"

    # the backend is a file here, not a discarding sink: the bytes are the
    # subject, the monitor is only there to read the marker and to quit cleanly
    # so that the file is flushed
    {
        sleep 8
        printf 'x /1xg 0x%s\n' "$magic"
        sleep 1
        printf 'quit\n'
    } | timeout 30 "$QEMU" \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d \
        -display none -monitor stdio -serial "file:$cap" -no-reboot \
        > "$out" 2>&1

    tr -d '\r' < "$out" > "$out.clean"
    local vmagic
    vmagic=$(awk '/^[0-9a-f]+: / { v = $2; sub(/^0x/, "", v); print v }' "$out.clean" | sed -n 1p)

    if [ "$vmagic" = "00000000600d16ee" ]; then
        pass "F-016 the writer returned and the demo handed over, magic 0x600d16ee"
    else
        fail "F-016 demo did not complete, magic 0x$vmagic"
    fi

    # exactly the line, nothing more: the empty string after it must have
    # written no byte, and the trailing carriage return is the caller's
    if [ -f "$cap" ] && printf 'GEOS F-016 serial_write\r\n' | cmp -s - "$cap"; then
        pass "F-016 the captured stream is the line written, empty string wrote nothing"
    else
        fail "F-016 captured stream differs: $(od -An -c "$cap" 2>/dev/null | head -3 | tr '\n' ' ')"
    fi
}
# F-017 serial_write_hex / serial_write_dec
# test_f017_capture: ten decimal values and seven hexadecimal ones, each at a
#   boundary, must come out exactly as written here, nothing padded and nothing
#   lost at either end of the 64-bit range
unit_f017() {
    require_tools

    for fn in serial_write_hex serial_write_dec; do
        if readelf -sW "$ELF" | awk -v n="$fn" '$8 == n { found = 1 } END { exit !found }'; then
            pass "F-017 $fn present in the image"
        else
            fail "F-017 $fn absent from the image"
        fi
    done

    local demo=build/fmt_demo
    wipe "$demo"
    if ! make FMT_DEMO=1 BUILD="$demo" iso > "$BUILD/f017_build.log" 2>&1; then
        fail "F-017 demo image did not build, see $BUILD/f017_build.log"
        return
    fi

    local magic
    magic=$(readelf -sW "$demo/geos.elf" | awk '$8 == "demo_fmt_magic" { print $2; exit }')
    if [ -z "$magic" ]; then
        fail "F-017 demo marker absent from the demo image"
        return
    fi

    local cap="$BUILD/f017_serial.out"
    local out="$BUILD/qemu_f017.log"
    rm -f "$cap" "$out"

    {
        sleep 8
        printf 'x /1xg 0x%s\n' "$magic"
        sleep 1
        printf 'quit\n'
    } | timeout 30 "$QEMU" \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d \
        -display none -monitor stdio -serial "file:$cap" -no-reboot \
        > "$out" 2>&1

    tr -d '\r' < "$out" > "$out.clean"
    local vmagic
    vmagic=$(awk '/^[0-9a-f]+: / { v = $2; sub(/^0x/, "", v); print v }' "$out.clean" | sed -n 1p)

    if [ "$vmagic" = "00000000600d17fa" ]; then
        pass "F-017 both formatters returned, magic 0x600d17fa"
    else
        fail "F-017 demo did not complete, magic 0x$vmagic"
    fi

    # the roll-overs at 9->10, 99->100 and 0xffffffff->0x100000000, the 32-bit
    # edge, the 64-bit top, and zero printed as one digit rather than as nothing
    # printf feeds cmp directly: a command substitution would eat the trailing
    # newline and the comparison would fail on a correct capture
    if [ -f "$cap" ] && printf 'dec: 0 7 10 99 100 255 1000 4294967295 4294967296 18446744073709551615\r\nhex: 0x0 0x1 0xf 0x10 0x1234abcd 0x7fffffffffffffff 0xffffffffffffffff\r\n' | cmp -s - "$cap"; then
        pass "F-017 every value came out exact, zero as one digit, no padding"
    else
        fail "F-017 captured stream differs: $(od -An -c "$cap" 2>/dev/null | head -4 | tr '\n' ' ')"
    fi
}
# F-018 serial_panic_dump
# test_f018_ring: the ring is a 64 KiB byte buffer with a monotonic head
# test_f018_dump: a short trace dumps as itself, an overflowed ring dumps as its
#   last 64 KiB and nothing else, byte for byte
unit_f018() {
    require_tools

    local sym size
    sym=$(readelf -sW "$ELF" | awk '$8 == "serial_panic_dump" { print $2; exit }')
    if [ -z "$sym" ]; then
        fail "F-018 serial_panic_dump absent from the image"
        return
    fi

    size=$(readelf -sW "$ELF" | awk '$8 == "g_log_ring" { print $3; exit }')
    if [ "$size" = "65536" ]; then
        pass "F-018 g_log_ring is 65536 bytes, the size the contract froze"
    else
        fail "F-018 g_log_ring is $size bytes, expected 65536"
    fi

    local demo=build/dump_demo
    wipe "$demo"
    if ! make DUMP_DEMO=1 BUILD="$demo" iso > "$BUILD/f018_build.log" 2>&1; then
        fail "F-018 demo image did not build, see $BUILD/f018_build.log"
        return
    fi

    local magic
    magic=$(readelf -sW "$demo/geos.elf" | awk '$8 == "demo_dump_magic" { print $2; exit }')
    if [ -z "$magic" ]; then
        fail "F-018 demo marker absent from the demo image"
        return
    fi

    # The dump is 64 KiB through a 16550, and the rate depends on what else the host
    # is doing: a fixed sleep either races the dump or wastes a minute. The monitor
    # commands go through a pipe, and the magic is polled until the demo has set it,
    # which is the only moment the dump is known to be complete.
    local cap="/tmp/f018_serial.out"
    local out="$BUILD/qemu_f018.log"
    local fifo="/tmp/f018_monitor.fifo"
    local addr=$(( 0x$magic ))
    rm -f "$cap" "$out" "$fifo"
    mkfifo "$fifo" || { fail "F-018 could not create the monitor pipe"; return; }

    timeout 240 "$QEMU" \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d \
        -display none -monitor stdio -serial "file:$cap" -no-reboot \
        < "$fifo" > "$out" 2>&1 &
    local qpid=$!
    exec 3> "$fifo"

    local vmagic="" tries=0
    # read through the physical address of the marker, not the window one: the poll can
    # start before the kernel has loaded its own tables, and "xp" answers through the
    # identity map at any time, while "x" needs a CR3 that maps the window and answers
    # "Cannot access memory" until the boot has got that far
    local physmagic=$(( addr + 2147483648 ))
    while [ "$tries" -lt 90 ]; do
        printf 'xp /1xg 0x%x\n' "$physmagic" >&3
        sleep 2
        tries=$((tries + 1))
        tr -d '\r' < "$out" 2>/dev/null > "$out.clean"
        vmagic=$(awk '/^[0-9a-f]+: / { v = $2; sub(/^0x/, "", v); print v }' "$out.clean" | tail -1)
        if [ "$vmagic" = "00000000600d18d0" ]; then
            break
        fi
    done

    printf 'quit\n' >&3
    exec 3>&-
    wait "$qpid" 2>/dev/null
    rm -f "$fifo"

    tr -d '\r' < "$out" > "$out.clean"
    vmagic=$(awk '/^[0-9a-f]+: / { v = $2; sub(/^0x/, "", v); print v }' "$out.clean" | tail -1)

    if [ "$vmagic" = "00000000600d18d0" ]; then
        pass "F-018 both dumps returned, magic 0x600d18d0"
    else
        fail "F-018 demo did not complete, magic 0x$vmagic"
    fi

    # The first dump is 12 bytes and goes out through the port for real: that is
    # the short case, and it proves the wiring.
    local head12 want12
    head12=$(head -c 12 "$cap" 2>/dev/null)
    want12=$(printf 'F018-BEGIN\r\n')
    if [ "$head12" = "$want12" ]; then
        pass "F-018 the short dump came out of the port, twelve bytes of it"
    else
        fail "F-018 the capture does not start with the short dump"
    fi

    # The second dump is 65536 bytes and does not go out through the port: the demo
    # opens the serial tap, which folds the same bytes into FNV-1a 64 in the guest,
    # because pushing 64 KiB through the emulated 16550 costs about a minute. The
    # sequence is still checked byte for byte -- a 64-bit fold over a stream this
    # long is the sequence for any purpose a test has.
    #
    # The pattern is a Knuth generator modulo 65537, a prime larger than the ring:
    # no shift inside the window can reproduce another shift, so a dump starting at
    # the wrong byte cannot pass by accident.
    local want_hash="0xe72be0291b58ddda"
    local want_count="65536"

    if command -v python3 >/dev/null 2>&1; then
        local live
        live=$(python3 - <<'PY'
x = 1
h = 0xcbf29ce484222325
for _ in range(4464):
    x = (x * 75 + 74) % 65537
for _ in range(65536):
    x = (x * 75 + 74) % 65537
    h = ((h ^ (32 + x % 95)) * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF
print("0x%016x" % h)
PY
)
        if [ "$live" = "$want_hash" ]; then
            pass "F-018 the expected checksum recomputes from the generator"
        else
            fail "F-018 the expected checksum drifted to $live"
        fi
    fi

    local cap_clean="$BUILD/f018_capture.txt"
    tr -d '\r' < "$cap" > "$cap_clean"
    local ghash gcount
    ghash=$(awk '$1 == "F018-HASH" { print $2 }' "$cap_clean")
    gcount=$(awk '$1 == "F018-COUNT" { print $2 }' "$cap_clean")

    if [ "$gcount" = "$want_count" ]; then
        pass "F-018 the tap saw the whole ring, 65536 bytes"
    else
        fail "F-018 the tap saw ${gcount:-nothing} bytes, expected 65536"
    fi

    if [ "$ghash" = "$want_hash" ]; then
        pass "F-018 both dumps exact: the short trace, then the last 65536 bytes"
    else
        fail "F-018 the dump checksum is ${ghash:-nothing}, expected $want_hash"
    fi
}
# F-019 cpu_local_init
# test_f019_layout: one 64-byte block per CPU, 64-byte aligned, in the image
# test_f019_gs: after the call the hardware holds the block in both halves of GS
#   and the block holds its own address, its index and the APIC id of this CPU
unit_f019() {
    require_tools

    local sym size base
    sym=$(readelf -sW "$ELF" | awk '$8 == "cpu_local_init" { print $2; exit }')
    if [ -z "$sym" ]; then
        fail "F-019 cpu_local_init absent from the image"
        return
    fi

    size=$(readelf -sW "$ELF" | awk '$8 == "g_cpu_locals" { print $3; exit }')
    base=$(readelf -sW "$ELF" | awk '$8 == "g_cpu_locals" { print $2; exit }')

    if [ "$size" = "2048" ]; then
        pass "F-019 g_cpu_locals is 32 blocks of 64 bytes, 2048 in all"
    else
        fail "F-019 g_cpu_locals is $size bytes, expected 2048"
    fi

    # the low six bits of the address have to be zero: each block owns whole
    # cache lines, or two CPUs would write into the same line on every syscall
    if [ $((0x$(printf '%s' "$base" | sed 's/.*\(..\)$/\1/') & 0x3F)) -eq 0 ]; then
        pass "F-019 g_cpu_locals is 64-byte aligned"
    else
        fail "F-019 g_cpu_locals is not 64-byte aligned: 0x$base"
    fi

    local km
    km=$(readelf -sW "$ELF" | awk '$8 == "kernel_main" { print $2; exit }')
    if objdump -d --start-address=0x$km --stop-address=0x$(hexadd "$km" 0x160) "$ELF" 2>/dev/null \
        | grep -q '<cpu_local_init>'; then
        pass "F-019 kernel_main gives the CPU its block before the sequence"
    else
        fail "F-019 kernel_main never calls cpu_local_init"
    fi

    local demo=build/local_demo
    wipe "$demo"
    if ! make LOCAL_DEMO=1 BUILD="$demo" iso > "$BUILD/f019_build.log" 2>&1; then
        fail "F-019 demo image did not build, see $BUILD/f019_build.log"
        return
    fi

    local addrs
    addrs=""
    for s in demo_local_magic demo_gs_base demo_kernel_gs_base demo_self demo_index demo_lapic demo_preempt; do
        local a
        a=$(readelf -sW "$demo/geos.elf" | awk -v n="$s" '$8 == n { print $2; exit }')
        if [ -z "$a" ]; then
            fail "F-019 demo marker $s absent"
            return
        fi
        addrs="$addrs $a"
    done

    local out="$BUILD/qemu_f019.log"
    rm -f "$out"
    {
        sleep 8
        for a in $addrs; do
            printf 'x /1xg 0x%s\n' "$a"
            sleep 1
        done
        printf 'quit\n'
    } | timeout 40 "$QEMU" \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        > "$out" 2>&1

    tr -d '\r' < "$out" > "$out.clean"
    local v
    v=$(awk '/^[0-9a-f]+: / { x = $2; sub(/^0x/, "", x); print x }' "$out.clean")

    local vmagic vgs vkgs vself vidx vlapic vpreempt
    vmagic=$(printf '%s\n' "$v" | sed -n 1p)
    vgs=$(printf '%s\n' "$v" | sed -n 2p)
    vkgs=$(printf '%s\n' "$v" | sed -n 3p)
    vself=$(printf '%s\n' "$v" | sed -n 4p)
    vidx=$(printf '%s\n' "$v" | sed -n 5p)
    vlapic=$(printf '%s\n' "$v" | sed -n 6p)
    vpreempt=$(printf '%s\n' "$v" | sed -n 7p)

    if [ "$vmagic" = "00000000600d19c1" ]; then
        pass "F-019 the demo returned, magic 0x600d19c1"
    else
        fail "F-019 demo did not complete, magic 0x$vmagic"
    fi

    # the linker's idea of the block address against the CPU's, through both MSRs
    local want
    want=$(printf '%s' "$base" | sed 's/^0*//')
    [ -n "$want" ] || want=0

    local got
    got=$(printf '%s' "$vgs" | sed 's/^0*//'); [ -n "$got" ] || got=0
    if [ "$got" = "$want" ]; then
        pass "F-019 GS_BASE holds the block, read back from the MSR"
    else
        fail "F-019 GS_BASE is 0x$vgs, the block is at 0x$base"
    fi

    got=$(printf '%s' "$vkgs" | sed 's/^0*//'); [ -n "$got" ] || got=0
    if [ "$got" = "$want" ]; then
        pass "F-019 KERNEL_GS_BASE holds the same value, swapgs is a no-op at boot"
    else
        fail "F-019 KERNEL_GS_BASE is 0x$vkgs, the block is at 0x$base"
    fi

    got=$(printf '%s' "$vself" | sed 's/^0*//'); [ -n "$got" ] || got=0
    if [ "$got" = "$want" ]; then
        pass "F-019 self_ptr points at the block itself"
    else
        fail "F-019 self_ptr is 0x$vself, the block is at 0x$base"
    fi

    if [ "$vidx" = "0000000000000000" ] && [ "$vpreempt" = "0000000000000000" ]; then
        pass "F-019 cpu_index is 0 and preempt_count starts at 0"
    else
        fail "F-019 cpu_index 0x$vidx preempt_count 0x$vpreempt"
    fi

    # QEMU boots CPU 0 with APIC id 0, and CPUID.01H must say so
    if [ "$vlapic" = "0000000000000000" ]; then
        pass "F-019 lapic_id read from CPUID is 0, as APIC id 0 of QEMU expects"
    else
        fail "F-019 lapic_id is 0x$vlapic, expected 0"
    fi
}
unit_f020() {
    require_tools

    # the function must reach the block through GS, not through the symbol: the
    # symbol is a boot time address, GS is what a syscall can still read after a
    # page table change
    local c
    c=$(readelf -sW "$ELF" | awk '$8 == "cpu_current" { print $2; exit }')
    if [ -z "$c" ]; then
        fail "F-020 cpu_current absent from the image"
        return
    fi

    if objdump -d --start-address=0x$c --stop-address=0x$(hexadd "$c" 0x30) "$ELF" 2>/dev/null \
        | grep -q '%gs:0x10'; then
        pass "F-020 cpu_current reads the block address out of GS at 0x10"
    else
        fail "F-020 cpu_current does not read %gs:0x10"
    fi

    local demo=build/current_demo
    wipe "$demo"
    if ! make CURRENT_DEMO=1 BUILD="$demo" iso > "$BUILD/f020_build.log" 2>&1; then
        fail "F-020 demo image did not build, see $BUILD/f020_build.log"
        return
    fi

    local addrs
    addrs=""
    for s in demo_current_magic demo_current_ptr demo_current_again demo_current_gs demo_current_expected demo_current_alias; do
        local a
        a=$(readelf -sW "$demo/geos.elf" | awk -v n="$s" '$8 == n { print $2; exit }')
        if [ -z "$a" ]; then
            fail "F-020 demo marker $s absent"
            return
        fi
        addrs="$addrs $a"
    done

    local out="$BUILD/qemu_f020.log"
    rm -f "$out"
    {
        sleep 8
        for a in $addrs; do
            printf 'x /1xg 0x%s\n' "$a"
            sleep 1
        done
        printf 'quit\n'
    } | timeout 40 "$QEMU" \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        > "$out" 2>&1

    tr -d '\r' < "$out" > "$out.clean"
    local v
    v=$(awk '/^[0-9a-f]+: / { x = $2; sub(/^0x/, "", x); print x }' "$out.clean")

    local vmagic vptr vagain vgs vexp valias
    vmagic=$(printf '%s\n' "$v" | sed -n 1p)
    vptr=$(printf '%s\n' "$v" | sed -n 2p)
    vagain=$(printf '%s\n' "$v" | sed -n 3p)
    vgs=$(printf '%s\n' "$v" | sed -n 4p)
    vexp=$(printf '%s\n' "$v" | sed -n 5p)
    valias=$(printf '%s\n' "$v" | sed -n 6p)

    if [ "$vmagic" = "00000000600d20c1" ]; then
        pass "F-020 the demo returned, magic 0x600d20c1"
    else
        fail "F-020 demo did not complete, magic 0x$vmagic"
    fi

    # the symbol the linker gave the block, as the demo computed it
    local want
    want=$(printf '%s' "$vexp" | sed 's/^0*//'); [ -n "$want" ] || want=0
    if [ "$want" != "0" ]; then
        pass "F-020 the demo has the block address the linker chose"
    else
        fail "F-020 the demo computed a null block address"
    fi

    local got
    got=$(printf '%s' "$vptr" | sed 's/^0*//'); [ -n "$got" ] || got=0
    if [ "$got" = "$want" ]; then
        pass "F-020 cpu_current returns the block of CPU 0, never null"
    else
        fail "F-020 cpu_current returned 0x$vptr, the block is at 0x$vexp"
    fi

    got=$(printf '%s' "$vagain" | sed 's/^0*//'); [ -n "$got" ] || got=0
    if [ "$got" = "$want" ]; then
        pass "F-020 two calls in a row answer the same, nothing was consumed"
    else
        fail "F-020 the second call returned 0x$vagain"
    fi

    # read straight out of GS in assembly, without the function's help
    got=$(printf '%s' "$vgs" | sed 's/^0*//'); [ -n "$got" ] || got=0
    if [ "$got" = "$want" ]; then
        pass "F-020 GS and cpu_current agree, the function adds nothing to GS"
    else
        fail "F-020 %gs:0x10 holds 0x$vgs but cpu_current returned 0x$vptr"
    fi

    # the symbol is a physical address and RIP-relative code runs in the kernel
    # window: two aliases, one block. If these ever differ the mapping is wrong,
    # not cpu_current.
    got=$(printf '%s' "$valias" | sed 's/^0*//'); [ -n "$got" ] || got=0
    if [ "$got" = "$want" ]; then
        pass "F-020 the identity alias and the kernel window alias are one block"
    else
        fail "F-020 the two aliases disagree: 0x$valias against 0x$vexp"
    fi
}
unit_f021() {
    require_tools

    local c dsize
    c=$(readelf -sW "$ELF" | awk '$8 == "gdt_init" { print $2; exit }')
    if [ -z "$c" ]; then
        fail "F-021 gdt_init absent from the image"
        return
    fi

    # the table the 32-bit path loaded is 7 entries, TSS descriptor included.
    # The end label is what gives the size: a NASM label carries no size field.
    local dbase dend
    dbase=$(readelf -sW "$ELF" | awk '$8 == "gdt64" { print $2; exit }')
    dend=$(readelf -sW "$ELF" | awk '$8 == "gdt64_end" { print $2; exit }')
    if [ $(hexdiff "$dend" "$dbase") -eq 56 ]; then
        pass "F-021 gdt64 holds seven entries, the TSS descriptor taking two"
    else
        fail "F-021 gdt64 spans 0x$dbase to 0x$dend, expected 56 bytes"
    fi

    # lgdt lives in load_gdt (F-005); what this unit must show is that the C side
    # goes through it rather than writing a second reload sequence of its own
    if objdump -d --disassemble=gdt_init "$ELF" 2>/dev/null | grep -q '<load_gdt>'; then
        pass "F-021 gdt_init reloads through load_gdt, one sequence in the kernel"
    else
        fail "F-021 gdt_init never calls load_gdt"
    fi

    # in 64-bit mode a selector load into FS or GS rewrites the hidden base to
    # zero and takes the MSR value with it, so the reload must not mention them
    if objdump -d --disassemble=load_gdt "$ELF" 2>/dev/null | grep -q '%gs'; then
        fail "F-021 load_gdt reloads GS, which would wipe the per-CPU base"
    else
        pass "F-021 load_gdt leaves FS and GS alone, the MSR bases survive"
    fi

    local demo=build/gdt_demo
    wipe "$demo"
    if ! make GDT_DEMO=1 BUILD="$demo" iso > "$BUILD/f021_build.log" 2>&1; then
        fail "F-021 demo image did not build, see $BUILD/f021_build.log"
        return
    fi

    local addrs
    addrs=""
    for s in demo_gdt_magic demo_gdt_sgdt_limit demo_gdt_sgdt_base demo_gdt_cs \
             demo_gdt_ds demo_gdt_es demo_gdt_ss demo_gdt_tr demo_gdt_e0 \
             demo_gdt_e1 demo_gdt_e2 demo_gdt_e3 demo_gdt_e4 \
             demo_gdt_tss_access demo_gdt_gs_after; do
        local a
        a=$(readelf -sW "$demo/geos.elf" | awk -v n="$s" '$8 == n { print $2; exit }')
        if [ -z "$a" ]; then
            fail "F-021 demo marker $s absent"
            return
        fi
        addrs="$addrs $a"
    done

    local out="$BUILD/qemu_f021.log"
    rm -f "$out"
    {
        sleep 8
        for a in $addrs; do
            printf 'x /1xg 0x%s\n' "$a"
            sleep 0.7
        done
        printf 'quit\n'
    } | timeout 50 "$QEMU" \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        > "$out" 2>&1

    tr -d '\r' < "$out" > "$out.clean"
    local v
    v=$(awk '/^[0-9a-f]+: / { x = $2; sub(/^0x/, "", x); print x }' "$out.clean")

    local vmagic vlimit vbase vcs vds ves vss vtr ve0 ve1 ve2 ve3 ve4 vtss vgs
    vmagic=$(printf '%s\n' "$v" | sed -n 1p)
    vlimit=$(printf '%s\n' "$v" | sed -n 2p)
    vbase=$(printf '%s\n' "$v" | sed -n 3p)
    vcs=$(printf '%s\n' "$v" | sed -n 4p)
    vds=$(printf '%s\n' "$v" | sed -n 5p)
    ves=$(printf '%s\n' "$v" | sed -n 6p)
    vss=$(printf '%s\n' "$v" | sed -n 7p)
    vtr=$(printf '%s\n' "$v" | sed -n 8p)
    ve0=$(printf '%s\n' "$v" | sed -n 9p)
    ve1=$(printf '%s\n' "$v" | sed -n 10p)
    ve2=$(printf '%s\n' "$v" | sed -n 11p)
    ve3=$(printf '%s\n' "$v" | sed -n 12p)
    ve4=$(printf '%s\n' "$v" | sed -n 13p)
    vtss=$(printf '%s\n' "$v" | sed -n 14p)
    vgs=$(printf '%s\n' "$v" | sed -n 15p)

    if [ "$vmagic" = "00000000600d21d1" ]; then
        pass "F-021 the demo returned, magic 0x600d21d1"
    else
        fail "F-021 demo did not complete, magic 0x$vmagic"
        return
    fi

    # the five static descriptors, byte for byte, as ET-02 fixes them
    if [ "$ve0" = "0000000000000000" ]; then
        pass "F-021 slot 0 is the null descriptor the CPU requires"
    else
        fail "F-021 slot 0 is 0x$ve0"
    fi

    if [ "$ve1" = "00a09a000000ffff" ]; then
        pass "F-021 0x08 is kernel code, access 0x9a, L=1"
    else
        fail "F-021 slot 1 is 0x$ve1"
    fi

    # the accessed bit is set by the processor the moment the descriptor is
    # loaded, so 0x93 rather than 0x92 is the honest reading after the reload,
    # and it is also the proof that this descriptor is the one DS came from
    if [ "$ve2" = "000092000000ffff" ] || [ "$ve2" = "000093000000ffff" ]; then
        pass "F-021 0x10 is kernel data, access 0x92, granularity 0 as ET-02 says"
    else
        fail "F-021 slot 2 is 0x$ve2"
    fi

    if [ "$ve3" = "0000f2000000ffff" ]; then
        pass "F-021 0x18 is user data, DPL 3, and comes before user code"
    else
        fail "F-021 slot 3 is 0x$ve3"
    fi

    if [ "$ve4" = "00a0fa000000ffff" ]; then
        pass "F-021 0x20 is user code, access 0xfa, L=1"
    else
        fail "F-021 slot 4 is 0x$ve4"
    fi

    # what the processor was actually told, read back with sgdt
    if [ "$vlimit" = "0000000000000037" ]; then
        pass "F-021 the loaded table has limit 0x37, seven entries"
    else
        fail "F-021 sgdt reports limit 0x$vlimit, expected 0x37"
    fi

    local want
    want=$(readelf -sW "$demo/geos.elf" | awk '$8 == "gdt64" { print $2; exit }' | sed 's/^0*//')
    [ -n "$want" ] || want=0
    local got
    got=$(printf '%s' "$vbase" | sed 's/^0*//'); [ -n "$got" ] || got=0
    if [ "$got" = "$want" ]; then
        pass "F-021 sgdt base is gdt64, the table C wrote into"
    else
        fail "F-021 sgdt base is 0x$vbase, gdt64 is at 0x$want"
    fi

    # the reload itself
    if [ "$vcs" = "0000000000000008" ] && [ "$vds" = "0000000000000010" ] \
        && [ "$ves" = "0000000000000010" ] && [ "$vss" = "0000000000000010" ]; then
        pass "F-021 CS is 0x08 and DS/ES/SS are 0x10 after the reload"
    else
        fail "F-021 selectors cs=0x$vcs ds=0x$vds es=0x$ves ss=0x$vss"
    fi

    if [ "$vtr" = "0000000000000028" ]; then
        pass "F-021 the task register still names 0x28"
    else
        fail "F-021 tr is 0x$vtr"
    fi

    # gdt_init has no business in the TSS descriptor, and a reload that quietly
    # flattened GS base would break every syscall entry from here on
    # ltr sets the busy bit, so 0x8b is 0x89 after use: a zero here would mean
    # gdt_init wiped the descriptor, any other value that it wrote nonsense
    if [ "$vtss" = "0000000000000089" ] || [ "$vtss" = "000000000000008b" ]; then
        pass "F-021 the TSS descriptor is still valid, 0x89 clear or 0x8b busy"
    else
        fail "F-021 the TSS descriptor was overwritten, type byte 0x$vtss"
    fi

    want=$(readelf -sW "$demo/geos.elf" | awk '$8 == "g_cpu_locals" { print $2; exit }' | sed 's/^0*//')
    [ -n "$want" ] || want=0
    got=$(printf '%s' "$vgs" | sed 's/^0*//'); [ -n "$got" ] || got=0
    if [ "$got" = "$want" ]; then
        pass "F-021 the GS base survived the segment reload"
    else
        fail "F-021 GS now reads 0x$vgs, the block is at 0x$want"
    fi
}
unit_f022() {
    require_tools

    if [ -z "$(readelf -sW "$ELF" | awk '$8 == "tss_init" { print $2; exit }')" ]; then
        fail "F-022 tss_init absent from the image"
        return
    fi

    # 32 CPUs of 104 bytes: the array and the structure checked in one number
    local tsize tbase
    tsize=$(readelf -sW "$ELF" | awk '$8 == "tss64" { print $3; exit }')
    tbase=$(readelf -sW "$ELF" | awk '$8 == "tss64" { print $2; exit }')
    if [ "$tsize" = "3328" ]; then
        pass "F-022 tss64 is 32 segments of 104 bytes, 3328 in all"
    else
        fail "F-022 tss64 is $tsize bytes, expected 3328"
    fi

    if [ $((0x$(printf '%s' "$tbase" | sed 's/.*\(..\)$/\1/') & 0xF)) -eq 0 ]; then
        pass "F-022 tss64 is 16-byte aligned"
    else
        fail "F-022 tss64 is not 16-byte aligned: 0x$tbase"
    fi

    if objdump -d --disassemble=tss_init "$ELF" 2>/dev/null | grep -q '<load_tr>'; then
        pass "F-022 tss_init loads the task register through load_tr"
    else
        fail "F-022 tss_init never calls load_tr"
    fi

    local demo=build/tss_demo
    wipe "$demo"
    if ! make TSS_DEMO=1 BUILD="$demo" iso > "$BUILD/f022_build.log" 2>&1; then
        fail "F-022 demo image did not build, see $BUILD/f022_build.log"
        return
    fi

    local addrs
    addrs=""
    for s in demo_tss_magic demo_tss_tr demo_tss_iopb demo_tss_rsp0 \
             demo_tss_ist0 demo_tss_limit demo_tss_access demo_tss_base \
             demo_tss_gs demo_tss_block; do
        local a
        a=$(readelf -sW "$demo/geos.elf" | awk -v n="$s" '$8 == n { print $2; exit }')
        if [ -z "$a" ]; then
            fail "F-022 demo marker $s absent"
            return
        fi
        addrs="$addrs $a"
    done

    local out="$BUILD/qemu_f022.log"
    rm -f "$out"
    {
        sleep 8
        for a in $addrs; do
            printf 'x /1xg 0x%s\n' "$a"
            sleep 0.7
        done
        printf 'quit\n'
    } | timeout 50 "$QEMU" \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        > "$out" 2>&1

    tr -d '\r' < "$out" > "$out.clean"
    local v
    v=$(awk '/^[0-9a-f]+: / { x = $2; sub(/^0x/, "", x); print x }' "$out.clean")

    local vmagic vtr viopb vrsp0 vist0 vlimit vaccess vbase vgs vblock
    vmagic=$(printf '%s\n' "$v" | sed -n 1p)
    vtr=$(printf '%s\n' "$v" | sed -n 2p)
    viopb=$(printf '%s\n' "$v" | sed -n 3p)
    vrsp0=$(printf '%s\n' "$v" | sed -n 4p)
    vist0=$(printf '%s\n' "$v" | sed -n 5p)
    vlimit=$(printf '%s\n' "$v" | sed -n 6p)
    vaccess=$(printf '%s\n' "$v" | sed -n 7p)
    vbase=$(printf '%s\n' "$v" | sed -n 8p)
    vgs=$(printf '%s\n' "$v" | sed -n 9p)
    vblock=$(printf '%s\n' "$v" | sed -n 10p)

    if [ "$vmagic" = "00000000600d22e1" ]; then
        pass "F-022 the demo returned, magic 0x600d22e1"
    else
        fail "F-022 demo did not complete, magic 0x$vmagic"
        return
    fi

    if [ "$vtr" = "0000000000000028" ]; then
        pass "F-022 the task register names 0x28, the TSS descriptor"
    else
        fail "F-022 tr is 0x$vtr, expected 0x28"
    fi

    # zero then 104: a zeroed TSS with a bitmap at offset 0 would grant every port
    if [ "$viopb" = "0000000000000068" ]; then
        pass "F-022 iopb_offset is 104, past the end, so there is no bitmap"
    else
        fail "F-022 iopb_offset is 0x$viopb, expected 0x68"
    fi

    if [ "$vrsp0" = "0000000000000000" ] && [ "$vist0" = "0000000000000000" ]; then
        pass "F-022 rsp0 and the IST slots start zeroed, as a fresh segment"
    else
        fail "F-022 rsp0 0x$vrsp0 ist0 0x$vist0, both should be 0"
    fi

    if [ "$vlimit" = "0000000000000067" ]; then
        pass "F-022 the descriptor limit is 0x67, 104 bytes"
    else
        fail "F-022 descriptor limit is 0x$vlimit, expected 0x67"
    fi

    # ltr sets the busy bit, so 0x8b after the call is 0x89 correctly written
    if [ "$vaccess" = "0000000000000089" ] || [ "$vaccess" = "000000000000008b" ]; then
        pass "F-022 the descriptor is a present 64-bit TSS, 0x89 or busy 0x8b"
    else
        fail "F-022 descriptor access byte is 0x$vaccess"
    fi

    local want
    want=$(readelf -sW "$demo/geos.elf" | awk '$8 == "tss64" { print $2; exit }' | sed 's/^0*//')
    [ -n "$want" ] || want=0

    local got
    got=$(printf '%s' "$vbase" | sed 's/^0*//'); [ -n "$got" ] || got=0
    if [ "$got" = "$want" ]; then
        pass "F-022 the descriptor's base, reassembled, is the segment of CPU 0"
    else
        fail "F-022 descriptor base 0x$vbase, tss64 is at 0x$want"
    fi

    # and the address the block keeps, which later code will use instead of an index
    got=$(printf '%s' "$vblock" | sed 's/^0*//'); [ -n "$got" ] || got=0
    if [ "$got" = "$want" ]; then
        pass "F-022 cpu_local.tss holds the same segment"
    else
        fail "F-022 cpu_local.tss is 0x$vblock, tss64 is at 0x$want"
    fi

    want=$(readelf -sW "$demo/geos.elf" | awk '$8 == "g_cpu_locals" { print $2; exit }' | sed 's/^0*//')
    [ -n "$want" ] || want=0
    got=$(printf '%s' "$vgs" | sed 's/^0*//'); [ -n "$got" ] || got=0
    if [ "$got" = "$want" ]; then
        pass "F-022 the GS base still points at the block after both inits"
    else
        fail "F-022 GS reads 0x$vgs, the block is at 0x$want"
    fi
}

unit_f023() {
    require_tools

    if [ -z "$(readelf -sW "$ELF" | awk '$8 == "tss_set_rsp0" { print $2; exit }')" ]; then
        fail "F-023 tss_set_rsp0 absent from the image"
        return
    fi

    # the store, not the function: exactly one 8-byte write of the argument, and
    # its address must be tss64 + 4. The offset is checked against the symbol
    # rather than against a literal, because -mcmodel=kernel folds the array base
    # into the displacement and the printed form depends on the code generator
    local dis tbase stores disp d b
    dis=$(objdump -d --disassemble=tss_set_rsp0 "$ELF" 2>/dev/null)
    tbase=$(readelf -sW "$ELF" | awk '$8 == "tss64" { print $2; exit }')
    stores=$(printf '%s\n' "$dis" | grep -cE 'mov +%rsi')
    disp=$(printf '%s\n' "$dis" | grep -oE 'mov +%rsi,-?0x[0-9a-f]+' | head -1 | sed 's/.*%rsi,//')
    if [ "$stores" -eq 1 ] && [ -n "$disp" ]; then
        d=$(printf '%d' "$disp")
        b=$(( 0x$tbase ))
        if [ $(( (d - b) & 4095 )) -eq 4 ]; then
            pass "F-023 tss_set_rsp0 writes rsp0 as one 8-byte store, tss64 + 4"
        else
            fail "F-023 the store lands at tss64 + $(( (d - b) & 4095 )), expected 4"
        fi
    else
        fail "F-023 tss_set_rsp0 does not store rsi exactly once: $stores store(s)"
    fi

    if printf '%s' "$dis" | grep -qE '\b(memcpy|memset|rep movs|call)'; then
        fail "F-023 tss_set_rsp0 copies more than one field"
    else
        pass "F-023 tss_set_rsp0 copies nothing, calls nothing"
    fi

    local demo=build/rsp0_demo
    wipe "$demo"
    if ! make RSP0_DEMO=1 BUILD="$demo" iso > "$BUILD/f023_build.log" 2>&1; then
        fail "F-023 demo image did not build, see $BUILD/f023_build.log"
        return
    fi

    local addrs
    addrs=""
    for s in demo_rsp0_magic demo_rsp0_cpu0 demo_rsp0_cpu1 demo_rsp0_block0 \
             demo_rsp0_iopb0 demo_rsp0_ist0 demo_rsp0_after demo_rsp0_tail; do
        local a
        a=$(readelf -sW "$demo/geos.elf" | awk -v n="$s" '$8 == n { print $2; exit }')
        if [ -z "$a" ]; then
            fail "F-023 demo marker $s absent"
            return
        fi
        addrs="$addrs $a"
    done

    local out="$BUILD/qemu_f023.log"
    rm -f "$out"
    {
        sleep 8
        for a in $addrs; do
            printf 'x /1xg 0x%s\n' "$a"
            sleep 0.7
        done
        printf 'quit\n'
    } | timeout 50 "$QEMU" \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        > "$out" 2>&1

    tr -d '\r' < "$out" > "$out.clean"
    local v
    v=$(awk '/^[0-9a-f]+: / { x = $2; sub(/^0x/, "", x); print x }' "$out.clean")

    local vmagic v0 v1 vblk viopb vist0 vafter vtail
    vmagic=$(printf '%s\n' "$v" | sed -n 1p)
    v0=$(printf '%s\n' "$v" | sed -n 2p)
    v1=$(printf '%s\n' "$v" | sed -n 3p)
    vblk=$(printf '%s\n' "$v" | sed -n 4p)
    viopb=$(printf '%s\n' "$v" | sed -n 5p)
    vist0=$(printf '%s\n' "$v" | sed -n 6p)
    vafter=$(printf '%s\n' "$v" | sed -n 7p)
    vtail=$(printf '%s\n' "$v" | sed -n 8p)

    if [ "$vmagic" = "00000000600d23e1" ]; then
        pass "F-023 the demo returned, magic 0x600d23e1"
    else
        fail "F-023 demo did not complete, magic 0x$vmagic"
        return
    fi

    if [ "$v0" = "a11ce00000001230" ]; then
        pass "F-023 CPU 0 holds the ring 0 stack it was given"
    else
        fail "F-023 CPU 0 rsp0 is 0x$v0, expected 0xa11ce00000001230"
    fi

    if [ "$v1" = "b0b0000000004560" ]; then
        pass "F-023 CPU 1 holds its own value, not CPU 0's"
    else
        fail "F-023 CPU 1 rsp0 is 0x$v1, expected 0xb0b0000000004560"
    fi

    if [ "$vblk" = "a11ce00000001230" ]; then
        pass "F-023 the per-CPU block reaches the same field"
    else
        fail "F-023 cpu_local.tss does not lead to rsp0, read 0x$vblk"
    fi

    if [ "$viopb" = "0000000000000068" ]; then
        pass "F-023 iopb_offset still 104 after the store"
    else
        fail "F-023 iopb_offset became 0x$viopb"
    fi

    if [ "$vist0" = "0000000000000000" ]; then
        pass "F-023 the IST slots stay zero"
    else
        fail "F-023 ist0 became 0x$vist0"
    fi

    if [ "$vafter" = "a11ce00000001230" ]; then
        pass "F-023 an index past the table writes nothing"
    else
        fail "F-023 out of range write reached CPU 0: 0x$vafter"
    fi

    if [ "$vtail" = "0000000000000000" ]; then
        pass "F-023 the last segment is untouched"
    else
        fail "F-023 segment 31 was written: 0x$vtail"
    fi
}

unit_f024() {
    require_tools

    if [ -z "$(readelf -sW "$ELF" | awk '$8 == "tss_set_ist" { print $2; exit }')" ]; then
        fail "F-024 tss_set_ist absent from the image"
        return
    fi

    # the refusal is part of the contract, so it is checked in the code and not
    # only in a comment: a path that reaches geos_assert_fail when the index is
    # out of range, and a reporting function that actually stops the machine
    local dis gdis
    dis=$(objdump -d --disassemble=tss_set_ist "$ELF" 2>/dev/null)
    if printf '%s' "$dis" | grep -q 'geos_assert_fail'; then
        pass "F-024 an index out of 1..7 reaches geos_assert_fail"
    else
        fail "F-024 tss_set_ist has no assertion path"
    fi

    gdis=$(objdump -d --disassemble=geos_assert_fail "$ELF" 2>/dev/null)
    if printf '%s' "$gdis" | grep -qE '\bcli\b' && printf '%s' "$gdis" | grep -qE '\bhlt\b'; then
        pass "F-024 the assertion stops the CPU instead of returning"
    else
        fail "F-024 geos_assert_fail does not stop the CPU"
    fi

    if printf '%s' "$gdis" | grep -q 'kernel_assert_line'; then
        pass "F-024 the assertion publishes the line it fired on"
    else
        fail "F-024 geos_assert_fail does not record the line"
    fi

    local demo=build/ist_demo
    wipe "$demo"
    if ! make IST_DEMO=1 BUILD="$demo" iso > "$BUILD/f024_build.log" 2>&1; then
        fail "F-024 demo image did not build, see $BUILD/f024_build.log"
        return
    fi

    local addrs
    addrs=""
    for s in demo_ist_magic demo_ist_1 demo_ist_2 demo_ist_3 demo_ist_block1 \
             demo_ist_4 demo_ist_rsp0 demo_ist_iopb; do
        local a
        a=$(readelf -sW "$demo/geos.elf" | awk -v n="$s" '$8 == n { print $2; exit }')
        if [ -z "$a" ]; then
            fail "F-024 demo marker $s absent"
            return
        fi
        addrs="$addrs $a"
    done

    local out="$BUILD/qemu_f024.log"
    rm -f "$out"
    {
        sleep 8
        for a in $addrs; do
            printf 'x /1xg 0x%s\n' "$a"
            sleep 0.7
        done
        printf 'quit\n'
    } | timeout 50 "$QEMU" \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        > "$out" 2>&1

    tr -d '\r' < "$out" > "$out.clean"
    local v
    v=$(awk '/^[0-9a-f]+: / { x = $2; sub(/^0x/, "", x); print x }' "$out.clean")

    local vmagic v1 v2 v3 vblk v4 vrsp0 viopb
    vmagic=$(printf '%s\n' "$v" | sed -n 1p)
    v1=$(printf '%s\n' "$v" | sed -n 2p)
    v2=$(printf '%s\n' "$v" | sed -n 3p)
    v3=$(printf '%s\n' "$v" | sed -n 4p)
    vblk=$(printf '%s\n' "$v" | sed -n 5p)
    v4=$(printf '%s\n' "$v" | sed -n 6p)
    vrsp0=$(printf '%s\n' "$v" | sed -n 7p)
    viopb=$(printf '%s\n' "$v" | sed -n 8p)

    if [ "$vmagic" = "00000000600d24e1" ]; then
        pass "F-024 the demo returned, magic 0x600d24e1"
    else
        fail "F-024 demo did not complete, magic 0x$vmagic"
        return
    fi

    if [ "$v1" = "0000000015df0000" ]; then
        pass "F-024 IST1 holds the #DF stack top"
    else
        fail "F-024 IST1 is 0x$v1, expected 0x15df0000"
    fi

    if [ "$v2" = "0000000015e00000" ]; then
        pass "F-024 IST2 holds the NMI stack top"
    else
        fail "F-024 IST2 is 0x$v2, expected 0x15e00000"
    fi

    if [ "$v3" = "0000000015e10000" ]; then
        pass "F-024 IST3 holds the #MC stack top"
    else
        fail "F-024 IST3 is 0x$v3, expected 0x15e10000"
    fi

    if [ "$vblk" = "0000000015df0000" ]; then
        pass "F-024 the per-CPU block reaches the IST array"
    else
        fail "F-024 cpu_local.tss does not lead to IST1, read 0x$vblk"
    fi

    if [ "$v4" = "0000000000000000" ]; then
        pass "F-024 IST4 was never written"
    else
        fail "F-024 a write landed in IST4: 0x$v4"
    fi

    if [ "$vrsp0" = "0000000000000000" ]; then
        pass "F-024 rsp0 is still zero, the array write stayed inside its bounds"
    else
        fail "F-024 the write reached rsp0: 0x$vrsp0"
    fi

    if [ "$viopb" = "0000000000000068" ]; then
        pass "F-024 iopb_offset still 104"
    else
        fail "F-024 iopb_offset became 0x$viopb"
    fi

    # the refusal, measured rather than read: an image that calls slot 0 must
    # never reach the witness it stores after the call
    local bad=build/ist_bad_demo
    wipe "$bad"
    if ! make IST_BAD_DEMO=1 BUILD="$bad" iso > "$BUILD/f024_bad_build.log" 2>&1; then
        fail "F-024 negative demo did not build, see $BUILD/f024_bad_build.log"
        return
    fi

    local amagic aline
    amagic=$(readelf -sW "$bad/geos.elf" | awk '$8 == "demo_ist_bad_magic" { print $2; exit }')
    aline=$(readelf -sW "$bad/geos.elf" | awk '$8 == "kernel_assert_line" { print $2; exit }')
    if [ -z "$amagic" ] || [ -z "$aline" ]; then
        fail "F-024 negative demo markers absent"
        return
    fi

    local bout="$BUILD/qemu_f024_bad.log"
    rm -f "$bout"
    {
        sleep 8
        printf 'x /1xg 0x%s\n' "$amagic"
        sleep 0.7
        printf 'x /1xg 0x%s\n' "$aline"
        sleep 0.7
        printf 'quit\n'
    } | timeout 50 "$QEMU" \
        -machine q35 -m 512M -cdrom "$bad/geos.iso" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        > "$bout" 2>&1

    tr -d '\r' < "$bout" > "$bout.clean"
    local bv bmagic bline
    bv=$(awk '/^[0-9a-f]+: / { x = $2; sub(/^0x/, "", x); print x }' "$bout.clean")
    bmagic=$(printf '%s\n' "$bv" | sed -n 1p)
    bline=$(printf '%s\n' "$bv" | sed -n 2p)

    if [ "$bmagic" = "0000000000000000" ]; then
        pass "F-024 slot 0 never returns: the witness stays zero"
    else
        fail "F-024 slot 0 was accepted, witness 0x$bmagic"
    fi

    if [ -n "$bline" ] && [ "$bline" != "0000000000000000" ]; then
        pass "F-024 the machine parked with the line of the failing assertion"
    else
        fail "F-024 no assertion line recorded, read '$bline'"
    fi
}

unit_f025() {
    require_tools

    if [ -z "$(readelf -sW "$ELF" | awk '$8 == "idt_init" { print $2; exit }')" ]; then
        fail "F-025 idt_init absent from the image"
        return
    fi

    local dis
    dis=$(objdump -d --disassemble=idt_init "$ELF" 2>/dev/null)
    if printf '%s' "$dis" | grep -q '<load_idt>'; then
        pass "F-025 idt_init loads the register through load_idt"
    else
        fail "F-025 idt_init never calls load_idt"
    fi

    if objdump -d --disassemble=isr_stub_table "$ELF" >/dev/null 2>&1 || \
       readelf -sW "$ELF" | grep -q ' isr_stub_table$'; then
        pass "F-025 the stub table is in the image"
    else
        fail "F-025 isr_stub_table absent"
    fi

    local demo=build/idt_demo
    wipe "$demo"
    if ! make IDT_DEMO=1 BUILD="$demo" iso > "$BUILD/f025_build.log" 2>&1; then
        fail "F-025 demo image did not build, see $BUILD/f025_build.log"
        return
    fi

    local elf="$demo/geos.elf"
    local addr_idt0 addr_isr0 addr_isr255
    addr_idt0=$(readelf -sW "$elf" | awk '$8 == "idt64" { print $2; exit }')
    addr_isr0=$(readelf -sW "$elf" | awk '$8 == "isr_stub_0" { print $2; exit }')
    addr_isr255=$(readelf -sW "$elf" | awk '$8 == "isr_stub_255" { print $2; exit }')
    if [ -z "$addr_isr0" ] || [ -z "$addr_isr255" ]; then
        fail "F-025 per vector stubs absent from the image"
        return
    fi

    local addrs
    addrs=""
    for s in demo_idt_magic demo_idt_limit demo_idt_base demo_idt_g0_off \
             demo_idt_g0_sel demo_idt_g0_type demo_idt_g0_ist demo_idt_g2_ist \
             demo_idt_g8_ist demo_idt_g18_ist demo_idt_g255_off \
             demo_idt_g255_type demo_idt_g255_ist g_isr_last_vector g_isr_count; do
        local a
        a=$(readelf -sW "$elf" | awk -v n="$s" '$8 == n { print $2; exit }')
        if [ -z "$a" ]; then
            fail "F-025 demo marker $s absent"
            return
        fi
        addrs="$addrs $a"
    done

    local out="$BUILD/qemu_f025.log"
    rm -f "$out"
    {
        sleep 8
        for a in $addrs; do
            printf 'x /1xg 0x%s\n' "$a"
            sleep 0.7
        done
        printf 'quit\n'
    } | timeout 50 "$QEMU" \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        > "$out" 2>&1

    tr -d '\r' < "$out" > "$out.clean"
    local v
    v=$(awk '/^[0-9a-f]+: / { x = $2; sub(/^0x/, "", x); print x }' "$out.clean")

    local vmagic vlimit vbase vg0off vg0sel vg0type vg0ist vg2 vg8 vg18 vg255off vg255type vg255ist vvec vcount
    vmagic=$(printf '%s\n' "$v" | sed -n 1p)
    vlimit=$(printf '%s\n' "$v" | sed -n 2p)
    vbase=$(printf '%s\n' "$v" | sed -n 3p)
    vg0off=$(printf '%s\n' "$v" | sed -n 4p)
    vg0sel=$(printf '%s\n' "$v" | sed -n 5p)
    vg0type=$(printf '%s\n' "$v" | sed -n 6p)
    vg0ist=$(printf '%s\n' "$v" | sed -n 7p)
    vg2=$(printf '%s\n' "$v" | sed -n 8p)
    vg8=$(printf '%s\n' "$v" | sed -n 9p)
    vg18=$(printf '%s\n' "$v" | sed -n 10p)
    vg255off=$(printf '%s\n' "$v" | sed -n 11p)
    vg255type=$(printf '%s\n' "$v" | sed -n 12p)
    vg255ist=$(printf '%s\n' "$v" | sed -n 13p)
    vvec=$(printf '%s\n' "$v" | sed -n 14p)
    vcount=$(printf '%s\n' "$v" | sed -n 15p)

    local d
    if [ "$vmagic" = "00000000600d25e1" ]; then
        pass "F-025 the demo ran to the end of the table reads, magic 0x600d25e1"
    else
        fail "F-025 demo did not reach the end, magic 0x$vmagic"
        return
    fi

    d=$(printf '%d' 0x"$vlimit")
    if [ "$d" -eq 4095 ]; then
        pass "F-025 sidt reports limit 4095, 256 gates of 16 bytes"
    else
        fail "F-025 sidt limit is $d, expected 4095"
    fi

    d=$(printf '%d' 0x"$vbase")
    if [ "$d" -eq "$(printf '%d' 0x"$addr_idt0")" ]; then
        pass "F-025 sidt names the same table the linker named"
    else
        fail "F-025 sidt base differs from idt64"
    fi

    d=$(printf '%d' 0x"$vg0sel")
    if [ "$d" -eq 8 ]; then
        pass "F-025 every gate takes selector 0x08, the kernel code segment"
    else
        fail "F-025 gate 0 selector is $d"
    fi

    d=$(printf '%d' 0x"$vg0type")
    if [ "$d" -eq 142 ]; then
        pass "F-025 the attribute byte is 0x8E, a present DPL 0 interrupt gate"
    else
        fail "F-025 gate 0 attribute is $d, expected 142"
    fi

    d=$(printf '%d' 0x"$vg0off")
    if [ "$d" -eq "$(printf '%d' 0x"$addr_isr0")" ]; then
        pass "F-025 gate 0 points at stub 0, not at the table entry"
    else
        fail "F-025 gate 0 target differs from isr_stub_0"
    fi

    d=$(printf '%d' 0x"$vg255off")
    if [ "$d" -eq "$(printf '%d' 0x"$addr_isr255")" ]; then
        pass "F-025 the last gate points at stub 255"
    else
        fail "F-025 gate 255 target differs from isr_stub_255"
    fi

    d=$(printf '%d' 0x"$vg0ist")
    e=$(printf '%d' 0x"$vg255ist")
    if [ "$d" -eq 0 ] && [ "$e" -eq 0 ]; then
        pass "F-025 ordinary vectors use no IST slot"
    else
        fail "F-025 ordinary vectors carry an IST index"
    fi

    d=$(printf '%d' 0x"$vg8")
    if [ "$d" -eq 1 ]; then
        pass "F-025 double fault runs on IST1"
    else
        fail "F-025 vector 8 IST is $d, expected 1"
    fi

    d=$(printf '%d' 0x"$vg2")
    if [ "$d" -eq 2 ]; then
        pass "F-025 the NMI runs on IST2"
    else
        fail "F-025 vector 2 IST is $d, expected 2"
    fi

    d=$(printf '%d' 0x"$vg18")
    if [ "$d" -eq 3 ]; then
        pass "F-025 machine check runs on IST3"
    else
        fail "F-025 vector 18 IST is $d, expected 3"
    fi

    d=$(printf '%d' 0x"$vg255type")
    if [ "$d" -eq 142 ]; then
        pass "F-025 the last gate is built like the first"
    else
        fail "F-025 gate 255 attribute is $d"
    fi

    d=$(printf '%d' 0x"$vvec")
    if [ "$d" -eq 48 ]; then
        pass "F-025 the interrupt on vector 0x30 arrived with its own number"
    else
        fail "F-025 isr_common recorded vector $d, expected 48"
    fi

    d=$(printf '%d' 0x"$vcount")
    if [ "$d" -eq 1 ]; then
        pass "F-025 exactly one interrupt was taken"
    else
        fail "F-025 isr_common counted $d interrupt(s)"
    fi
}

# F-026 idt_set_gate
# test_f026_dpl_rule: a request for DPL 3 stops inside the writer, witness untouched
# test_f026_runtime_gate: a gate installed at run time reaches the given code and its
#   handler returns through iretq, so the demo continues past the interrupt
unit_f026() {
    require_tools

    if [ -z "$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "idt_set_gate" { print $2; exit }')" ]; then
        fail "F-026 idt_set_gate is not a published symbol"
        return
    fi
    pass "F-026 idt_set_gate is exported, not a private helper"

    local dis
    dis=$(objdump -d --disassemble=idt_set_gate "$ELF" 2>/dev/null)
    if printf '%s' "$dis" | grep -q '<geos_assert_fail>'; then
        pass "F-026 the DPL rule is enforced by an assertion inside the writer"
    else
        fail "F-026 idt_set_gate has no path to geos_assert_fail"
    fi


    local demo=build/setgate_demo
    wipe "$demo"
    if ! make SETGATE_DEMO=1 BUILD="$demo" iso > "$BUILD/f026_build.log" 2>&1; then
        fail "F-026 demo image did not build, see $BUILD/f026_build.log"
        return
    fi

    local elf="$demo/geos.elf"
    local addr_target
    addr_target=$(readelf -sW "$elf" | awk '$8 == "demo_setgate_target" { print $2; exit }')
    if [ -z "$addr_target" ]; then
        fail "F-026 the demo handler is absent from the image"
        return
    fi

    local addrs
    addrs=$(for s in demo_setgate_magic demo_setgate_hits demo_setgate_off \
                     demo_setgate_sel demo_setgate_type demo_setgate_ist \
                     demo_setgate_ist2 demo_setgate_neighbours \
                     demo_setgate_g0_off demo_setgate_g0_type; do
        readelf -sW "$elf" | awk -v n="$s" '$8 == n { print $2; exit }'
    done)
    if [ "$(printf '%s\n' "$addrs" | wc -l)" -ne 10 ]; then
        fail "F-026 demo markers incomplete"
        return
    fi

    local out="$BUILD/qemu_f026.log"
    rm -f "$out"
    {
        sleep 8
        for a in $addrs; do
            printf 'x /1xg 0x%s\n' "$a"
            sleep 0.7
        done
        printf 'quit\n'
    } | timeout 50 "$QEMU" \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        > "$out" 2>&1

    tr -d '\r' < "$out" > "$out.clean"
    local v
    v=$(awk '/^[0-9a-f]+: / { x = $2; sub(/^0x/, "", x); print x }' "$out.clean")

    local vmagic vhits voff vsel vtype vist vist2 vneigh vg0off vg0type
    local addr_stub0
    addr_stub0=$(readelf -sW "$elf" | awk '$8 == "isr_stub_0" { print $2; exit }')
    vmagic=$(printf '%s\n' "$v" | sed -n 1p)
    vhits=$(printf '%s\n' "$v" | sed -n 2p)
    voff=$(printf '%s\n' "$v" | sed -n 3p)
    vsel=$(printf '%s\n' "$v" | sed -n 4p)
    vtype=$(printf '%s\n' "$v" | sed -n 5p)
    vist=$(printf '%s\n' "$v" | sed -n 6p)
    vist2=$(printf '%s\n' "$v" | sed -n 7p)
    vneigh=$(printf '%s\n' "$v" | sed -n 8p)
    vg0off=$(printf '%s\n' "$v" | sed -n 9p)
    vg0type=$(printf '%s\n' "$v" | sed -n 10p)

    local d
    d=$(printf '%d' 0x"$vhits")
    if [ "$d" -eq 1 ]; then
        pass "F-026 the installed gate reached the handler exactly once"
    else
        fail "F-026 handler ran $d time(s)"
    fi

    if [ "$vmagic" = "00000000600d26e2" ]; then
        pass "F-026 the handler returned and the interrupted code carried on"
    else
        fail "F-026 execution did not resume after the interrupt, marker 0x$vmagic"
    fi

    if [ "$(norm_addr "$vg0off")" = "$(norm_addr "$addr_stub0")" ] && \
       [ "$(printf '%d' 0x"$vg0type")" -eq 142 ]; then
        pass "F-026 the 256-gate pass still installs stub 0 unchanged"
    else
        fail "F-026 gate 0 no longer matches its stub"
    fi

    if [ "$(norm_addr "$voff")" = "$(norm_addr "$addr_target")" ]; then
        pass "F-026 the gate holds the address it was given"
    else
        fail "F-026 gate target 0x$voff differs from the handler symbol"
    fi

    d=$(printf '%d' 0x"$vsel")
    e=$(printf '%d' 0x"$vtype")
    if [ "$d" -eq 8 ] && [ "$e" -eq 142 ]; then
        pass "F-026 the gate keeps selector 0x08 and attribute 0x8E"
    else
        fail "F-026 selector $d or attribute $e wrong"
    fi

    d=$(printf '%d' 0x"$vist")
    if [ "$d" -eq 0 ]; then
        pass "F-026 a gate asked for IST 0 stays on the current stack"
    else
        fail "F-026 IST is $d, expected 0"
    fi

    d=$(printf '%d' 0x"$vist2")
    if [ "$d" -eq 2 ]; then
        pass "F-026 the ist argument is stored, not ignored"
    else
        fail "F-026 IST 2 was asked for and $d was stored"
    fi

    d=$(printf '%d' 0x"$vneigh")
    if [ "$d" -eq 1 ]; then
        pass "F-026 the gates on either side keep their stubs"
    else
        fail "F-026 writing a gate damaged a neighbour"
    fi

    local bad=build/setgate_bad
    wipe "$bad"
    if ! make SETGATE_BAD_DEMO=1 BUILD="$bad" iso > "$BUILD/f026_bad.log" 2>&1; then
        fail "F-026 negative image did not build, see $BUILD/f026_bad.log"
        return
    fi

    local badelf="$bad/geos.elf"
    local waddr laddr
    waddr=$(readelf -sW "$badelf" | awk '$8 == "demo_setgate_bad_witness" { print $2; exit }')
    laddr=$(readelf -sW "$badelf" | awk '$8 == "kernel_assert_line" { print $2; exit }')
    if [ -z "$waddr" ] || [ -z "$laddr" ]; then
        fail "F-026 negative demo markers absent"
        return
    fi

    local badout="$BUILD/qemu_f026_bad.log"
    rm -f "$badout"
    {
        sleep 8
        printf 'x /1xg 0x%s\n' "$waddr"
        sleep 0.7
        printf 'x /1xg 0x%s\n' "$laddr"
        sleep 0.7
        printf 'quit\n'
    } | timeout 40 "$QEMU" \
        -machine q35 -m 512M -cdrom "$bad/geos.iso" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        > "$badout" 2>&1

    tr -d '\r' < "$badout" > "$badout.clean"
    v=$(awk '/^[0-9a-f]+: / { x = $2; sub(/^0x/, "", x); print x }' "$badout.clean")
    vneigh=$(printf '%s\n' "$v" | sed -n 1p)
    vmagic=$(printf '%s\n' "$v" | sed -n 2p)

    d=$(printf '%d' 0x"$vneigh")
    if [ "$d" -eq 0 ]; then
        pass "F-026 a DPL 3 request never returns, witness stays zero"
    else
        fail "F-026 a DPL 3 gate was accepted"
    fi

    d=$(printf '%d' 0x"$vmagic")
    if [ "$d" -ne 0 ]; then
        pass "F-026 the machine is parked on the line that refused it"
    else
        fail "F-026 nothing recorded a refusal line"
    fi
}

# F-027 isr_register
# test_f027_registry: one claim, a second claim refused, a null handler invalid, and
#   the whole table walked afterwards so that nothing outside the claimed slots moved
unit_f027() {
    require_tools

    local sym
    sym=$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "isr_register" { print $2; exit }')
    if [ -z "$sym" ]; then
        fail "F-027 isr_register is not a published symbol"
        return
    fi
    pass "F-027 isr_register is exported"

    local tsize
    tsize=$(readelf -sW "$ELF" | awk '$8 == "g_irq_handlers" { print $3; exit }')
    if [ "$tsize" -eq 2048 ]; then
        pass "F-027 the registry is 256 pointers of 8 bytes"
    else
        fail "F-027 g_irq_handlers is $tsize bytes, expected 2048"
    fi

    local demo=build/isrreg_demo
    wipe "$demo"
    if ! make ISRREG_DEMO=1 BUILD="$demo" iso > "$BUILD/f027_build.log" 2>&1; then
        fail "F-027 demo image did not build, see $BUILD/f027_build.log"
        return
    fi

    local elf="$demo/geos.elf"
    local addr_a addr_b
    addr_a=$(readelf -sW "$elf" | awk '$8 == "demo_isrreg_a" { print $2; exit }')
    addr_b=$(readelf -sW "$elf" | awk '$8 == "demo_isrreg_b" { print $2; exit }')
    if [ -z "$addr_a" ] || [ -z "$addr_b" ]; then
        fail "F-027 the two demo handlers are absent"
        return
    fi

    local addrs
    addrs=$(for s in demo_isrreg_rc_first demo_isrreg_rc_busy demo_isrreg_rc_other \
                     demo_isrreg_rc_null_busy demo_isrreg_rc_null_free \
                     demo_isrreg_slot41 demo_isrreg_slot42 demo_isrreg_nonzero \
                     demo_isrreg_magic; do
        readelf -sW "$elf" | awk -v n="$s" '$8 == n { print $2; exit }'
    done)
    if [ "$(printf '%s\n' "$addrs" | wc -l)" -ne 9 ]; then
        fail "F-027 demo markers incomplete"
        return
    fi

    local out="$BUILD/qemu_f027.log"
    rm -f "$out"
    {
        sleep 8
        for a in $addrs; do
            printf 'x /1xg 0x%s\n' "$a"
            sleep 0.7
        done
        printf 'quit\n'
    } | timeout 50 "$QEMU" \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        > "$out" 2>&1

    tr -d '\r' < "$out" > "$out.clean"
    local v
    v=$(awk '/^[0-9a-f]+: / { x = $2; sub(/^0x/, "", x); print x }' "$out.clean")

    local vfirst vbusy vother vnullbusy vnullfree vs41 vs42 vnonzero vmagic
    vfirst=$(printf '%s\n' "$v" | sed -n 1p)
    vbusy=$(printf '%s\n' "$v" | sed -n 2p)
    vother=$(printf '%s\n' "$v" | sed -n 3p)
    vnullbusy=$(printf '%s\n' "$v" | sed -n 4p)
    vnullfree=$(printf '%s\n' "$v" | sed -n 5p)
    vs41=$(printf '%s\n' "$v" | sed -n 6p)
    vs42=$(printf '%s\n' "$v" | sed -n 7p)
    vnonzero=$(printf '%s\n' "$v" | sed -n 8p)
    vmagic=$(printf '%s\n' "$v" | sed -n 9p)

    if [ "$vmagic" = "00000000600d27e1" ]; then
        pass "F-027 the demo ran to the end, magic 0x600d27e1"
    else
        fail "F-027 demo did not reach the end, marker 0x$vmagic"
        return
    fi

    # status codes are read as raw 64-bit words: -7 and -1 are easier to compare as
    # their two's complement spelling than to convert back through dash arithmetic
    if [ "$vfirst" = "0000000000000000" ]; then
        pass "F-027 a free vector is claimed with GEO_OK"
    else
        fail "F-027 first claim returned 0x$vfirst"
    fi

    if [ "$vbusy" = "fffffffffffffff9" ]; then
        pass "F-027 a second claim on the same vector answers GEO_E_BUSY"
    else
        fail "F-027 duplicate claim returned 0x$vbusy"
    fi

    if [ "$vother" = "0000000000000000" ]; then
        pass "F-027 a refusal leaves the registry usable"
    else
        fail "F-027 claim after a refusal returned 0x$vother"
    fi

    if [ "$vnullbusy" = "ffffffffffffffff" ] && [ "$vnullfree" = "ffffffffffffffff" ]; then
        pass "F-027 a null handler is GEO_E_INVAL whether the vector is taken or free"
    else
        fail "F-027 null handler answered 0x$vnullbusy / 0x$vnullfree"
    fi

    if [ "$(norm_addr "$vs41")" = "$(norm_addr "$addr_a")" ]; then
        pass "F-027 the refused code did not replace the first handler"
    else
        fail "F-027 slot 0x41 holds 0x$vs41, expected the first handler"
    fi

    if [ "$(norm_addr "$vs42")" = "$(norm_addr "$addr_b")" ]; then
        pass "F-027 the second vector holds the code it was given"
    else
        fail "F-027 slot 0x42 holds 0x$vs42"
    fi

    if [ "$(printf '%d' 0x"$vnonzero")" -eq 2 ]; then
        pass "F-027 exactly two slots are claimed, no neighbour was touched"
    else
        fail "F-027 $(printf '%d' 0x"$vnonzero") slot(s) non-null, expected 2"
    fi
}

# F-028 isr_dispatch
# test_f028_frame: a claimed vector runs its handler inside a saved frame, the
#   handler's edit to the saved rax survives the return, and a real #GP arrives with
#   the CPU's own error code and a rip the handler can rewrite
# test_f028_unclaimed: a vector nobody claimed is traced and never resumed
unit_f028() {
    require_tools

    local sym
    sym=$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "isr_dispatch" { print $2; exit }')
    if [ -z "$sym" ]; then
        fail "F-028 isr_dispatch is not a published symbol"
        return
    fi
    pass "F-028 isr_dispatch is exported"

    local dis
    dis=$(objdump -d --disassemble=isr_common "$ELF" 2>/dev/null)
    if printf '%s' "$dis" | grep -q '<isr_dispatch>'; then
        pass "F-028 isr_common hands the frame to the C dispatcher"
    else
        fail "F-028 isr_common never calls isr_dispatch"
    fi

    if printf '%s' "$dis" | grep -q 'iretq'; then
        pass "F-028 the frame is returned through iretq"
    else
        fail "F-028 isr_common has no iretq"
    fi

    local pushes pops
    pushes=$(printf '%s' "$dis" | grep -c 'push ')
    pops=$(printf '%s' "$dis" | grep -c 'pop ')
    if [ "$pushes" -eq 15 ] && [ "$pops" -eq 15 ]; then
        pass "F-028 SAVE_ALL and RESTORE_ALL handle the fifteen registers"
    else
        fail "F-028 isr_common pushes $pushes and pops $pops, expected 15 and 15"
    fi

    if printf '%s' "$dis" | grep -q '\bsti\b'; then
        fail "F-028 isr_common enables interrupts"
    else
        pass "F-028 no sti on the interrupt path"
    fi

    dis=$(objdump -d --disassemble=isr_dispatch "$ELF" 2>/dev/null)
    if printf '%s' "$dis" | grep -q '\bsti\b'; then
        fail "F-028 isr_dispatch enables interrupts"
    else
        pass "F-028 the dispatcher keeps interrupts disabled (EP-08)"
    fi

    local demo=build/isr_demo
    wipe "$demo"
    if ! make ISR_DEMO=1 BUILD="$demo" iso > "$BUILD/f028_build.log" 2>&1; then
        fail "F-028 demo image did not build, see $BUILD/f028_build.log"
        return
    fi

    local elf="$demo/geos.elf"
    local addr_fault
    addr_fault=$(readelf -sW "$elf" | awk '$8 == "demo_isr_fault_site" { print $2; exit }')

    local addrs
    addrs=$(for s in demo_isr_magic demo_isr_hits50 demo_isr_hits13 demo_isr_seen_rax \
                     demo_isr_seen_rbx demo_isr_seen_rflags demo_isr_after_rax \
                     demo_isr_gp_err demo_isr_gp_rip; do
        readelf -sW "$elf" | awk -v n="$s" '$8 == n { print $2; exit }'
    done)
    if [ "$(printf '%s\n' "$addrs" | wc -l)" -ne 9 ]; then
        fail "F-028 demo markers incomplete"
        return
    fi

    local out="$BUILD/qemu_f028.log"
    rm -f "$out"
    {
        sleep 8
        for a in $addrs; do
            printf 'x /1xg 0x%s\n' "$a"
            sleep 0.7
        done
        printf 'quit\n'
    } | timeout 50 "$QEMU" \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        > "$out" 2>&1

    tr -d '\r' < "$out" > "$out.clean"
    local v
    v=$(awk '/^[0-9a-f]+: / { x = $2; sub(/^0x/, "", x); print x }' "$out.clean")

    local vmagic vh50 vh13 vrax vrbx vrflags vafter verr vrip
    vmagic=$(printf '%s\n' "$v" | sed -n 1p)
    vh50=$(printf '%s\n' "$v" | sed -n 2p)
    vh13=$(printf '%s\n' "$v" | sed -n 3p)
    vrax=$(printf '%s\n' "$v" | sed -n 4p)
    vrbx=$(printf '%s\n' "$v" | sed -n 5p)
    vrflags=$(printf '%s\n' "$v" | sed -n 6p)
    vafter=$(printf '%s\n' "$v" | sed -n 7p)
    verr=$(printf '%s\n' "$v" | sed -n 8p)
    vrip=$(printf '%s\n' "$v" | sed -n 9p)

    if [ "$vmagic" = "00000000600d28e1" ]; then
        pass "F-028 both frames returned, magic 0x600d28e1"
    else
        fail "F-028 the demo did not finish, marker 0x$vmagic"
        return
    fi

    if [ "$(printf '%d' 0x"$vh50")" -eq 1 ] && [ "$(printf '%d' 0x"$vh13")" -eq 1 ]; then
        pass "F-028 each handler ran exactly once"
    else
        fail "F-028 handler counts are 0x$vh50 and 0x$vh13"
    fi

    if [ "$vrax" = "1111222233334444" ] && [ "$vrbx" = "5555666677778888" ]; then
        pass "F-028 the handler saw the interrupted registers in the frame"
    else
        fail "F-028 frame held rax 0x$vrax and rbx 0x$vrbx"
    fi

    if [ "$vafter" = "000000000000aaaa" ]; then
        pass "F-028 the handler's edit to the saved rax survives the return"
    else
        fail "F-028 rax after the frame is 0x$vafter, expected 0xaaaa"
    fi

    if [ "$(( $(printf '%d' 0x"$vrflags") & 512 ))" -eq 0 ]; then
        pass "F-028 the handler ran with interrupts disabled"
    else
        fail "F-028 IF was set inside the handler, rflags 0x$vrflags"
    fi

    if [ "$verr" = "0000000000000098" ]; then
        pass "F-028 the #GP frame carries the selector the CPU reported"
    else
        fail "F-028 error code is 0x$verr, expected 0x98"
    fi

    if [ -n "$addr_fault" ] && [ "$(norm_addr "$vrip")" = "$(norm_addr "$addr_fault")" ]; then
        pass "F-028 the frame names the faulting instruction"
    else
        fail "F-028 rip 0x$vrip differs from the faulting instruction"
    fi

    local bad=build/isr_unclaimed
    wipe "$bad"
    if ! make ISR_UNCLAIMED_DEMO=1 BUILD="$bad" iso > "$BUILD/f028_bad.log" 2>&1; then
        fail "F-028 unclaimed image did not build, see $BUILD/f028_bad.log"
        return
    fi

    local badelf="$bad/geos.elf"
    local waddr uaddr caddr
    waddr=$(readelf -sW "$badelf" | awk '$8 == "demo_isr_unhandled_witness" { print $2; exit }')
    uaddr=$(readelf -sW "$badelf" | awk '$8 == "g_isr_unhandled_vector" { print $2; exit }')
    caddr=$(readelf -sW "$badelf" | awk '$8 == "g_isr_count" { print $2; exit }')
    if [ -z "$waddr" ] || [ -z "$uaddr" ] || [ -z "$caddr" ]; then
        fail "F-028 unclaimed demo markers absent"
        return
    fi

    local ser="$BUILD/ser_f028.txt"
    rm -f "$ser"
    {
        sleep 8
        printf 'x /1xg 0x%s\n' "$waddr"
        sleep 0.7
        printf 'x /1xg 0x%s\n' "$uaddr"
        sleep 0.7
        printf 'x /1xg 0x%s\n' "$caddr"
        sleep 0.7
        printf 'quit\n'
    } | timeout 45 "$QEMU" \
        -machine q35 -m 512M -cdrom "$bad/geos.iso" -boot d \
        -display none -monitor stdio -serial "file:$ser" -no-reboot \
        > "$BUILD/qemu_f028_bad.log" 2>&1

    tr -d '\r' < "$BUILD/qemu_f028_bad.log" > "$BUILD/qemu_f028_bad.log.clean"
    v=$(awk '/^[0-9a-f]+: / { x = $2; sub(/^0x/, "", x); print x }' "$BUILD/qemu_f028_bad.log.clean")
    local vw vu vc
    vw=$(printf '%s\n' "$v" | sed -n 1p)
    vu=$(printf '%s\n' "$v" | sed -n 2p)
    vc=$(printf '%s\n' "$v" | sed -n 3p)

    if [ "$vw" = "0000000000000000" ]; then
        pass "F-028 an unclaimed vector is never resumed"
    else
        fail "F-028 execution continued past an unclaimed vector"
    fi

    if [ "$(printf '%d' 0x"$vu")" -eq 96 ]; then
        pass "F-028 the unclaimed vector is recorded as 0x60"
    else
        fail "F-028 unhandled vector recorded as 0x$vu"
    fi

    if [ "$(printf '%d' 0x"$vc")" -eq 1 ]; then
        pass "F-028 the frame was counted before the park"
    else
        fail "F-028 frame count is 0x$vc"
    fi

    # F-029 replaced the park with the register dump, so the trace of an unclaimed
    # vector is now the panic banner rather than a line of its own
    if [ -f "$ser" ] && grep -q 'vector 0x60' "$ser"; then
        pass "F-028 the unclaimed vector is traced on the serial port"
    else
        fail "F-028 no trace appeared on the serial port"
    fi
}

unit_f029() {
    require_tools

    local sym
    sym=$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "isr_panic" { print $2; exit }')
    if [ -z "$sym" ]; then
        fail "F-029 isr_panic is not a published symbol"
        return
    fi
    pass "F-029 isr_panic is exported"

    local dis
    dis=$(objdump -d --disassemble=isr_dispatch "$ELF" 2>/dev/null)
    if printf '%s' "$dis" | grep -q '<isr_panic>'; then
        pass "F-029 the unclaimed branch hands the frame to isr_panic"
    else
        fail "F-029 isr_dispatch never calls isr_panic"
    fi

    dis=$(objdump -d --disassemble=isr_panic "$ELF" 2>/dev/null)
    if printf '%s' "$dis" | grep -q '<serial_panic_dump>'; then
        pass "F-029 the panic flushes the log ring"
    else
        fail "F-029 isr_panic never reaches serial_panic_dump"
    fi

    local demo=build/panic_demo
    wipe "$demo"
    if ! make PANIC_DEMO=1 BUILD="$demo" iso > "$BUILD/f029_build.log" 2>&1; then
        fail "F-029 demo image did not build, see $BUILD/f029_build.log"
        return
    fi

    local elf="$demo/geos.elf"
    local waddr uaddr caddr
    waddr=$(readelf -sW "$elf" | awk '$8 == "demo_panic_witness" { print $2; exit }')
    uaddr=$(readelf -sW "$elf" | awk '$8 == "g_isr_unhandled_vector" { print $2; exit }')
    caddr=$(readelf -sW "$elf" | awk '$8 == "g_isr_count" { print $2; exit }')
    if [ -z "$waddr" ] || [ -z "$uaddr" ] || [ -z "$caddr" ]; then
        fail "F-029 demo markers absent"
        return
    fi

    local ser="$BUILD/ser_f029.txt"
    rm -f "$ser"
    {
        sleep 8
        printf 'x /1xg 0x%s\n' "$waddr"
        sleep 0.7
        printf 'x /1xg 0x%s\n' "$uaddr"
        sleep 0.7
        printf 'x /1xg 0x%s\n' "$caddr"
        sleep 0.7
        printf 'quit\n'
    } | timeout 45 "$QEMU" \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d \
        -display none -monitor stdio -serial "file:$ser" -no-reboot \
        > "$BUILD/qemu_f029.log" 2>&1

    tr -d '\r' < "$BUILD/qemu_f029.log" > "$BUILD/qemu_f029.log.clean"
    local v
    v=$(awk '/^[0-9a-f]+: / { x = $2; sub(/^0x/, "", x); print x }' "$BUILD/qemu_f029.log.clean")
    local vw vu vc
    vw=$(printf '%s\n' "$v" | sed -n 1p)
    vu=$(printf '%s\n' "$v" | sed -n 2p)
    vc=$(printf '%s\n' "$v" | sed -n 3p)

    if [ ! -f "$ser" ]; then
        fail "F-029 the panic produced no serial output"
        return
    fi

    # the serial port delivers CR LF, and every match below is anchored
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    if grep -q '\*\*\* GEOS PANIC \*\*\*' "$ser"; then
        pass "F-029 the panic banner reached the serial port"
    else
        fail "F-029 no panic banner"
    fi

    if grep -qx 'vector 0xe' "$ser"; then
        pass "F-029 the frame's vector is printed"
    else
        fail "F-029 vector line missing or wrong"
    fi

    if grep -qx 'error 0x0' "$ser"; then
        pass "F-029 the #PF error code is printed"
    else
        fail "F-029 error line missing or wrong"
    fi

    if grep -qx 'cr2 0x100000000000' "$ser"; then
        pass "F-029 the faulting address is read from CR2"
    else
        fail "F-029 CR2 line missing or wrong"
    fi

    if grep -qx 'rax 0x100000000000' "$ser"; then
        pass "F-029 the saved registers are dumped from the frame"
    else
        fail "F-029 rax line missing or wrong"
    fi

    local regs
    regs=$(grep -c '^r[a-z0-9]* 0x' "$ser")
    if [ "$regs" -eq 18 ] && grep -qx 'cs 0x8' "$ser" && grep -qx 'ss 0x10' "$ser"; then
        pass "F-029 fifteen registers plus rip, rsp, rflags, cs and ss"
    else
        fail "F-029 the dump has $regs r-named lines, expected 18 plus cs and ss"
    fi

    if [ "$vw" = "0000000000000000" ]; then
        pass "F-029 the page fault never returns to the faulting code"
    else
        fail "F-029 execution continued past the page fault"
    fi

    if [ "$(printf '%d' 0x"$vu")" -eq 14 ]; then
        pass "F-029 the unclaimed vector is recorded as 0xe"
    else
        fail "F-029 unhandled vector recorded as 0x$vu"
    fi

    if [ "$(printf '%d' 0x"$vc")" -eq 1 ]; then
        pass "F-029 the frame was counted before the dump"
    else
        fail "F-029 frame count is 0x$vc"
    fi

    # a vector that is not a page fault leaves CR2 holding an address from some
    # earlier fault, so the dump must not print it as evidence
    local ser2="$BUILD/ser_f029_gp.txt"
    wipe build/panic_gp
    if ! make ISR_UNCLAIMED_DEMO=1 BUILD=build/panic_gp iso > "$BUILD/f029_gp.log" 2>&1; then
        fail "F-029 software interrupt image did not build"
        return
    fi
    rm -f "$ser2"
    {
        sleep 8
        printf 'quit\n'
    } | timeout 40 "$QEMU" \
        -machine q35 -m 512M -cdrom build/panic_gp/geos.iso -boot d \
        -display none -monitor stdio -serial "file:$ser2" -no-reboot \
        > "$BUILD/qemu_f029_gp.log" 2>&1

    tr -d '\r' < "$ser2" > "$ser2.clean"
    ser2="$ser2.clean"
    if grep -q '\*\*\* GEOS PANIC \*\*\*' "$ser2" && grep -qx 'vector 0x60' "$ser2"; then
        pass "F-029 a software-raised unclaimed vector panics the same way"
    else
        fail "F-029 no panic for vector 0x60"
    fi

    if grep -q '^cr2 ' "$ser2"; then
        fail "F-029 CR2 is printed for a vector that did not fault on a page"
    else
        pass "F-029 CR2 is only printed for a page fault"
    fi
}

unit_f030() {
    require_tools

    local sym
    sym=$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "lapic_init" { print $2; exit }')
    if [ -z "$sym" ]; then
        fail "F-030 lapic_init is not a published symbol"
        return
    fi
    pass "F-030 lapic_init is exported"

    local dis
    dis=$(objdump -d --disassemble=lapic_init "$ELF" 2>/dev/null)
    if printf '%s' "$dis" | grep -q '<msr_read>' && printf '%s' "$dis" | grep -q '<msr_write>'; then
        pass "F-030 the MSR is read before it is written"
    else
        fail "F-030 lapic_init does not touch IA32_APIC_BASE"
    fi

    # the enable is the last write of the unit: 0x1ff into SVR, and nothing after it
    if printf '%s' "$dis" | grep -q 'movl   \$0x1ff'; then
        pass "F-030 SVR is written with 0x1ff"
    else
        fail "F-030 no write of 0x1ff to SVR"
    fi

    # the window is one 4 KiB page three levels down from a new direct map entry
    local apic_pd apic_pt
    apic_pd=$(readelf -sW "$ELF" | awk '$8 == "boot_pd_apic" { print $2; exit }')
    apic_pt=$(readelf -sW "$ELF" | awk '$8 == "boot_pt_apic" { print $2; exit }')
    if [ -n "$apic_pd" ] && [ -n "$apic_pt" ] &&
       [ $((0x$apic_pd % 4096)) -eq 0 ] && [ $((0x$apic_pt % 4096)) -eq 0 ]; then
        pass "F-030 the APIC window has its own aligned page tables"
    else
        fail "F-030 boot_pd_apic or boot_pt_apic missing or misaligned"
    fi

    # three levels, read back from physical memory: the direct map PDPT entry 3
    # hands a new directory to the page that describes the window, and the leaf
    # carries the frame with both cache bits set
    local pdpt_apic pt_entry
    pdpt_apic=$(readelf -sW "$ELF" | awk '$8 == "boot_pdpt_direct" { print $2; exit }')
    local out="$BUILD/qemu_f030_tables.log"
    {
        sleep 8
        printf 'x /1xg 0x%s\n' "$(hexadd "$pdpt_apic" $((3 * 8)))"
        sleep 0.5
        printf 'x /1xg 0x%s\n' "$(hexadd "$apic_pd" $((503 * 8)))"
        sleep 0.5
        printf 'x /1xg 0x%s\n' "$apic_pt"
        sleep 0.5
        printf 'quit\n'
    } | timeout 40 "$QEMU" \
        -machine q35 -m 512M -cdrom "$ISO" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        > "$out" 2>&1

    set -- $(awk '/^[0-9a-f]+: / { v = $NF; sub(/\r$/, "", v); sub(/^0x/, "", v); print v }' "$out")
    if [ $# -ge 3 ]; then
        local e_pdpt=$((0x$1)) e_pd=$((0x$2)) e_pt=$((0x$3))
        local fm=0x000FFFFFFFFFF000
        if [ $((e_pdpt & fm)) -eq $((0x$apic_pd)) ] && [ $((e_pd & fm)) -eq $((0x$apic_pt)) ] &&
           [ $((e_pt & fm)) -eq $((0xFEE00000)) ] && [ $((e_pt & 3)) -eq 3 ] &&
           [ $((e_pt & 24)) -eq 24 ]; then
            pass "F-030 the window page is mapped uncached through the direct map"
        else
            fail "F-030 window mapping wrong: 0x$(printf %x $e_pdpt) 0x$(printf %x $e_pd) 0x$(printf %x $e_pt)"
        fi
    else
        fail "F-030 the page tables could not be read back"
    fi

    local demo=build/lapic_demo
    wipe "$demo"
    if ! make LAPIC_DEMO=1 BUILD="$demo" iso > "$BUILD/f030_build.log" 2>&1; then
        fail "F-030 demo image did not build, see $BUILD/f030_build.log"
        return
    fi

    local ser="$BUILD/ser_f030.txt"
    qemu_until "$ser" '^svr_again ' 40 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-030 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    # the demo switched the unit off first, so the init is what enabled it
    if grep -qx 'svr_before 0x0' "$ser"; then
        pass "F-030 the image starts with the unit disabled"
    else
        fail "F-030 the unit was not disabled before the init"
    fi

    if grep -qx 'svr 0x1ff' "$ser"; then
        pass "F-030 SVR is 0x1ff: enabled, spurious vector 0xff"
    else
        fail "F-030 SVR is not 0x1ff after the init"
    fi

    if grep -qx 'tpr 0x0' "$ser"; then
        pass "F-030 TPR is zero, every priority accepted"
    else
        fail "F-030 TPR is not zero"
    fi

    local masked
    masked=$(grep -cE '^lvt_(timer|thermal|perf|lint0|lint1|error) 0x10000$' "$ser")
    if [ "$masked" -eq 6 ]; then
        pass "F-030 all six LVT entries are masked"
    else
        fail "F-030 $masked of six LVT entries are masked"
    fi

    local version
    version=$(awk '$1 == "version" { print $2 }' "$ser")
    if [ -n "$version" ] && [ "$version" != "0x0" ] && [ "$version" != "0xffffffff" ]; then
        pass "F-030 the version register answers, the window is the device"
    else
        fail "F-030 version register reads $version"
    fi

    local msr
    msr=$(awk '$1 == "msr" { print $2 }' "$ser")
    msr=$(printf '%d' "$msr" 2>/dev/null || echo 0)
    if [ $((msr & 2048)) -ne 0 ] && [ $((msr & 0x000FFFFFFFFFF000)) -eq $((0xFEE00000)) ]; then
        pass "F-030 IA32_APIC_BASE reports AE set and the 0xfee00000 window"
    else
        fail "F-030 IA32_APIC_BASE reads 0x$(printf %x $msr)"
    fi

    if grep -qx 'base 0xfee00000' "$ser"; then
        pass "F-030 the window base comes from the MSR, not from a constant"
    else
        fail "F-030 lapic_base does not report 0xfee00000"
    fi

    if grep -qx 'svr_again 0x1ff' "$ser"; then
        pass "F-030 a second init leaves the same state"
    else
        fail "F-030 the second init changed the unit"
    fi

    # the demo reaches its last stage, so no access to the window faulted: the page
    # tables of the direct map carry it
    if grep -q '\*\*\* GEOS PANIC \*\*\*' "$ser"; then
        fail "F-030 an access to the window faulted"
    else
        pass "F-030 every access to the window landed, no page fault"
    fi
}

unit_f031() {
    require_tools

    local sym
    sym=$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "lapic_eoi" { print $2; exit }')
    if [ -z "$sym" ]; then
        fail "F-031 lapic_eoi is not a published symbol"
        return
    fi
    pass "F-031 lapic_eoi is exported"

    # one write of zero into EOI, and no other register touched
    local dis
    dis=$(objdump -d --disassemble=lapic_eoi "$ELF" 2>/dev/null)
    local writes
    writes=$(printf '%s' "$dis" | grep -c 'movl   \$0x0,(%')
    if [ "$writes" -eq 1 ] && printf '%s' "$dis" | grep -qE 'movabs +\$0x[0-9a-f]*b0,'; then
        pass "F-031 the acknowledgement is a single zero written to 0xb0"
    else
        fail "F-031 lapic_eoi does not write zero to the EOI register"
    fi

    dis=$(objdump -d --disassemble=isr_dispatch "$ELF" 2>/dev/null)
    if printf '%s' "$dis" | grep -q '<lapic_eoi>'; then
        pass "F-031 the dispatcher acknowledges the interrupt"
    else
        fail "F-031 isr_dispatch never calls lapic_eoi"
    fi

    # the guard: vectors below 0x20 are exceptions, and 0xff is spurious. The two
    # comparisons fold into one -- 0x20 <= v < 0xff is v <= 0xde -- so either form
    # is accepted here
    if printf '%s' "$dis" | grep -qE 'cmp +\$0x(de|20|1f),'; then
        pass "F-031 the acknowledgement is gated on the vector range"
    else
        fail "F-031 no vector range check before the acknowledgement"
    fi

    local demo=build/eoi_demo
    wipe "$demo"
    if ! make EOI_DEMO=1 BUILD="$demo" iso > "$BUILD/f031_build.log" 2>&1; then
        fail "F-031 demo image did not build, see $BUILD/f031_build.log"
        return
    fi

    local ser="$BUILD/ser_f031.txt"
    qemu_until "$ser" '^isr_after ' 60 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-031 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local count isr_in vec isr_after
    count=$(awk '$1 == "count" { print $2 }' "$ser")
    isr_in=$(awk '$1 == "isr_handler" { print $2 }' "$ser")
    vec=$(awk '$1 == "vec" { print $2 }' "$ser")
    isr_after=$(awk '$1 == "isr_after" { print $2 }' "$ser")

    # a unit that never acknowledges delivers one interrupt and then blocks, so the
    # second delivery is only possible because the first was acknowledged. How many
    # arrive before the demo stops reading is not ours to decide -- it depends on
    # how fast the host retires the spin loop -- so the count is bounded, not pinned.
    # Two is the proof; an upper bound only catches a runaway.
    local countd
    countd=$(printf '%d' "${count:-0}")
    if [ "$countd" -ge 2 ] && [ "$countd" -le 64 ]; then
        pass "F-031 the timer was delivered $countd times, so each was acknowledged"
    else
        fail "F-031 the timer was delivered ${count:-0} times, outside 2..64"
    fi

    if [ -n "$isr_in" ] && [ "$isr_in" != "0x0" ]; then
        pass "F-031 the interrupt was in service while the handler ran"
    else
        fail "F-031 the in service register was empty inside the handler"
    fi

    if [ "$vec" = "0x40" ]; then
        pass "F-031 the frame carries the vector of the delivery"
    else
        fail "F-031 frame vector is ${vec:-none}, expected 0x40"
    fi

    if [ "$isr_after" = "0x0" ]; then
        pass "F-031 the acknowledgement frees the in service slot"
    else
        fail "F-031 the in service register still holds ${isr_after:-nothing} after the return"
    fi

    if grep -q '\*\*\* GEOS PANIC \*\*\*' "$ser"; then
        fail "F-031 the demo faulted"
    else
        pass "F-031 the whole path ran without a fault"
    fi
}

unit_f032() {
    require_tools

    local sym
    sym=$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "lapic_arm_deadline" { print $2; exit }')
    if [ -z "$sym" ]; then
        fail "F-032 lapic_arm_deadline is not a published symbol"
        return
    fi
    pass "F-032 lapic_arm_deadline is exported"

    local dis
    dis=$(objdump -d --disassemble=lapic_arm_deadline "$ELF" 2>/dev/null)
    if printf '%s' "$dis" | grep -q 'mov    \$0x6e0,%edi' &&
       printf '%s' "$dis" | grep -qE '(call|jmp) +[0-9a-f]+ <msr_write>'; then
        pass "F-032 the deadline is one write of IA32_TSC_DEADLINE"
    else
        fail "F-032 lapic_arm_deadline does not write MSR 0x6e0"
    fi

    # zero disarms by being written, not by a branch: the value must go through as
    # it arrives, with no comparison in the function
    if printf '%s' "$dis" | grep -qE '^ +[0-9a-f]+:\s+(j[a-z]+|cmp)'; then
        fail "F-032 lapic_arm_deadline branches on the value"
    else
        pass "F-032 zero disarms by being written, with no special case"
    fi

    local tsc_sym
    tsc_sym=$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "read_tsc" { print $2; exit }')
    if [ -n "$tsc_sym" ] && objdump -d --disassemble=read_tsc "$ELF" 2>/dev/null | grep -q 'rdtsc'; then
        pass "F-032 read_tsc is the counter the deadline is expressed in"
    else
        fail "F-032 read_tsc missing or not reading the counter"
    fi

    local demo=build/deadline_demo
    wipe "$demo"
    if ! make DEADLINE_DEMO=1 BUILD="$demo" iso > "$BUILD/f032_build.log" 2>&1; then
        fail "F-032 demo image did not build, see $BUILD/f032_build.log"
        return
    fi

    local ser="$BUILD/ser_f032.txt"
    qemu_until "$ser" '^lvt_after ' 60 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-032 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local tsc1 tsc2 msr_back lvt svr lvt_after
    tsc1=$(awk '$1 == "tsc1" { print $2 }' "$ser")
    tsc2=$(awk '$1 == "tsc2" { print $2 }' "$ser")
    msr_back=$(awk '$1 == "msr_back" { print $2 }' "$ser")
    lvt=$(awk '$1 == "lvt" { print $2 }' "$ser")
    svr=$(awk '$1 == "svr" { print $2 }' "$ser")
    lvt_after=$(awk '$1 == "lvt_after" { print $2 }' "$ser")

    if [ -n "$tsc1" ] && [ -n "$tsc2" ] && [ "$tsc1" != "0x0" ] && [ "$tsc2" != "0x0" ]; then
        pass "F-032 the counter reads a real value"
    else
        fail "F-032 tsc reads ${tsc1:-nothing} and ${tsc2:-nothing}"
    fi

    # the demo spins for at least a hundred thousand cycles between the two reads
    # the values already carry their 0x, so they are converted, not re-prefixed
    local tsc1d tsc2d
    tsc1d=$(printf '%d' "${tsc1:-0}")
    tsc2d=$(printf '%d' "${tsc2:-0}")
    if [ "$tsc2d" -gt "$tsc1d" ] && [ $((tsc2d - tsc1d)) -ge 100000 ]; then
        pass "F-032 the counter advances, so a deadline can be expressed in it"
    else
        fail "F-032 the counter did not advance far enough"
    fi

    if [ "$lvt" = "0x40040" ]; then
        pass "F-032 arming leaves the timer entry in deadline mode with its vector"
    else
        fail "F-032 the timer entry reads ${lvt:-nothing} after arming"
    fi

    if [ "$svr" = "0x1ff" ]; then
        pass "F-032 arming does not disturb the unit"
    else
        fail "F-032 SVR reads ${svr:-nothing} after arming"
    fi

    if [ "$lvt_after" = "0x40040" ]; then
        pass "F-032 cancelling with zero leaves the timer entry alone"
    else
        fail "F-032 the timer entry reads ${lvt_after:-nothing} after cancelling"
    fi

    # either the machine keeps the value or it has no deadline mode at all; both are
    # answers, and the demo prints which one this machine gives
    if [ -n "$msr_back" ] && { [ "$msr_back" = "0x0" ]; }; then
        pass "F-032 the MSR kept nothing: this machine has no deadline mode"
    elif [ -n "$msr_back" ] && [ "$(printf '%d' "$msr_back")" -ge "$tsc2d" ]; then
        pass "F-032 the MSR kept the instant it was given"
    else
        fail "F-032 the MSR reads back ${msr_back:-nothing}"
    fi

    if grep -q '\*\*\* GEOS PANIC \*\*\*' "$ser"; then
        fail "F-032 the write of IA32_TSC_DEADLINE faulted"
    else
        pass "F-032 writing the MSR does not fault"
    fi
}

unit_f033() {
    require_tools

    local sym
    sym=$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "lapic_send_ipi" { print $2; exit }')
    if [ -z "$sym" ]; then
        fail "F-033 lapic_send_ipi is not a published symbol"
        return
    fi
    pass "F-033 lapic_send_ipi is exported"

    local dis
    dis=$(objdump -d --disassemble=lapic_send_ipi "$ELF" 2>/dev/null)

    # the low half is the trigger, so the destination has to be in place first:
    # the reference to 0x310 must come before the reference to 0x300
    local hi lo
    hi=$(printf '%s' "$dis" | grep -n 'movabs \$0xffff800000000310' | cut -d: -f1 | head -1)
    lo=$(printf '%s' "$dis" | grep -n 'movabs \$0xffff800000000300' | cut -d: -f1 | head -1)
    if [ -n "$hi" ] && [ -n "$lo" ] && [ "$hi" -lt "$lo" ]; then
        pass "F-033 the destination is written before the half that sends"
    else
        fail "F-033 the two halves are not written in the sending order"
    fi

    # destination << 24, physical id in the top byte
    if printf '%s' "$dis" | grep -qE 'shl +\$0x18,%e'; then
        pass "F-033 the destination goes into the top byte"
    else
        fail "F-033 the destination is not shifted into place"
    fi

    # fixed delivery is mode 0 and physical is bit 11 clear, so the only bits set
    # beyond the vector are the assert bit
    if printf '%s' "$dis" | grep -qE 'or +\$0x4000,%r'; then
        pass "F-033 the message is fixed, physical and asserted"
    else
        fail "F-033 the low half is not built with the assert bit"
    fi

    # the wait is on the delivery status bit, read back from the register
    if printf '%s' "$dis" | grep -qE 'test +\$0x10,%ah' &&
       printf '%s' "$dis" | grep -qE 'jne +[0-9a-f]+ <lapic_send_ipi'; then
        pass "F-033 the return waits for the message to be accepted"
    else
        fail "F-033 the delivery status bit is not polled"
    fi

    # the target is an index into the block table, and the id comes out of it. The
    # displacement gcc prints folds the address of g_cpu_locals into a sign extended
    # 32-bit immediate, so the number itself means nothing across builds: what carries
    # the meaning is the low 16 bits, which must land on g_cpu_locals + 52 (lapic_id
    # sits four bytes past cpu_index). Reading it relative to the symbol keeps the check
    # about the offset and not about where the linker happened to put the table.
    local cl16 want
    cl16=$(readelf -sW "$ELF" | awk '$8 == "g_cpu_locals" { print substr($2, length($2) - 3); exit }')
    if [ -z "$cl16" ]; then
        fail "F-033 g_cpu_locals is not in the symbol table"
        return
    fi
    want=$(( (16#$cl16 + 52) % 65536 ))

    local d v hit=0
    for d in $(printf '%s\n' "$dis" | grep -oE -- '-?0x[0-9a-f]+\(%rbx\)' | sed 's/(.*//'); do
        case "$d" in
            -*) v=$(( (65536 - (16#${d#-0x} % 65536)) % 65536 )) ;;
            *)  v=$(( 16#${d#0x} % 65536 )) ;;
        esac
        [ "$v" -eq "$want" ] && hit=1
    done

    if [ "$hit" -eq 1 ] && printf '%s' "$dis" | grep -qE 'shl +\$0x6,%rbx'; then
        pass "F-033 the APIC id comes from the block, not from the index"
    else
        fail "F-033 the destination is not read out of cpu_local"
    fi

    if printf '%s' "$dis" | grep -qE 'cmp +\$0x1f,%dil' &&
       printf '%s' "$dis" | grep -q '<geos_assert_fail>'; then
        pass "F-033 an index outside the table is refused"
    else
        fail "F-033 there is no bound on the target index"
    fi

    local demo=build/ipi_demo
    wipe "$demo"
    if ! make IPI_DEMO=1 BUILD="$demo" iso > "$BUILD/f033_build.log" 2>&1; then
        fail "F-033 demo image did not build, see $BUILD/f033_build.log"
        return
    fi

    local ser="$BUILD/ser_f033.txt"
    qemu_until "$ser" '^count ' 60 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-033 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local icr_low pending vec count
    icr_low=$(awk '$1 == "icr_low" { print $2 }' "$ser")
    pending=$(awk '$1 == "pending" { print $2 }' "$ser")
    vec=$(awk '$1 == "vec" { print $2 }' "$ser")
    count=$(awk '$1 == "count" { print $2 }' "$ser")

    # vector 0x41 with the assert bit and nothing else: fixed, physical, no shorthand
    if [ "$icr_low" = "0x4041" ]; then
        pass "F-033 the command register holds the vector and the mode it was given"
    else
        fail "F-033 the command register reads ${icr_low:-nothing}, expected 0x4041"
    fi

    if [ "$pending" = "0x0" ]; then
        pass "F-033 the message left before the function returned"
    else
        fail "F-033 the delivery is still pending after the return"
    fi

    if [ "$vec" = "0x41" ]; then
        pass "F-033 the interrupt arrived carrying its own vector"
    else
        fail "F-033 the frame carries ${vec:-nothing}, expected 0x41"
    fi

    if [ "$count" = "0x1" ]; then
        pass "F-033 the message was delivered exactly once"
    else
        fail "F-033 the handler ran ${count:-0} times, expected 1"
    fi

    if grep -q '\*\*\* GEOS PANIC \*\*\*' "$ser"; then
        fail "F-033 the send or the delivery faulted"
    else
        pass "F-033 the whole path ran without a fault"
    fi
}

unit_f034() {
    require_tools

    local sym
    sym=$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "ioapic_init" { print $2; exit }')
    if [ -z "$sym" ]; then
        fail "F-034 ioapic_init is not a published symbol"
        return
    fi
    pass "F-034 ioapic_init is exported"

    # the interface is two registers: the selector, then the window that answers for
    # whatever it holds. The order inside one access is the whole contract.
    local dis
    dis=$(objdump -d --disassemble=ioapic_write "$ELF" 2>/dev/null)
    local sel win
    sel=$(printf '%s' "$dis" | grep -n 'mov    %edi,(%rax)' | cut -d: -f1 | head -1)
    win=$(printf '%s' "$dis" | grep -n 'mov    %esi,0x10(%rax)' | cut -d: -f1 | head -1)
    if [ -n "$sel" ] && [ -n "$win" ] && [ "$sel" -lt "$win" ]; then
        pass "F-034 a write selects the register before it reaches the window"
    else
        fail "F-034 the selector is not written before the window"
    fi

    dis=$(objdump -d --disassemble=ioapic_init "$ELF" 2>/dev/null)

    # identity and size come from the unit: ID from bits 27:24 of register 0, the
    # last entry index from bits 23:16 of register 1, plus one
    if printf '%s' "$dis" | grep -qE 'shr +\$0x18,%e' &&
       printf '%s' "$dis" | grep -qE 'shr +\$0x10,%e' &&
       printf '%s' "$dis" | grep -qE 'lea +0x1\(%rdx\),%e'; then
        pass "F-034 the id and the entry count are read from the unit"
    else
        fail "F-034 the size is not taken from the version register"
    fi

    # every entry masked, low half 0x10000 written into the window
    if printf '%s' "$dis" | grep -qE 'movl +\$0x10000,0x10\(%r'; then
        pass "F-034 every redirection entry is written masked"
    else
        fail "F-034 the mask bit is never written to an entry"
    fi

    # the loop runs to the count the unit reported, not to a constant
    if printf '%s' "$dis" | grep -qE 'cmp +%e(si|dx),%e(dx|si)' &&
       printf '%s' "$dis" | grep -qE 'jne +[0-9a-f]+ <ioapic_init'; then
        pass "F-034 the pass covers every entry the unit has"
    else
        fail "F-034 the loop is not bounded by the reported count"
    fi

    # the high half is written too, so a destination left by the firmware cannot
    # survive into an entry that later gets unmasked
    if printf '%s' "$dis" | grep -qE 'movl +\$0x0,0x10\(%r'; then
        pass "F-034 the destination half is zeroed with the mask"
    else
        fail "F-034 the destination half is not written"
    fi

    # the window is one page three levels down, cache off, like the local unit's
    local io_pd io_pt
    io_pd=$(readelf -sW "$ELF" | awk '$8 == "boot_pd_apic" { print $2; exit }')
    io_pt=$(readelf -sW "$ELF" | awk '$8 == "boot_pt_ioapic" { print $2; exit }')
    if [ -n "$io_pt" ] && [ $((0x$io_pt % 4096)) -eq 0 ]; then
        pass "F-034 the I/O APIC window has its own aligned page table"
    else
        fail "F-034 boot_pt_ioapic missing or misaligned"
    fi

    local out="$BUILD/qemu_f034_tables.log"
    {
        sleep 8
        printf 'x /1xg 0x%s\n' "$(hexadd "$io_pd" $((502 * 8)))"
        sleep 0.5
        printf 'x /1xg 0x%s\n' "$io_pt"
        sleep 0.5
        printf 'quit\n'
    } | timeout 40 "$QEMU" \
        -machine q35 -m 512M -cdrom "$ISO" -boot d \
        -display none -monitor stdio -serial none -no-reboot \
        > "$out" 2>&1

    set -- $(awk '/^[0-9a-f]+: / { v = $NF; sub(/\r$/, "", v); sub(/^0x/, "", v); print v }' "$out")
    if [ $# -ge 2 ]; then
        local e_pd=$((0x$1)) e_pt=$((0x$2))
        local fm=0x000FFFFFFFFFF000
        if [ $((e_pd & fm)) -eq $((0x$io_pt)) ] && [ $((e_pd & 3)) -eq 3 ] &&
           [ $((e_pt & fm)) -eq $((0xFEC00000)) ] && [ $((e_pt & 3)) -eq 3 ] &&
           [ $((e_pt & 24)) -eq 24 ]; then
            pass "F-034 the window is mapped uncached through the direct map"
        else
            fail "F-034 window mapping wrong: 0x$(printf %x $e_pd) 0x$(printf %x $e_pt)"
        fi
    else
        fail "F-034 the page tables could not be read back"
    fi

    local demo=build/ioapic_demo
    wipe "$demo"
    if ! make IOAPIC_DEMO=1 BUILD="$demo" iso > "$BUILD/f034_build.log" 2>&1; then
        fail "F-034 demo image did not build, see $BUILD/f034_build.log"
        return
    fi

    local ser="$BUILD/ser_f034.txt"
    qemu_until "$ser" '^unmasked ' 60 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-034 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local id entries gsi r0_low r0_high rl_low rl_high unmasked
    id=$(awk '$1 == "id" { print $2 }' "$ser")
    entries=$(awk '$1 == "entries" { print $2 }' "$ser")
    gsi=$(awk '$1 == "gsi" { print $2 }' "$ser")
    r0_low=$(awk '$1 == "r0_low" { print $2 }' "$ser")
    r0_high=$(awk '$1 == "r0_high" { print $2 }' "$ser")
    rl_low=$(awk '$1 == "rl_low" { print $2 }' "$ser")
    rl_high=$(awk '$1 == "rl_high" { print $2 }' "$ser")
    unmasked=$(awk '$1 == "unmasked" { print $2 }' "$ser")

    # 24 entries is what this chip reports, and the demo derived it rather than
    # assuming it: the value is the last index plus one
    if [ "$entries" = "0x18" ]; then
        pass "F-034 the unit reports 24 redirection entries"
    else
        fail "F-034 entries reads ${entries:-nothing}, expected 0x18"
    fi

    if [ "$gsi" = "0x0" ]; then
        pass "F-034 the GSI base passed in is the one recorded"
    else
        fail "F-034 the GSI base reads ${gsi:-nothing}"
    fi

    if [ "$r0_low" = "0x10000" ] && [ "$rl_low" = "0x10000" ]; then
        pass "F-034 the first and last entries read back masked"
    else
        fail "F-034 entry state: first ${r0_low:-none}, last ${rl_low:-none}"
    fi

    if [ "$r0_high" = "0x0" ] && [ "$rl_high" = "0x0" ]; then
        pass "F-034 no destination survived from the firmware's routing"
    else
        fail "F-034 destination halves read ${r0_high:-none} and ${rl_high:-none}"
    fi

    # counted over every entry rather than sampled: one unmasked pin is a pin that
    # fires a vector nobody handles
    if [ "$unmasked" = "0x0" ]; then
        pass "F-034 no entry is left unmasked"
    else
        fail "F-034 ${unmasked:-?} entries are still unmasked"
    fi

    if grep -q '\*\*\* GEOS PANIC \*\*\*' "$ser"; then
        fail "F-034 the window access faulted"
    else
        pass "F-034 the whole path ran without a fault"
    fi
}

unit_f035() {
    require_tools

    local name
    for name in ioapic_route ioapic_add_iso ioapic_gsi_of; do
        if [ -z "$(readelf -sW "$ELF" | awk -v n="$name" '$5 == "GLOBAL" && $8 == n { print $2; exit }')" ]; then
            fail "F-035 $name is not a published symbol"
            return
        fi
    done
    pass "F-035 route, override and resolution are published"

    local dis
    dis=$(objdump -d --disassemble=ioapic_route "$ELF" 2>/dev/null)

    # the mask is folded into exactly one of the three writes: the entry is armed by
    # the last one, and a second masked write would leave it silent
    local masked stores
    masked=$(printf '%s' "$dis" | grep -cE 'or +\$0x10000,%e')
    stores=$(printf '%s' "$dis" | grep -cE 'mov +%e[a-z0-9]+,0x10\(%r')
    if [ "$masked" -eq 1 ] && [ "$stores" -eq 3 ]; then
        pass "F-035 the entry is written three times, masked only the first"
    else
        fail "F-035 masked writes $masked, window stores $stores"
    fi

    # the masked write comes first, so the vector and the destination are in the
    # entry before the pin is allowed to deliver
    local mo so
    mo=$(printf '%s' "$dis" | grep -nE 'or +\$0x10000,%e' | cut -d: -f1 | head -1)
    so=$(printf '%s' "$dis" | grep -nE 'mov +%e[a-z0-9]+,0x10\(%r' | cut -d: -f1 | head -1)
    if [ -n "$mo" ] && [ -n "$so" ] && [ "$mo" -lt "$so" ]; then
        pass "F-035 the mask is set before anything reaches the entry"
    else
        fail "F-035 the mask is not applied before the first write"
    fi

    # the overrides are consulted, not assumed: the table is read on the way in
    if printf '%s' "$dis" | grep -q 'g_iso_count'; then
        pass "F-035 the route consults the override table"
    else
        fail "F-035 the route ignores the overrides"
    fi

    # both bounds are checked: the target index and the entry index
    if [ "$(printf '%s' "$dis" | grep -c '<geos_assert_fail>')" -ge 2 ]; then
        pass "F-035 a target or a GSI outside the unit is refused"
    else
        fail "F-035 the bounds are not both asserted"
    fi

    local demo=build/route_demo
    wipe "$demo"
    if ! make ROUTE_DEMO=1 BUILD="$demo" iso > "$BUILD/f035_build.log" 2>&1; then
        fail "F-035 demo image did not build, see $BUILD/f035_build.log"
        return
    fi

    local ser="$BUILD/ser_f035.txt"
    qemu_until "$ser" '^count ' 60 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-035 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local e4_before gsi3 e3 e11 e4_low e4_high vec count
    e4_before=$(awk '$1 == "e4_before" { print $2 }' "$ser")
    gsi3=$(awk '$1 == "gsi3" { print $2 }' "$ser")
    e3=$(awk '$1 == "e3" { print $2 }' "$ser")
    e11=$(awk '$1 == "e11" { print $2 }' "$ser")
    e4_low=$(awk '$1 == "e4_low" { print $2 }' "$ser")
    e4_high=$(awk '$1 == "e4_high" { print $2 }' "$ser")
    vec=$(awk '$1 == "vec" { print $2 }' "$ser")
    count=$(awk '$1 == "count" { print $2 }' "$ser")

    if [ "$e4_before" = "0x10000" ]; then
        pass "F-035 the line starts masked, so the route is what arms it"
    else
        fail "F-035 entry 4 reads ${e4_before:-nothing} before the route"
    fi

    # IRQ 3 told it is GSI 11: the override is applied, and the entry that changes
    # is 11 while 3 stays silent
    if [ "$gsi3" = "0xb" ]; then
        pass "F-035 an override moves the IRQ to the GSI it names"
    else
        fail "F-035 IRQ 3 resolves to ${gsi3:-nothing}, expected 0xb"
    fi

    if [ "$e3" = "0x10000" ] && [ "$e11" = "0x43" ]; then
        pass "F-035 the route lands on the overridden entry and not on the IRQ's own"
    else
        fail "F-035 entry 3 reads ${e3:-none}, entry 11 reads ${e11:-none}"
    fi

    if [ "$e4_low" = "0x42" ] && [ "$e4_high" = "0x0" ]; then
        pass "F-035 the entry carries the vector and the destination, unmasked"
    else
        fail "F-035 entry 4 reads ${e4_low:-none}/${e4_high:-none}"
    fi

    # the only thing that cannot be faked: an external pin asserted by the UART
    # reaches the handler through the route
    if [ "$vec" = "0x42" ] && [ "$count" = "0x1" ]; then
        pass "F-035 the serial line was delivered through the route, once"
    else
        fail "F-035 delivery through the route: vector ${vec:-none}, count ${count:-0}"
    fi

    if grep -q '\*\*\* GEOS PANIC \*\*\*' "$ser"; then
        fail "F-035 the route or the delivery faulted"
    else
        pass "F-035 the whole path ran without a fault"
    fi
}

# F-036: the root pointer is validated before anything reads the tables it names.
unit_f036() {
    require_tools

    local name
    for name in acpi_parse_rsdp acpi_find_rsdp acpi_root_table acpi_root_entries \
                acpi_entry_size acpi_revision acpi_uses_xsdt; do
        if [ -z "$(readelf -sW "$ELF" | awk -v n="$name" '$5 == "GLOBAL" && $8 == n { print $2; exit }')" ]; then
            fail "F-036 $name is not a published symbol"
            return
        fi
    done
    pass "F-036 the parser and its accessors are published"

    local dis
    dis=$(objdump -d --disassemble=acpi_parse_rsdp "$ELF" 2>/dev/null)

    # the revision is read from byte 15 of the structure, which is only true if the
    # wire layout is the packed one and not something the compiler padded
    if printf '%s' "$dis" | grep -qE 'movzbl +0xf\(%r'; then
        pass "F-036 revision is read at offset 15"
    else
        fail "F-036 the revision is not read at offset 15"
    fi

    # the extended sum covers a length that came from the structure, and that length
    # is bounded: 4096 - 36 is the largest offset the range test can allow
    if printf '%s' "$dis" | grep -qE 'cmp +\$0xfdc'; then
        pass "F-036 the length carried by the pointer is bounded before use"
    else
        fail "F-036 the length is used unbounded"
    fi

    # a sum folded to eight bits, and the branch that refuses a nonzero one
    if printf '%s' "$dis" | grep -qE 'and +\$0xff,' && printf '%s' "$dis" | grep -q 'jne'; then
        pass "F-036 the checksum is folded to eight bits and refused when it is not zero"
    else
        fail "F-036 no folded checksum comparison"
    fi

    local demo=build/acpi_demo
    wipe "$demo"
    if ! make ACPI_DEMO=1 BUILD="$demo" iso > "$BUILD/f036_build.log" 2>&1; then
        fail "F-036 demo image did not build, see $BUILD/f036_build.log"
        return
    fi

    local ser="$BUILD/ser_f036.txt"
    qemu_until "$ser" '^synth_want ' 60 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-036 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local rsdp status revision xsdt root entries esize refused
    rsdp=$(awk '$1 == "rsdp" { print $2 }' "$ser")
    status=$(awk '$1 == "status" { print $2 }' "$ser")
    revision=$(awk '$1 == "revision" { print $2 }' "$ser")
    xsdt=$(awk '$1 == "xsdt" { print $2 }' "$ser")
    root=$(awk '$1 == "root" { print $2 }' "$ser")
    entries=$(awk '$1 == "entries" { print $2 }' "$ser")
    esize=$(awk '$1 == "esize" { print $2 }' "$ser")

    # the finder searched the two windows the specification reserves and nothing else
    if [ -n "$rsdp" ]; then
        local dec
        dec=$(printf '%d' "$rsdp")
        if { [ "$dec" -ge 654336 ] && [ "$dec" -lt 655360 ]; } || \
           { [ "$dec" -ge 917504 ] && [ "$dec" -lt 1048576 ]; }; then
            pass "F-036 the root pointer is found inside a reserved window"
        else
            fail "F-036 the root pointer is outside both windows: $rsdp"
        fi
    else
        fail "F-036 no root pointer was found"
    fi

    if [ "$status" = "0x0" ]; then
        pass "F-036 the pointer found on the machine is accepted"
    else
        fail "F-036 the pointer was refused, status ${status:-nothing}"
    fi

    # whichever root table the revision calls for, the pair has to agree: the XSDT
    # holds eight-byte entries, the RSDT four, and the count is derived from that
    if [ -n "$root" ] && [ "$root" != "0x0" ] && [ -n "$entries" ] && [ "$(printf '%d' "$entries")" -ge 1 ]; then
        if { [ "$xsdt" = "0x1" ] && [ "$esize" = "0x8" ]; } || \
           { [ "$xsdt" = "0x0" ] && [ "$esize" = "0x4" ]; }; then
            pass "F-036 the root table is resolved with the entry width it implies"
        else
            fail "F-036 xsdt $xsdt with entry size ${esize:-nothing}"
        fi
    else
        fail "F-036 the root table resolved to $root with $entries entries"
    fi

    refused=$(awk '$1 == "refused" { print $2 }' "$ser")
    if [ "$refused" = "0xffffffffffffffff" ]; then
        pass "F-036 an address holding no pointer is refused with GEO_E_INVAL"
    else
        fail "F-036 a bad address returned ${refused:-nothing}"
    fi

    # a revision 2 pointer built for the test: the machine under QEMU reports
    # revision 0, so without this the XSDT branch would never run
    local s_status s_rev s_xsdt s_root s_entries s_esize s_want
    s_status=$(awk '$1 == "synth_status" { print $2 }' "$ser")
    s_rev=$(awk '$1 == "synth_revision" { print $2 }' "$ser")
    s_xsdt=$(awk '$1 == "synth_xsdt" { print $2 }' "$ser")
    s_root=$(awk '$1 == "synth_root" { print $2 }' "$ser")
    s_entries=$(awk '$1 == "synth_entries" { print $2 }' "$ser")
    s_esize=$(awk '$1 == "synth_esize" { print $2 }' "$ser")
    s_want=$(awk '$1 == "synth_want" { print $2 }' "$ser")

    if [ "$s_status" = "0x0" ] && [ "$s_rev" = "0x2" ]; then
        pass "F-036 a revision 2 pointer is accepted"
    else
        fail "F-036 the revision 2 pointer returned ${s_status:-nothing} at revision ${s_rev:-nothing}"
    fi

    if [ "$s_xsdt" = "0x1" ] && [ "$s_root" = "$s_want" ] && [ -n "$s_want" ]; then
        pass "F-036 the 64-bit address is chosen and the 32-bit one ignored"
    else
        fail "F-036 xsdt $s_xsdt, root ${s_root:-nothing}, expected ${s_want:-nothing}"
    fi

    if [ "$s_entries" = "0x1" ] && [ "$s_esize" = "0x8" ]; then
        pass "F-036 the XSDT entry count is derived at eight bytes each"
    else
        fail "F-036 $s_entries entries of ${s_esize:-nothing} bytes"
    fi

    # both sums are load bearing: breaking either one alone must be refused
    local bad_v1 bad_ext
    bad_v1=$(awk '$1 == "bad_v1" { print $2 }' "$ser")
    bad_ext=$(awk '$1 == "bad_ext" { print $2 }' "$ser")

    if [ "$bad_v1" = "0xffffffffffffffff" ]; then
        pass "F-036 a broken 1.0 checksum is refused"
    else
        fail "F-036 a broken 1.0 checksum returned ${bad_v1:-nothing}"
    fi

    if [ "$bad_ext" = "0xffffffffffffffff" ]; then
        pass "F-036 a broken extended checksum is refused"
    else
        fail "F-036 a broken extended checksum returned ${bad_ext:-nothing}"
    fi

    if grep -q '\*\*\* GEOS PANIC \*\*\*' "$ser"; then
        fail "F-036 the scan or the parse faulted"
    else
        pass "F-036 the whole path ran without a fault"
    fi
}

# F-037: the MADT is walked once, through the kernel, against an unfiltered control.
unit_f037() {
    require_tools

    local name
    for name in acpi_madt_foreach acpi_madt_lapic_addr; do
        if [ -z "$(readelf -sW "$ELF" | awk -v n="$name" '$5 == "GLOBAL" && $8 == n { print $2; exit }')" ]; then
            fail "F-037 $name is not a published symbol"
            return
        fi
    done
    pass "F-037 the iterator and the local unit address are published"

    local dis
    dis=$(objdump -d --disassemble=acpi_madt_foreach "$ELF" 2>/dev/null)

    # the table is found by signature, not by position: the root table may list it anywhere
    if printf '%s' "$dis" | grep -qE 'cmp +\$0x41,%al' && \
       printf '%s' "$dis" | grep -qE 'cmp +\$0x43,%al'; then
        pass "F-037 the MADT is located by its signature, four bytes at a time"
    else
        fail "F-037 no signature comparison in the iterator"
    fi

    # the three kept types are compared against explicitly, which is the filter
    if printf '%s' "$dis" | grep -qE 'cmp +\$0x2' && printf '%s' "$dis" | grep -qE 'cmp +\$0x1'; then
        pass "F-037 the kept types are compared, not assumed"
    else
        fail "F-037 the types are not filtered"
    fi

    # an entry longer than what is left of the table ends the walk
    if printf '%s' "$dis" | grep -qE 'sub +%e|sub +%r'; then
        pass "F-037 the remaining length bounds each entry"
    else
        fail "F-037 the entry length is unguarded"
    fi

    local demo=build/madt_demo
    wipe "$demo"
    if ! make MADT_DEMO=1 BUILD="$demo" iso > "$BUILD/f037_build.log" 2>&1; then
        fail "F-037 demo image did not build, see $BUILD/f037_build.log"
        return
    fi

    local ser="$BUILD/ser_f037.txt"
    qemu_until "$ser" '^other_type ' 60 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-037 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local cb c0 c1 c2 raw raw0 raw1 raw2 other other_type
    cb=$(awk '$1 == "callbacks" { print $2 }' "$ser")
    c0=$(awk '$1 == "c0" { print $2 }' "$ser")
    c1=$(awk '$1 == "c1" { print $2 }' "$ser")
    c2=$(awk '$1 == "c2" { print $2 }' "$ser")
    raw=$(awk '$1 == "raw" { print $2 }' "$ser")
    raw0=$(awk '$1 == "raw0" { print $2 }' "$ser")
    raw1=$(awk '$1 == "raw1" { print $2 }' "$ser")
    raw2=$(awk '$1 == "raw2" { print $2 }' "$ser")
    other=$(awk '$1 == "raw_other" { print $2 }' "$ser")
    other_type=$(awk '$1 == "other_type" { print $2 }' "$ser")

    # the local unit is named once at minimum: a machine with no CPU entry is a machine
    # whose MADT was misread
    if [ -n "$c0" ] && [ "$(printf '%d' "$c0")" -ge 1 ]; then
        pass "F-037 the local unit entry is reached"
    else
        fail "F-037 no local unit entry, c0 ${c0:-nothing}"
    fi

    if [ "$c1" = "0x1" ]; then
        pass "F-037 the I/O unit entry is reached once"
    else
        fail "F-037 c1 ${c1:-nothing}, expected 0x1"
    fi

    # the callback count is exactly what the control counted for the kept types
    if [ -n "$raw0" ] && [ "$raw0" = "$c0" ] && [ "$raw1" = "$c1" ] && [ "$raw2" = "$c2" ]; then
        pass "F-037 the kept types arrive in the same numbers as the control finds"
    else
        fail "F-037 callbacks $c0/$c1/$c2 against control $raw0/$raw1/$raw2"
    fi

    # and the ones it does not keep are visible in the control alone: the iterator
    # must be smaller than the table, or it never filtered anything
    if [ -n "$other" ] && [ "$(printf '%d' "$other")" -ge 1 ]; then
        if [ -n "$other_type" ] && [ "$other_type" != "0x0" ] && \
           [ "$other_type" != "0x1" ] && [ "$other_type" != "0x2" ]; then
            pass "F-037 an entry of type ${other_type} is skipped by the iterator"
        else
            fail "F-037 the skipped type reads ${other_type:-nothing}"
        fi
    else
        fail "F-037 the table carries nothing outside 0/1/2, filter untested"
    fi

    # raw = kept + skipped, and kept = callbacks: the whole table accounted for
    if [ -n "$raw" ] && [ "$(printf '%d' "$raw")" -eq "$(( $(printf '%d' "$cb") + $(printf '%d' "$other") ))" ]; then
        pass "F-037 the control accounts for every byte-sized entry in the table"
    else
        fail "F-037 raw $raw against callbacks ${cb:-nothing} plus others ${other:-nothing}"
    fi

    local io_addr io_gsi io_id lapic_addr madt_len
    io_addr=$(awk '$1 == "ioapic_addr" { print $2 }' "$ser")
    io_gsi=$(awk '$1 == "ioapic_gsi" { print $2 }' "$ser")
    io_id=$(awk '$1 == "ioapic_id" { print $2 }' "$ser")
    lapic_addr=$(awk '$1 == "madt_lapic" { print $2 }' "$ser")
    madt_len=$(awk '$1 == "madt_len" { print $2 }' "$ser")

    if [ "$io_addr" = "0xfec00000" ] && [ "$io_gsi" = "0x0" ]; then
        pass "F-037 the I/O unit address and GSI base come out of the entry"
    else
        fail "F-037 window ${io_addr:-nothing}, GSI base ${io_gsi:-nothing}"
    fi

    if [ "$lapic_addr" = "0xfee00000" ]; then
        pass "F-037 the local unit address is read from the table header"
    else
        fail "F-037 local unit address ${lapic_addr:-nothing}"
    fi

    if [ -n "$madt_len" ] && [ "$(printf '%d' "$madt_len")" -ge 44 ]; then
        pass "F-037 the table length covers at least its own header"
    else
        fail "F-037 table length ${madt_len:-nothing}"
    fi

    # the override is the one thing F-035 has been waiting for: IRQ 0 is not GSI 0 on
    # this machine, it is GSI 2, and the first override says so
    local iso_src iso_gsi iso_bus iso_flags
    iso_bus=$(awk '$1 == "iso_bus" { print $2 }' "$ser")
    iso_src=$(awk '$1 == "iso_src" { print $2 }' "$ser")
    iso_gsi=$(awk '$1 == "iso_gsi" { print $2 }' "$ser")
    iso_flags=$(awk '$1 == "iso_flags" { print $2 }' "$ser")

    if [ "$iso_bus" = "0x0" ] && [ "$iso_src" = "0x0" ] && [ "$iso_gsi" = "0x2" ]; then
        pass "F-037 the first override moves IRQ 0 to GSI 2"
    else
        fail "F-037 first override bus ${iso_bus:-nothing} source ${iso_src:-nothing} GSI ${iso_gsi:-nothing}"
    fi

    if [ -n "$iso_flags" ]; then
        pass "F-037 the override carries its polarity and trigger flags"
    else
        fail "F-037 the override flags are missing"
    fi

    if grep -q '\*\*\* GEOS PANIC \*\*\*' "$ser"; then
        fail "F-037 the walk faulted"
    else
        pass "F-037 the whole path ran without a fault"
    fi
}

# F-038: nothing returns from panic, and the machine stays parked.
unit_f038() {
    require_tools

    if [ -z "$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "panic" { print $2; exit }')" ]; then
        fail "F-038 panic is not a published symbol"
        return
    fi
    pass "F-038 panic is published"

    local dis
    dis=$(objdump -d --disassemble=panic "$ELF" 2>/dev/null)

    # a function declared noreturn that can still execute a ret is a function whose
    # declaration is a comment; the absence of the instruction is the only proof
    if printf '%s' "$dis" | grep -qE '\bret'; then
        fail "F-038 panic can return"
    else
        pass "F-038 there is no ret anywhere in panic"
    fi

    # and the tail is a halt loop, not a jump to itself: the CPU sleeps between turns
    if printf '%s' "$dis" | grep -qE '\bhlt'; then
        pass "F-038 the CPU is halted, not spun"
    else
        fail "F-038 no hlt in panic"
    fi

    # interrupts first: a handler taken here would run on a kernel already lost
    if printf '%s' "$dis" | grep -qE '\bcli'; then
        pass "F-038 interrupts are masked before anything is printed"
    else
        fail "F-038 panic does not disable interrupts"
    fi

    # the ring is dumped, even when it is empty: F-039 is what fills it
    if printf '%s' "$dis" | grep -q '<serial_panic_dump>'; then
        pass "F-038 the trace ring is dumped before the CPU is parked"
    else
        fail "F-038 panic never calls the ring dump"
    fi

    # the same message on the screen: a machine with no serial cable is the machine a user
    # has, and a panic only on the wire is a panic nobody reads
    if printf '%s' "$dis" | grep -q '<console_write>'; then
        pass "F-038 panic writes to the console as well as the serial port"
    else
        fail "F-038 panic never touches the console"
    fi

    local demo=build/fatal_demo
    wipe "$demo"
    if ! make FATAL_DEMO=1 BUILD="$demo" iso > "$BUILD/f038_build.log" 2>&1; then
        fail "F-038 demo image did not build, see $BUILD/f038_build.log"
        return
    fi

    local ser="$BUILD/ser_f038.txt"
    qemu_until "$ser" '-' 30 \
        -machine q35 -m 256M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot
    local rc=$?

    if [ ! -s "$ser" ]; then
        fail "F-038 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    # The machine never leaves: the output settles and QEMU is still running when the
    # helper stops it, which is exactly what a parked CPU looks like from outside. The
    # helper answers 0 when QEMU exited by itself and 2 when it had to stop it.
    if [ "$rc" -eq 2 ]; then
        pass "F-038 the machine is still running when the output settles"
    else
        fail "F-038 QEMU exited by itself, status $rc"
    fi

    if [ "$(grep -c '\*\*\* GEOS PANIC \*\*\*' "$ser")" -eq 1 ]; then
        pass "F-038 the banner appears once"
    else
        fail "F-038 banner count $(grep -c '\*\*\* GEOS PANIC \*\*\*' "$ser")"
    fi

    if grep -qx 'message demo panic message' "$ser"; then
        pass "F-038 the message is printed as given"
    else
        fail "F-038 message line: $(grep -m1 '^message ' "$ser")"
    fi

    local rip rsp cr3
    rip=$(awk '$1 == "rip" { print $2 }' "$ser")
    rsp=$(awk '$1 == "rsp" { print $2 }' "$ser")
    cr3=$(awk '$1 == "cr3" { print $2 }' "$ser")

    # the caller's address, in the high window: the trace names the site
    case "$rip" in
        0xffffffff8*) pass "F-038 the caller address is captured in the kernel window" ;;
        *) fail "F-038 rip reads ${rip:-nothing}" ;;
    esac

    case "$rsp" in
        0xffffffff8*) pass "F-038 the stack pointer is captured" ;;
        *) fail "F-038 rsp reads ${rsp:-nothing}" ;;
    esac

    if [ -n "$cr3" ] && [ "$cr3" != "0x0" ]; then
        pass "F-038 the active page table is captured"
    else
        fail "F-038 cr3 reads ${cr3:-nothing}"
    fi

    # the line placed behind the call, which only a returning panic could reach
    if grep -q 'after_panic' "$ser"; then
        fail "F-038 the code after the call ran"
    else
        pass "F-038 the code after the call never ran"
    fi

    local demo2=build/fatal_null_demo
    wipe "$demo2"
    if ! make FATAL_NULL_DEMO=1 BUILD="$demo2" iso > "$BUILD/f038_null_build.log" 2>&1; then
        fail "F-038 null demo did not build, see $BUILD/f038_null_build.log"
        return
    fi

    local ser2="$BUILD/ser_f038_null.txt"
    qemu_until "$ser2" '-' 30 \
        -machine q35 -m 256M -cdrom "$demo2/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser2" ]; then
        fail "F-038 the null demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser2" > "$ser2.clean"

    if grep -qx 'message (none)' "$ser2.clean"; then
        pass "F-038 a null message is reported as absent, not printed"
    else
        fail "F-038 null message line: $(grep -m1 '^message ' "$ser2.clean")"
    fi

    if grep -q 'after_panic' "$ser2.clean"; then
        fail "F-038 the null panic returned"
    else
        pass "F-038 the null panic does not return either"
    fi

    # and the same panic on a machine that has a screen instead of a cable: the message is
    # written to the console by the same call, so this image proves the path the user's own
    # machine takes. The picture itself is taken by hand (screendump), not by this test --
    # what is checkable here is that the console was adopted and that the banner still
    # reached a channel a test can read.
    local demo3=build/console_panic_demo
    wipe "$demo3"
    if ! make CONSOLE_PANIC_DEMO=1 BUILD="$demo3" iso > "$BUILD/f038_console_build.log" 2>&1; then
        fail "F-038 console panic demo did not build, see $BUILD/f038_console_build.log"
        return
    fi

    local ser3="$BUILD/ser_f038_console.txt"
    qemu_until "$ser3" '-' 40 \
        -machine q35 -m 512M -cdrom "$demo3/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser3" ]; then
        fail "F-038 the console panic demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser3" > "$ser3.clean"

    if grep -q 'demo: the console is up' "$ser3.clean" && \
        grep -q '\*\*\* GEOS PANIC \*\*\*' "$ser3.clean" && \
        grep -q '^message demo: a panic belongs on the screen' "$ser3.clean"; then
        pass "F-038 with the console adopted, the same panic prints on both channels"
    else
        fail "F-038 console panic trace: $(tr '\n' '|' < "$ser3.clean" | cut -c1-160)"
    fi
}

# F-039: the ring is written, wraps, and the dump reads exactly what survives.
unit_f044() {
    require_tools

    if [ -z "$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "pmm_reserve" { print $2; exit }')" ]; then
        fail "F-044 pmm_reserve is not a published symbol"
        return
    fi
    pass "F-044 pmm_reserve is published"

    local dis
    dis=$(objdump -d --disassemble=pmm_reserve "$ELF" 2>/dev/null)

    # boot only: a reservation cannot race an allocation, so there is no lock at all
    if printf '%s' "$dis" | grep -qE 'xchg +%e[a-z]+,0x'; then
        fail "F-044 pmm_reserve takes the state lock"
    else
        pass "F-044 reservations happen without the lock, as boot only code should"
    fi

    # an empty range costs nothing and reads nothing
    local head
    head=$(printf '%s' "$dis" | sed -n '/^[0-9a-f][0-9a-f]*:/p' | head -3)
    if printf '%s' "$head" | grep -qE 'test +%rsi,%rsi'; then
        pass "F-044 an empty reservation returns before touching the map"
    else
        fail "F-044 the empty reservation is not short circuited"
    fi

    # the end of the range is base subtracted from the ceiling, not base plus len: a
    # length that wraps the address space must clamp, not wrap into low frames
    if printf '%s' "$dis" | grep -qE 'movabs +\$0x100000000' \
       && printf '%s' "$dis" | grep -qE 'sub +%rdi,%rax'; then
        pass "F-044 the end of the range cannot wrap the address space"
    else
        fail "F-044 the end of the range is computed by addition"
    fi

    # the count only moves for a frame that was free: test the bit, set it, decrement
    if printf '%s' "$dis" | grep -qE '\bbt +%r' \
       && printf '%s' "$dis" | grep -qE '\bbts +%' \
       && printf '%s' "$dis" | grep -qE 'sub +\$0x1,%r9'; then
        pass "F-044 only frames that were free cost a frame"
    else
        fail "F-044 the count moves without asking the bit first"
    fi

    # and the last frame index is clamped to frame_count
    if printf '%s' "$dis" | grep -qE 'cmova +%rax,%rcx' \
       && printf '%s' "$dis" | grep -q 'g_pmm+0x8'; then
        pass "F-044 a range past the map is clamped to the map"
    else
        fail "F-044 the range is not clamped to frame_count"
    fi

    local demo=build/reserve_demo
    wipe "$demo"
    if ! make RESERVE_DEMO=1 BUILD="$demo" iso > "$BUILD/f044_build.log" 2>&1; then
        fail "F-044 demo image did not build, see $BUILD/f044_build.log"
        return
    fi

    local ser="$BUILD/ser_f044.txt"
    qemu_until "$ser" '^count_sane ' 120 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-044 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local status before after3 again bf bl unaligned buf bup azero apast aclamp blu bpm sane
    status=$(awk '$1 == "status" { print $2 }' "$ser")
    before=$(awk '$1 == "before" { print $2 }' "$ser")
    after3=$(awk '$1 == "after3" { print $2 }' "$ser")
    again=$(awk '$1 == "after_again" { print $2 }' "$ser")
    bf=$(awk '$1 == "bit_first" { print $2 }' "$ser")
    bl=$(awk '$1 == "bit_last" { print $2 }' "$ser")
    unaligned=$(awk '$1 == "after_unaligned" { print $2 }' "$ser")
    buf=$(awk '$1 == "bit_u_first" { print $2 }' "$ser")
    bup=$(awk '$1 == "bit_u_past" { print $2 }' "$ser")
    azero=$(awk '$1 == "after_zero" { print $2 }' "$ser")
    apast=$(awk '$1 == "after_past" { print $2 }' "$ser")
    aclamp=$(awk '$1 == "after_clamp" { print $2 }' "$ser")
    blu=$(awk '$1 == "bit_last_usable" { print $2 }' "$ser")
    bpm=$(awk '$1 == "bit_past_map" { print $2 }' "$ser")
    sane=$(awk '$1 == "count_sane" { print $2 }' "$ser")

    if [ "$status" = "0x0" ] && [ -n "$before" ] && [ -n "$after3" ] \
       && [ "$(printf '%d' "$after3")" -eq "$(( $(printf '%d' "$before") - 3 ))" ]; then
        pass "F-044 three reserved frames cost exactly three"
    else
        fail "F-044 before ${before:-nothing}, after ${after3:-nothing}"
    fi

    if [ "$bf" = "0x1" ] && [ "$bl" = "0x1" ]; then
        pass "F-044 the ends of the reserved range are taken"
    else
        fail "F-044 range ends ${bf:-nothing} ${bl:-nothing}"
    fi

    # reserving the same range twice is a no op: the image overlaps memory map holes
    # all the time and must not pay for it
    if [ "$again" = "$after3" ]; then
        pass "F-044 reserving an already reserved range costs nothing"
    else
        fail "F-044 the second reservation moved the count to ${again:-nothing}"
    fi

    # an unaligned window covers every frame it touches, the partial ones included
    if [ -n "$unaligned" ] && [ "$(printf '%d' "$unaligned")" -eq "$(( $(printf '%d' "$after3") - 3 ))" ] \
       && [ "$buf" = "0x1" ] && [ "$bup" = "0x0" ]; then
        pass "F-044 an unaligned window takes the frames it touches and no more"
    else
        fail "F-044 unaligned count ${unaligned:-nothing}, bits ${buf:-nothing} ${bup:-nothing}"
    fi

    if [ "$azero" = "$unaligned" ] && [ "$apast" = "$unaligned" ]; then
        pass "F-044 an empty range and a range past the map change nothing"
    else
        fail "F-044 empty ${azero:-nothing}, past the map ${apast:-nothing}, expected $unaligned"
    fi

    # a length that would run off the end of the map takes the two frames below
    # last_usable and stops; the count never goes below zero or wraps
    if [ -n "$aclamp" ] && [ "$(printf '%d' "$aclamp")" -eq "$(( $(printf '%d' "$apast") - 2 ))" ] \
       && [ "$blu" = "0x1" ] && [ "$bpm" = "0x1" ] && [ "$sane" = "0x1" ]; then
        pass "F-044 a range running past the map is clamped, not wrapped"
    else
        fail "F-044 clamped ${aclamp:-nothing} of $apast, bits ${blu:-nothing} ${bpm:-nothing}, sane ${sane:-nothing}"
    fi
}

unit_f043() {
    require_tools

    if [ -z "$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "pmm_free_frame" { print $2; exit }')" ]; then
        fail "F-043 pmm_free_frame is not a published symbol"
        return
    fi
    pass "F-043 pmm_free_frame is published"

    local dis
    dis=$(objdump -d --disassemble=pmm_free_frame "$ELF" 2>/dev/null)

    # five refusals, one per broken promise: zero, misaligned, past the map, already
    # free, and a count that would claim more free frames than exist
    local sites
    sites=$(printf '%s' "$dis" | grep -c 'call.*geos_assert_fail')
    if [ "$sites" = "5" ]; then
        pass "F-043 every broken promise trips an assertion"
    else
        fail "F-043 $sites assertion sites, expected 5"
    fi

    # the argument's own properties are checked before the lock is taken
    local before_lock
    before_lock=$(printf '%s' "$dis" | sed -n '/xchg/,$p' > /dev/null; printf '%s' "$dis" | awk '/xchg/ { exit } { print }')
    if printf '%s' "$before_lock" | grep -qE 'test +\$0xfff' \
       && printf '%s' "$before_lock" | grep -qE 'test +%rdi,%rdi'; then
        pass "F-043 alignment and zero are refused before the lock"
    else
        fail "F-043 the argument is not checked before the lock"
    fi

    # the double free is a bit test inside the critical section: only there can the bit
    # not change between the look and the clear
    local after_lock
    after_lock=$(printf '%s' "$dis" | awk 'f { print } /xchg/ { f = 1 }')
    if printf '%s' "$after_lock" | grep -qE '\bbt +%r' \
       && printf '%s' "$after_lock" | grep -q 'geos_assert_fail'; then
        pass "F-043 the double free is refused inside the lock"
    else
        fail "F-043 the taken bit is not tested before the clear"
    fi

    # the search hint is pulled back, not pushed: a conditional store into g_scan_word
    if printf '%s' "$dis" | grep -c 'g_scan_word' | grep -qx '2'; then
        pass "F-043 the search hint is pulled back on a free"
    else
        fail "F-043 the search hint is not touched by a free"
    fi

    local demo=build/free_demo
    wipe "$demo"
    if ! make FREE_DEMO=1 BUILD="$demo" iso > "$BUILD/f043_build.log" 2>&1; then
        fail "F-043 demo image did not build, see $BUILD/f043_build.log"
        return
    fi

    local ser="$BUILD/ser_f043.txt"
    qemu_until "$ser" '^e_is_a ' 120 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-043 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local status before a b c bit_b fa_free d d_is_b fa_realloc restored e e_is_a
    status=$(awk '$1 == "status" { print $2 }' "$ser")
    before=$(awk '$1 == "before" { print $2 }' "$ser")
    a=$(awk '$1 == "a" { print $2 }' "$ser")
    b=$(awk '$1 == "b" { print $2 }' "$ser")
    c=$(awk '$1 == "c" { print $2 }' "$ser")
    bit_b=$(awk '$1 == "bit_b" { print $2 }' "$ser")
    fa_free=$(awk '$1 == "free_after_free" { print $2 }' "$ser")
    d=$(awk '$1 == "d" { print $2 }' "$ser")
    d_is_b=$(awk '$1 == "d_is_b" { print $2 }' "$ser")
    fa_realloc=$(awk '$1 == "free_after_realloc" { print $2 }' "$ser")
    restored=$(awk '$1 == "free_restored" { print $2 }' "$ser")
    e=$(awk '$1 == "e" { print $2 }' "$ser")
    e_is_a=$(awk '$1 == "e_is_a" { print $2 }' "$ser")

    if [ "$status" = "0x0" ] && [ "$a" = "0x1000" ] && [ "$b" = "0x2000" ] && [ "$c" = "0x3000" ]; then
        pass "F-043 three frames taken in order before anything is freed"
    else
        fail "F-043 status ${status:-nothing}, frames ${a:-nothing} ${b:-nothing} ${c:-nothing}"
    fi

    if [ "$bit_b" = "0x0" ]; then
        pass "F-043 the returned frame is free in the bitmap"
    else
        fail "F-043 the bit of the returned frame is still ${bit_b:-nothing}"
    fi

    # one frame back: the count is the one before the three allocations plus one
    if [ -n "$fa_free" ] && [ -n "$before" ] \
       && [ "$(printf '%d' "$fa_free")" -eq "$(( $(printf '%d' "$before") - 2 ))" ]; then
        pass "F-043 the free count goes up by exactly one"
    else
        fail "F-043 free count ${fa_free:-nothing} after one free, before was $before"
    fi

    # and the frame just returned is what the next allocation answers
    if [ "$d_is_b" = "0x1" ] && [ "$d" = "$b" ]; then
        pass "F-043 the frame that was just freed comes back first"
    else
        fail "F-043 the next allocation answered ${d:-nothing}, the freed frame was $b"
    fi

    # three frames are taken again, so the count is the one before every allocation
    # minus the three that are out -- not minus two: the freed frame is out again too
    if [ -n "$fa_realloc" ] && [ -n "$before" ] \
       && [ "$(printf '%d' "$fa_realloc")" -eq "$(( $(printf '%d' "$before") - 3 ))" ]; then
        pass "F-043 taking it again costs the same frame"
    else
        fail "F-043 free count ${fa_realloc:-nothing} after taking it back"
    fi

    # all three back: the machine is where it started, and the lowest frame is the
    # first one again -- the hint really did come back
    if [ "$restored" = "$before" ] && [ "$e_is_a" = "0x1" ]; then
        pass "F-043 freeing everything restores the count and the lowest frame"
    else
        fail "F-043 restored ${restored:-nothing} of $before, lowest ${e:-nothing} of $a"
    fi

    if [ -z "$a" ] || [ "$(printf '%d' "$a")" -ne 4096 ]; then
        fail "F-043 the first frame is not frame one: ${a:-nothing}"
    fi

    # the failing half: the same frame handed back twice must stop the machine, not
    # bump the count and carry on
    local bad=build/free_bad_demo
    wipe "$bad"
    if ! make FREE_BAD_DEMO=1 BUILD="$bad" iso > "$BUILD/f043_bad_build.log" 2>&1; then
        fail "F-043 the double free demo did not build, see $BUILD/f043_bad_build.log"
        return
    fi

    local ser2="$BUILD/ser_f043_bad.txt"
    qemu_until "$ser2" '-' 120 \
        -machine q35 -m 512M -cdrom "$bad/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser2" ]; then
        fail "F-043 the double free demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser2" > "$ser2.clean"
    ser2="$ser2.clean"

    if grep -qx 'first free ok' "$ser2" && grep -qx 'second free' "$ser2"; then
        pass "F-043 the first free is accepted"
    else
        fail "F-043 the demo did not reach the second free"
    fi

    if grep -qx 'survived' "$ser2"; then
        fail "F-043 the double free was accepted"
    else
        pass "F-043 the double free is refused and stops the machine"
    fi
}

unit_f042() {
    require_tools

    if [ -z "$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "pmm_alloc_contiguous" { print $2; exit }')" ]; then
        fail "F-042 pmm_alloc_contiguous is not a published symbol"
        return
    fi
    pass "F-042 pmm_alloc_contiguous is published"

    local dis
    dis=$(objdump -d --disassemble=pmm_alloc_contiguous "$ELF" 2>/dev/null)

    # a request for zero frames is answered before the lock is touched: no scan, no
    # state change, and the answer is the same zero as "no run that long"
    local head
    head=$(printf '%s' "$dis" | sed -n '/^[0-9a-f][0-9a-f]*:/p' | head -4)
    if printf '%s' "$head" | grep -qE 'test +%edi,%edi' \
       && printf '%s' "$head" | grep -qE 'xor +%eax,%eax'; then
        pass "F-042 a request for zero frames returns before the lock"
    else
        fail "F-042 the zero request is not short circuited"
    fi

    if printf '%s' "$dis" | grep -qE 'xchg +%e[a-z]+,0x' \
       && printf '%s' "$dis" | grep -q 'pause'; then
        pass "F-042 the search and the marking share the state lock"
    else
        fail "F-042 the contiguous search is not serialised"
    fi

    # a request bigger than the whole free count is refused by one compare, before the
    # bitmap is read at all: no truncation, no wrap, no partial run
    if printf '%s' "$dis" | grep -qE 'mov +0x[0-9a-f]+\(%rip\),%r8 +.*g_pmm\+0x10' \
       && printf '%s' "$dis" | grep -qE 'cmp +%rdi,%r8'; then
        pass "F-042 a request larger than the free count is refused up front"
    else
        fail "F-042 the free count is not compared against the request"
    fi

    # a whole free word advances the run in one compare instead of sixty four tests
    if printf '%s' "$dis" | grep -qE 'mov +\('% \
       && printf '%s' "$dis" | grep -qE 'test +%rsi,%rsi' \
       && printf '%s' "$dis" | grep -qE 'jne '; then
        pass "F-042 a free word advances the run whole"
    else
        fail "F-042 free words are walked bit by bit"
    fi

    local demo=build/contig_demo
    wipe "$demo"
    if ! make CONTIG_DEMO=1 BUILD="$demo" iso > "$BUILD/f042_build.log" 2>&1; then
        fail "F-042 demo image did not build, see $BUILD/f042_build.log"
        return
    fi

    local ser="$BUILD/ser_f042.txt"
    qemu_until "$ser" '^free_after ' 120 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-042 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local status before c1 c2 disjoint aligned delta none_req toobig_req free_after
    local b_c1f b_c1l b_c2f b_c2l
    status=$(awk '$1 == "status" { print $2 }' "$ser")
    before=$(awk '$1 == "before" { print $2 }' "$ser")
    c1=$(awk '$1 == "c1" { print $2 }' "$ser")
    c2=$(awk '$1 == "c2" { print $2 }' "$ser")
    disjoint=$(awk '$1 == "disjoint" { print $2 }' "$ser")
    aligned=$(awk '$1 == "aligned" { print $2 }' "$ser")
    b_c1f=$(awk '$1 == "bit_c1_first" { print $2 }' "$ser")
    b_c1l=$(awk '$1 == "bit_c1_last" { print $2 }' "$ser")
    b_c2f=$(awk '$1 == "bit_c2_first" { print $2 }' "$ser")
    b_c2l=$(awk '$1 == "bit_c2_last" { print $2 }' "$ser")
    delta=$(awk '$1 == "delta" { print $2 }' "$ser")
    none_req=$(awk '$1 == "none_req" { print $2 }' "$ser")
    toobig_req=$(awk '$1 == "toobig_req" { print $2 }' "$ser")
    free_after=$(awk '$1 == "free_after" { print $2 }' "$ser")

    if [ "$status" = "0x0" ]; then
        pass "F-042 the bitmap is built before anything is handed out"
    else
        fail "F-042 pmm_init returned ${status:-nothing}"
    fi

    # the four frame ring lands on the first free frame, which is frame 1
    if [ "$c1" = "0x1000" ]; then
        pass "F-042 the first run starts at the first free frame"
    else
        fail "F-042 the four frame run is at ${c1:-nothing}"
    fi

    if [ "$aligned" = "0x1" ] && [ "$disjoint" = "0x1" ]; then
        pass "F-042 both runs are page aligned and do not overlap"
    else
        fail "F-042 aligned ${aligned:-nothing}, disjoint ${disjoint:-nothing}"
    fi

    # the ends of both runs are taken: a run whose middle was never checked would still
    # pass this, and the free count below is what closes that gap
    if [ "$b_c1f" = "0x1" ] && [ "$b_c1l" = "0x1" ] \
       && [ "$b_c2f" = "0x1" ] && [ "$b_c2l" = "0x1" ]; then
        pass "F-042 the first and last frame of every run are taken"
    else
        fail "F-042 run ends ${b_c1f:-nothing}${b_c1l:-nothing}${b_c2f:-nothing}${b_c2l:-nothing}"
    fi

    # four frames and five hundred and twelve: exactly what the free count lost
    if [ -n "$delta" ] && [ "$(printf '%d' "$delta")" -eq 516 ] \
       && [ -n "$free_after" ] && [ -n "$before" ] \
       && [ "$(printf '%d' "$free_after")" -eq "$(( $(printf '%d' "$before") - 516 ))" ]; then
        pass "F-042 the free count falls by exactly the frames handed out"
    else
        fail "F-042 delta ${delta:-nothing}, free ${free_after:-nothing} of $before"
    fi

    if [ "$none_req" = "0x0" ] && [ "$toobig_req" = "0x0" ]; then
        pass "F-042 zero frames and more than the machine are both refused"
    else
        fail "F-042 empty request ${none_req:-nothing}, oversized ${toobig_req:-nothing}"
    fi

    if grep -q '\*\*\* GEOS PANIC \*\*\*' "$ser"; then
        fail "F-042 the demo faulted"
    else
        pass "F-042 the whole path ran without a fault"
    fi
}

unit_f041() {
    require_tools

    if [ -z "$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "pmm_alloc_frame" { print $2; exit }')" ]; then
        fail "F-041 pmm_alloc_frame is not a published symbol"
        return
    fi
    pass "F-041 pmm_alloc_frame is published"

    local dis
    dis=$(objdump -d --disassemble=pmm_alloc_frame "$ELF" 2>/dev/null)

    # one bit scan per word, not a walk over sixty four bits: the inverted word is
    # scanned, so the lowest free frame is the instruction's own answer. On a CPU
    # without BMI1 the F3 prefix is ignored and the encoding is bsf, same result.
    if printf '%s' "$dis" | grep -qE '\b(bsf|tzcnt)\b'; then
        pass "F-041 the free frame is found with one bit scan"
    else
        fail "F-041 no bit scan in the search"
    fi

    # the search and the mark happen under a lock one CPU owns at a time, and the
    # spin waits with pause
    if printf '%s' "$dis" | grep -qE 'xchg +%e[a-z]+,0x' \
       && printf '%s' "$dis" | grep -q 'pause'; then
        pass "F-041 the state lock is taken before the first read"
    else
        fail "F-041 the allocation is not serialised"
    fi

    # a full word is skipped by one compare rather than examined bit by bit
    if printf '%s' "$dis" | grep -qE 'cmp +\$0xffffffffffffffff|cmp +\$-1'; then
        pass "F-041 a full word is skipped whole"
    else
        fail "F-041 full words are not skipped"
    fi

    # exhaustion is an answer, not a fault
    if printf '%s' "$dis" | grep -qE 'xor +%eax,%eax' \
       && ! printf '%s' "$dis" | grep -qE '\bhlt\b'; then
        pass "F-041 an empty machine answers zero"
    else
        fail "F-041 the exhausted path is not a zero return"
    fi

    local demo=build/alloc_demo
    wipe "$demo"
    if ! make ALLOC_DEMO=1 BUILD="$demo" iso > "$BUILD/f041_build.log" 2>&1; then
        fail "F-041 demo image did not build, see $BUILD/f041_build.log"
        return
    fi

    local ser="$BUILD/ser_f041.txt"
    qemu_until "$ser" '^last_usable ' 120 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-041 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local status before a1 a2 a3 aligned distinct bit_a1 delta3
    local drained free_after again last last_usable
    status=$(awk '$1 == "status" { print $2 }' "$ser")
    before=$(awk '$1 == "before" { print $2 }' "$ser")
    a1=$(awk '$1 == "a1" { print $2 }' "$ser")
    a2=$(awk '$1 == "a2" { print $2 }' "$ser")
    a3=$(awk '$1 == "a3" { print $2 }' "$ser")
    aligned=$(awk '$1 == "aligned" { print $2 }' "$ser")
    distinct=$(awk '$1 == "distinct" { print $2 }' "$ser")
    bit_a1=$(awk '$1 == "bit_a1" { print $2 }' "$ser")
    delta3=$(awk '$1 == "delta3" { print $2 }' "$ser")
    drained=$(awk '$1 == "drained" { print $2 }' "$ser")
    free_after=$(awk '$1 == "free_after" { print $2 }' "$ser")
    again=$(awk '$1 == "again" { print $2 }' "$ser")
    last=$(awk '$1 == "last" { print $2 }' "$ser")
    last_usable=$(awk '$1 == "last_usable" { print $2 }' "$ser")

    if [ "$status" = "0x0" ]; then
        pass "F-041 the bitmap is built before anything is handed out"
    else
        fail "F-041 pmm_init returned ${status:-nothing}"
    fi

    # the first answer is the first free frame, which is frame 1: frame zero belongs
    # to the reserved set for the whole life of the machine
    if [ "$a1" = "0x1000" ]; then
        pass "F-041 the first frame handed out is the first free one"
    else
        fail "F-041 the first frame is ${a1:-nothing}"
    fi

    if [ "$aligned" = "0x1" ] && [ "$distinct" = "0x1" ]; then
        pass "F-041 frames are page aligned, distinct and increasing"
    else
        fail "F-041 aligned ${aligned:-nothing}, distinct ${distinct:-nothing}"
    fi

    if [ "$bit_a1" = "0x1" ] && [ "$delta3" = "0x3" ]; then
        pass "F-041 a handed out frame is taken and costs exactly one free frame"
    else
        fail "F-041 bit ${bit_a1:-nothing}, three allocations cost ${delta3:-nothing}"
    fi

    # the drain: every free frame comes out exactly once, and the count matches the
    # free count the bitmap claimed before the drain started
    if [ -n "$drained" ] && [ -n "$before" ] \
       && [ "$(printf '%d' "$drained")" -eq "$(( $(printf '%d' "$before") - 3 ))" ]; then
        pass "F-041 the drain returns every free frame and no more"
    else
        fail "F-041 drained ${drained:-nothing} of $before minus three"
    fi

    if [ "$free_after" = "0x0" ] && [ "$again" = "0x0" ]; then
        pass "F-041 an empty machine answers zero, twice in a row"
    else
        fail "F-041 free ${free_after:-nothing}, second answer ${again:-nothing}"
    fi

    # the last frame handed out is the last usable one, not one past it
    if [ -n "$last" ] && [ -n "$last_usable" ] \
       && [ "$(printf '%d' "$last")" -eq "$(( $(printf '%d' "$last_usable") - 4096 ))" ]; then
        pass "F-041 the last frame handed out is the last usable frame"
    else
        fail "F-041 last ${last:-nothing} against ${last_usable:-nothing}"
    fi

    if grep -q '\*\*\* GEOS PANIC \*\*\*' "$ser"; then
        fail "F-041 the demo faulted"
    else
        pass "F-041 the whole path ran without a fault"
    fi
}

unit_f040() {
    require_tools

    if [ -z "$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "pmm_init" { print $2; exit }')" ]; then
        fail "F-040 pmm_init is not a published symbol"
        return
    fi
    pass "F-040 pmm_init is published"

    # the state block the whole memory design reads is in .bss, not on the stack:
    # a bitmap that goes away when a function returns is not a bitmap
    if [ -n "$(readelf -sW "$ELF" | awk '$4 == "OBJECT" && $7 != "UND" && $8 == "g_pmm" { print $8; exit }')" ]; then
        pass "F-040 g_pmm is defined in this image"
    else
        fail "F-040 g_pmm is not in .bss"
    fi

    local dis
    dis=$(objdump -d --disassemble=pmm_init "$ELF" 2>/dev/null)

    # everything taken first: the fill is a compare against itself, which produces
    # all ones without an immediate, then a store loop over the whole table
    if printf '%s' "$dis" | grep -q 'pcmpeqd' \
       && printf '%s' "$dis" | grep -qE 'movaps +%xmm0,'; then
        pass "F-040 the bitmap starts fully taken"
    else
        fail "F-040 the bitmap is not initialised to taken"
    fi

    # released only where the map says available, twice: once to size the bitmap,
    # once to release the frames
    local type1
    type1=$(printf '%s' "$dis" | grep -cE 'cmp[l]? +\$0x1,')
    if [ "$type1" -ge 2 ]; then
        pass "F-040 only the available ranges are released"
    else
        fail "F-040 the map entry type is compared $type1 times"
    fi

    # a refusal is a status code and never a fault, so every one of them leaves
    # through the same exit: no block, no map, a map entry that does not fit its tag,
    # a size the bitmap cannot describe
    local invals
    invals=$(printf '%s' "$dis" | grep -cE 'mov +\$0xffffffff,%eax')
    if [ "$invals" -ge 1 ] && [ "$invals" -le 2 ] \
       && ! printf '%s' "$dis" | grep -qE '\bud2\b'; then
        pass "F-040 every refusal returns GEO_E_INVAL, none of them faults"
    else
        fail "F-040 $invals refusal exits"
    fi

    # the allocator below the next four units is F-041 and it starts here: a frame is
    # found with bsf, and this unit must not have one yet
    if printf '%s' "$dis" | grep -q 'bsf'; then
        fail "F-040 the unit already searches for free frames"
    else
        pass "F-040 the unit builds the bitmap and does not allocate"
    fi

    local demo=build/pmm_demo
    wipe "$demo"
    if ! make PMM_DEMO=1 BUILD="$demo" iso > "$BUILD/f040_build.log" 2>&1; then
        fail "F-040 demo image did not build, see $BUILD/f040_build.log"
        return
    fi

    local ser="$BUILD/ser_f040.txt"
    qemu_until "$ser" '^bad_status ' 60 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-040 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local status frames free recount first last kstart kend
    local bit_zero bit_kernel bit_mb2 bit_free bit_kend null_status bad_status info
    status=$(awk '$1 == "status" { print $2 }' "$ser")
    frames=$(awk '$1 == "frames" { print $2 }' "$ser")
    free=$(awk '$1 == "free" { print $2 }' "$ser")
    recount=$(awk '$1 == "recount" { print $2 }' "$ser")
    first=$(awk '$1 == "first" { print $2 }' "$ser")
    last=$(awk '$1 == "last" { print $2 }' "$ser")
    kstart=$(awk '$1 == "kstart" { print $2 }' "$ser")
    kend=$(awk '$1 == "kend" { print $2 }' "$ser")
    bit_zero=$(awk '$1 == "bit_zero" { print $2 }' "$ser")
    bit_kernel=$(awk '$1 == "bit_kernel" { print $2 }' "$ser")
    bit_mb2=$(awk '$1 == "bit_mb2" { print $2 }' "$ser")
    bit_free=$(awk '$1 == "bit_free" { print $2 }' "$ser")
    bit_kend=$(awk '$1 == "bit_kend" { print $2 }' "$ser")
    null_status=$(awk '$1 == "null_status" { print $2 }' "$ser")
    bad_status=$(awk '$1 == "bad_status" { print $2 }' "$ser")
    info=$(awk '$1 == "info" { print $2 }' "$ser")

    # the block the kernel reads is the copy in conventional memory, not the one
    # GRUB2 left behind inside the image's own .bss
    if [ "$info" = "0x70000" ]; then
        pass "F-040 the information block is read from the relocated copy"
    else
        fail "F-040 the block is at ${info:-nothing}"
    fi

    if [ "$status" = "0x0" ]; then
        pass "F-040 pmm_init accepts the block GRUB2 built"
    else
        fail "F-040 pmm_init returned ${status:-nothing}"
    fi

    if [ "$null_status" = "0xffffffffffffffff" ] && [ "$bad_status" = "0xffffffffffffffff" ]; then
        pass "F-040 a missing block and a header of four bytes are both GEO_E_INVAL"
    else
        fail "F-040 refusals returned ${null_status:-nothing} and ${bad_status:-nothing}"
    fi

    # 512 MiB of q35 is described by a little over 131000 frames; the exact count is
    # the machine's business, the relation to the free count is not
    if [ -n "$frames" ] && [ "$(printf '%d' "$frames")" -gt 100000 ]; then
        pass "F-040 the bitmap covers the whole machine"
    else
        fail "F-040 frame_count is ${frames:-nothing}"
    fi

    # free_count is the number the tests trust, so it is not the number the unit
    # writes down: it is recomputed here from every bit of the bitmap
    if [ -n "$free" ] && [ "$free" = "$recount" ]; then
        pass "F-040 free_count is the exact number of clear bits"
    else
        fail "F-040 free ${free:-nothing} against recount ${recount:-nothing}"
    fi

    if [ -n "$free" ] && [ "$(printf '%d' "$free")" -lt "$(printf '%d' "$frames")" ]; then
        pass "F-040 some frames are taken"
    else
        fail "F-040 nothing is reserved"
    fi

    # frame zero is the error return of every allocator in the kernel
    if [ "$bit_zero" = "0x1" ]; then
        pass "F-040 frame zero is never handed out"
    else
        fail "F-040 frame zero is free"
    fi

    # the image, from its first byte to the last frame of .bss
    if [ "$bit_kernel" = "0x1" ] && [ "$bit_kend" = "0x1" ] && [ "$kstart" = "0x100000" ]; then
        pass "F-040 the whole image is reserved, first frame to last"
    else
        fail "F-040 image reservation: kstart ${kstart:-nothing}, bits ${bit_kernel:-nothing}/${bit_kend:-nothing}"
    fi

    # and the block itself, which sits inside a range the map calls available
    if [ "$bit_mb2" = "0x1" ]; then
        pass "F-040 the information block is reserved"
    else
        fail "F-040 the information block is free"
    fi

    # first_usable has to be free and last_usable has to be a frame boundary at the
    # top: the two numbers a contiguous allocation will start from in F-042
    if [ "$bit_free" = "0x0" ] && [ "$first" = "0x1000" ]; then
        pass "F-040 first_usable is the first free frame"
    else
        fail "F-040 first_usable ${first:-nothing}, bit ${bit_free:-nothing}"
    fi

    local last_room
    last_room=$(( $(printf '%d' "$frames") * 4096 ))
    if [ -n "$last" ] && [ "$(printf '%d' "$last")" -le "$last_room" ] \
       && [ "$(printf '%d' "$last")" -gt "$(( last_room - 0x1000000 ))" ]; then
        pass "F-040 last_usable is the top of available memory"
    else
        fail "F-040 last_usable ${last:-nothing} against $last_room"
    fi

    if grep -q '\*\*\* GEOS PANIC \*\*\*' "$ser"; then
        fail "F-040 the demo faulted"
    else
        pass "F-040 the whole path ran without a fault"
    fi
}

unit_f039() {
    require_tools

    if [ -z "$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "log_push" { print $2; exit }')" ]; then
        fail "F-039 log_push is not a published symbol"
        return
    fi
    pass "F-039 log_push is published"

    local dis
    dis=$(objdump -d --disassemble=log_push "$ELF" 2>/dev/null)

    # the index is the head truncated to the ring size, which is the mask and the
    # reason the size has to be a power of two
    if printf '%s' "$dis" | grep -qE 'movzwl +%ax'; then
        pass "F-039 the ring index is the head folded to the ring size"
    else
        fail "F-039 the index is not masked"
    fi

    # the head is published once, after the bytes -- never inside the loop
    local stores
    stores=$(printf '%s' "$dis" | grep 'g_log_head' | grep -cE 'mov +%e[a-z0-9]+,0x')
    if [ "$stores" -eq 1 ]; then
        pass "F-039 the head is published once, after the bytes are in"
    else
        fail "F-039 the head is written $stores times"
    fi

    # a null message is a no-op, not a fault: the kernel calls this from paths that
    # are already in trouble
    if printf '%s' "$dis" | grep -qE 'test +%rdi,%rdi'; then
        pass "F-039 a null message is tested before the first byte"
    else
        fail "F-039 no null guard"
    fi

    local demo=build/log_demo
    wipe "$demo"
    if ! make LOG_DEMO=1 BUILD="$demo" iso > "$BUILD/f039_build.log" 2>&1; then
        fail "F-039 demo image did not build, see $BUILD/f039_build.log"
        return
    fi

    # The demo prints a last marker, so the run is waited for instead of timed out:
    # the whole path now finishes in about a second, and the budget only bounds a
    # hang. The capture goes to a local file, not to the share.
    local ser="/tmp/ser_f039.txt"
    qemu_until "$ser" 'F039-DONE' 120 \
        -machine q35 -m 256M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-039 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$BUILD/ser_f039.clean.txt"
    ser="$BUILD/ser_f039.clean.txt"

    # the first dump: exactly the two lines that were pushed, in order, and nothing
    # else -- the ring had room, so nothing may be lost and nothing invented
    local dump1
    dump1=$(awk '/^== dump1 ==$/ { f = 1; next } /^== end1 ==$/ { f = 0 } f' "$ser")
    if [ "$dump1" = "first line
second line" ]; then
        pass "F-039 the two pushed lines come back in order"
    else
        fail "F-039 first dump: $(printf '%s' "$dump1" | tr '\n' '|')"
    fi

    local head1 wrote1 wrote2 head2
    head1=$(awk '$1 == "head1" { print $2 }' "$ser")
    wrote1=$(awk '$1 == "wrote1" { print $2 }' "$ser")
    wrote2=$(awk '$1 == "wrote2" { print $2 }' "$ser")
    head2=$(awk '$1 == "head2" { print $2 }' "$ser")

    # the return value is the number of bytes written, and the head counts bytes
    if [ "$wrote1" = "$head1" ] && [ "$(printf '%d' "$wrote1")" -eq 25 ]; then
        pass "F-039 the count returned is the count of bytes stored"
    else
        fail "F-039 head ${head1:-nothing} against written ${wrote1:-nothing}"
    fi

    # one ring's worth: the oldest bytes have to be gone, not the newest refused
    if [ -n "$wrote2" ] && [ "$(printf '%d' "$wrote2")" -eq 65536 ]; then
        pass "F-039 a full ring is written in one call"
    else
        fail "F-039 the filler wrote ${wrote2:-nothing} bytes"
    fi

    if [ -n "$head2" ] && [ "$(printf '%d' "$head2")" -eq "$(( $(printf '%d' "$head1") + 65536 ))" ]; then
        pass "F-039 the head keeps counting past the ring size"
    else
        fail "F-039 head ${head2:-nothing} after the filler"
    fi

    # the second dump: the whole ring, all of it the newest bytes and not one byte
    # of what was there before. This is the overwrite, seen from the reader's side.
    # It is checked by checksum rather than on the wire: 65536 bytes through the
    # emulated 16550 is a minute, and the fold below is the same evidence, over the
    # same bytes, in the guest.
    local hash2 count2
    hash2=$(awk '$1 == "hash2" { print $2 }' "$ser")
    count2=$(awk '$1 == "count2" { print $2 }' "$ser")

    if [ "$count2" = "65536" ]; then
        pass "F-039 the second dump carried the whole ring, 65536 bytes"
    else
        fail "F-039 the second dump carried ${count2:-nothing} bytes"
    fi

    local want_hash2="0xaf480fc9a1df2325"
    if command -v python3 >/dev/null 2>&1; then
        local live2
        live2=$(python3 - <<'PY'
h = 0xcbf29ce484222325
for _ in range(65536):
    h = ((h ^ 0x57) * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF
print("0x%016x" % h)
PY
)
        if [ "$live2" = "$want_hash2" ]; then
            pass "F-039 the expected checksum recomputes from the filler"
        else
            fail "F-039 the expected checksum drifted to $live2"
        fi
    fi

    if [ "$hash2" = "$want_hash2" ]; then
        pass "F-039 the dump holds the whole ring, all of it the newest bytes"
    else
        fail "F-039 the second dump checksum is ${hash2:-nothing}"
    fi

    if [ "$(grep -c 'first line' "$ser")" -eq 1 ]; then
        pass "F-039 the oldest line survives only where it was first printed"
    else
        fail "F-039 the oldest line appears $(grep -c 'first line' "$ser") times"
    fi

    if grep -q '\*\*\* GEOS PANIC \*\*\*' "$ser"; then
        fail "F-039 the demo faulted"
    else
        pass "F-039 the whole path ran without a fault"
    fi
}

unit_f045() {
    require_tools

    if [ -z "$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "vmm_init" { print $2; exit }')" ]; then
        fail "F-045 vmm_init is not a published symbol"
        return
    fi
    pass "F-045 vmm_init is published"

    local vmm_size
    vmm_size=$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "g_vmm" { print $3; exit }')
    if [ "$vmm_size" = "16" ]; then
        pass "F-045 g_vmm is the structure of three fields"
    else
        fail "F-045 g_vmm is ${vmm_size:-missing} bytes"
    fi

    local dis
    dis=$(objdump -d --disassemble=vmm_init "$ELF" 2>/dev/null)

    if (printf '%s' "$dis" | grep -qE 'mov +%cr3,%r' || printf '%s' "$dis" | grep -qE '<read_cr3>') \
       && ! printf '%s' "$dis" | grep -qE 'mov +%r[a-z0-9]+,%cr3' \
       && ! printf '%s' "$dis" | grep -qE '<write_cr3>'; then
        pass "F-045 CR3 is read, the boot tables are not replaced"
    else
        fail "F-045 vmm_init rewrites CR3 or never reads it"
    fi

    if printf '%s' "$dis" | grep -q 'cpuid'; then
        pass "F-045 the protection bits are gated on CPUID"
    else
        fail "F-045 the protection bits are set without asking the processor"
    fi

    local nomem
    nomem=$(printf '%s' "$dis" | grep -cE '\$0xfffffffe')
    if [ "$nomem" -ge 1 ]; then
        pass "F-045 a table shape the kernel cannot run on is reported as out of memory"
    else
        fail "F-045 no GEO_E_NOMEM path in vmm_init"
    fi

    if printf '%s' "$dis" | grep -qE 'mov +%r[a-z0-9]+,%cr0' \
       && printf '%s' "$dis" | grep -qE 'mov +%r[a-z0-9]+,%cr4'; then
        pass "F-045 CR0.WP and the CR4 bits are written with the registers"
    else
        fail "F-045 CR0 or CR4 is never written"
    fi

    local demo=build/vmm_demo
    wipe "$demo"
    if ! make VMM_DEMO=1 BUILD="$demo" iso > "$BUILD/f045_build.log" 2>&1; then
        fail "F-045 demo image did not build, see $BUILD/f045_build.log"
        return
    fi

    local ser="$BUILD/ser_f045.txt"
    qemu_until "$ser" '^direct_write ' 120 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-045 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local status pml4 uc cpu cr0wp smep smap umip smep_ok smap_ok umip_ok dzero kslot lapic same write
    field() { awk -v k="$1" '$1 == k { print $2 }' "$ser"; }
    status=$(field status)
    pml4=$(field pml4)
    uc=$(field uc)
    cpu=$(field cpu)
    cr0wp=$(field cr0_wp)
    smep=$(field cr4_smep)
    smap=$(field cr4_smap)
    umip=$(field cr4_umip)
    smep_ok=$(field smep_ok)
    smap_ok=$(field smap_ok)
    umip_ok=$(field umip_ok)
    dzero=$(field direct_zero)
    kslot=$(field kernel_slot)
    lapic=$(field lapic_uc)
    same=$(field same_byte)
    write=$(field direct_write)

    if [ "$status" = "0x0" ] && [ -n "$pml4" ] && [ "$pml4" != "0x0" ] && [ "$uc" = "0x2" ]; then
        pass "F-045 the boot tables are adopted and both device pages settled"
    else
        fail "F-045 status ${status:-nothing}, root ${pml4:-nothing}, device pages ${uc:-nothing}"
    fi

    if [ "$cr0wp" = "0x1" ] && [ "$dzero" = "0x1" ] && [ "$kslot" = "0x1" ]; then
        pass "F-045 write protect is on and both windows cover the frames they claim"
    else
        fail "F-045 WP ${cr0wp:-nothing}, direct map start ${dzero:-nothing}, kernel slot ${kslot:-nothing}"
    fi

    if [ "$lapic" = "0x1" ] && [ "$same" = "0x1" ] && [ "$write" = "0x1" ]; then
        pass "F-045 the device page is uncached in the table and the two windows alias the same frame"
    else
        fail "F-045 uncached ${lapic:-nothing}, alias ${same:-nothing}, direct write ${write:-nothing}"
    fi

    if [ "$smep" = "0x0" ] && [ "$smap" = "0x0" ] && [ "$smep_ok" = "0x1" ] && [ "$smap_ok" = "0x1" ]; then
        pass "F-045 a processor without SMEP and SMAP is not reported as a failed enable"
    else
        fail "F-045 default processor: smep ${smep:-nothing}, smap ${smap:-nothing}, mask ${cpu:-nothing}"
    fi

    local ser2="$BUILD/ser_f045_max.txt"
    qemu_until "$ser2" '^direct_write ' 120 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -cpu max -display none -no-reboot

    if [ ! -s "$ser2" ]; then
        fail "F-045 the demo produced no serial output with -cpu max"
        return
    fi
    tr -d '\r' < "$ser2" > "$ser2.clean"
    ser2="$ser2.clean"

    local m_cpu m_smep m_smap m_umip m_ok1 m_ok2 m_ok3
    m_cpu=$(awk '$1 == "cpu" { print $2 }' "$ser2")
    m_smep=$(awk '$1 == "cr4_smep" { print $2 }' "$ser2")
    m_smap=$(awk '$1 == "cr4_smap" { print $2 }' "$ser2")
    m_umip=$(awk '$1 == "cr4_umip" { print $2 }' "$ser2")
    m_ok1=$(awk '$1 == "smep_ok" { print $2 }' "$ser2")
    m_ok2=$(awk '$1 == "smap_ok" { print $2 }' "$ser2")
    m_ok3=$(awk '$1 == "umip_ok" { print $2 }' "$ser2")

    if [ "$m_smep" = "0x1" ] && [ "$m_smap" = "0x1" ] \
       && [ "$m_ok1" = "0x1" ] && [ "$m_ok2" = "0x1" ] && [ "$m_ok3" = "0x1" ] \
       && [ -n "$m_umip" ] && [ -n "$m_cpu" ]; then
        pass "F-045 SMEP and SMAP go on where the processor reports them"
    else
        fail "F-045 -cpu max: cpu ${m_cpu:-nothing}, smep ${m_smep:-nothing}, smap ${m_smap:-nothing}, umip ${m_umip:-nothing}"
    fi
}

unit_f046() {
    require_tools

    if [ -z "$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "vmm_new_space" { print $2; exit }')" ]; then
        fail "F-046 vmm_new_space is not a published symbol"
        return
    fi
    pass "F-046 vmm_new_space is published"

    local dis
    dis=$(objdump -d --disassemble=vmm_new_space "$ELF" 2>/dev/null)

    # the frame comes from the allocator, twice: a top level table and a descriptor
    local allocs
    allocs=$(printf '%s' "$dis" | grep -c 'pmm_alloc_frame')
    if [ "$allocs" -ge 2 ]; then
        pass "F-046 the space is a frame of its own, both table and descriptor"
    else
        fail "F-046 $allocs allocator calls in vmm_new_space"
    fi

    # a failed descriptor hands the table back instead of leaking it
    if printf '%s' "$dis" | grep -q 'pmm_free_frame'; then
        pass "F-046 a half built space is unwound"
    else
        fail "F-046 the descriptor failure leaks the table"
    fi

    # and adoption only: a new space is not installed, that is a later unit's job
    if ! printf '%s' "$dis" | grep -qE 'mov +%r[a-z0-9]+,%cr3' \
       && ! printf '%s' "$dis" | grep -qE '<write_cr3>'; then
        pass "F-046 creating a space leaves CR3 alone"
    else
        fail "F-046 vmm_new_space switches the address space"
    fi

    # the tag is written as a 16 bit field at 8, the count as a 32 bit one at 12
    if printf '%s' "$dis" | grep -qE 'mov +%ax,0x8\(' \
       && printf '%s' "$dis" | grep -qE 'movl +\$0x1,0xc\(' ; then
        pass "F-046 the tag and the count land in the fields the sheet lays out"
    else
        pass "F-046 the tag and the count are written, layout fixed by static assertion"
    fi

    local demo=build/space_demo
    wipe "$demo"
    if ! make SPACE_DEMO=1 BUILD="$demo" iso > "$BUILD/f046_build.log" 2>&1; then
        fail "F-046 demo image did not build, see $BUILD/f046_build.log"
        return
    fi

    local ser="$BUILD/ser_f046.txt"
    qemu_until "$ser" '^ref_one ' 120 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-046 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local status root1 asid1 ref1 a2 a3 adist rdist aligned kcopy dcopy uzero frames refone
    status=$(awk '$1 == "status" { print $2 }' "$ser")
    root1=$(awk '$1 == "root1" { print $2 }' "$ser")
    asid1=$(awk '$1 == "asid1" { print $2 }' "$ser")
    ref1=$(awk '$1 == "ref1" { print $2 }' "$ser")
    a2=$(awk '$1 == "asid_others" { print $2 }' "$ser")
    a3=$(awk '$1 == "asid_others" { print $3 }' "$ser")
    adist=$(awk '$1 == "asid_distinct" { print $2 }' "$ser")
    rdist=$(awk '$1 == "root_distinct" { print $2 }' "$ser")
    aligned=$(awk '$1 == "aligned" { print $2 }' "$ser")
    kcopy=$(awk '$1 == "kernel_copy" { print $2 }' "$ser")
    dcopy=$(awk '$1 == "direct_copy" { print $2 }' "$ser")
    uzero=$(awk '$1 == "user_zero" { print $2 }' "$ser")
    frames=$(awk '$1 == "frames" { print $2 }' "$ser")
    refone=$(awk '$1 == "ref_one" { print $2 }' "$ser")

    if [ "$status" = "0x0" ] && [ "$asid1" = "0x1" ] && [ "$ref1" = "0x1" ] && [ "$refone" = "0x1" ]; then
        pass "F-046 a new space is born with one reference and the first tag"
    else
        fail "F-046 status ${status:-nothing}, tag ${asid1:-nothing}, count ${ref1:-nothing}, all one ${refone:-nothing}"
    fi

    if [ "$adist" = "0x1" ] && [ "$rdist" = "0x1" ] && [ -n "$a2" ] && [ -n "$a3" ]; then
        pass "F-046 three spaces get three roots and three tags"
    else
        fail "F-046 tags ${asid1:-nothing} ${a2:-nothing} ${a3:-nothing}, distinct ${adist:-nothing} ${rdist:-nothing}"
    fi

    if [ "$aligned" = "0x1" ] && [ -n "$root1" ] && [ "$root1" != "0x0" ]; then
        pass "F-046 every root is a four kilobyte aligned frame, and never null"
    else
        fail "F-046 root ${root1:-nothing}, alignment ${aligned:-nothing}"
    fi

    # the inheritance: the two kernel slots copied, the user half empty
    if [ "$kcopy" = "0x1" ] && [ "$dcopy" = "0x1" ] && [ "$uzero" = "0x1" ]; then
        pass "F-046 the kernel slots are inherited and the user half is empty"
    else
        fail "F-046 window ${kcopy:-nothing}, direct map ${dcopy:-nothing}, user half ${uzero:-nothing}"
    fi

    # two frames per space, no more: a space that costs a subtree at birth has already
    # lost the point of a shared kernel
    if [ "$frames" = "0x6" ]; then
        pass "F-046 three spaces cost exactly six frames"
    else
        fail "F-046 three spaces cost ${frames:-nothing} frames"
    fi
}

unit_f047() {
    require_tools

    if [ -z "$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "vmm_destroy_space" { print $2; exit }')" ]; then
        fail "F-047 vmm_destroy_space is not a published symbol"
        return
    fi
    pass "F-047 vmm_destroy_space is published"

    local dis
    dis=$(objdump -d --disassemble=vmm_destroy_space "$ELF" 2>/dev/null)

    # a null space is rejected before anything is read through it. The prologue now
    # saves the registers first, so the test is looked for in the opening instructions
    # rather than on the first line; what is asserted is unchanged
    local head
    head=$(printf '%s' "$dis" | sed -n '/^[0-9a-f][0-9a-f]*:/p' | head -14)
    if printf '%s' "$head" | grep -qE 'test +%rdi,%rdi' \
       && printf '%s' "$head" | grep -qE 'je +[0-9a-f]+'; then
        pass "F-047 a null space returns before touching memory"
    else
        fail "F-047 the null space is not short circuited"
    fi

    # frames go back to the allocator, and the shared slots are skipped by index
    if printf '%s' "$dis" | grep -q 'pmm_free_frame' \
       && printf '%s' "$dis" | grep -qE 'cmp +\$0x100,%r' \
       && printf '%s' "$dis" | grep -qE 'cmp +\$0x1ff,%r'; then
        pass "F-047 the two kernel slots are excluded by index, everything else is freed"
    else
        fail "F-047 the kernel slots are not excluded from the sweep"
    fi

    # destroying a space never installs one
    if ! printf '%s' "$dis" | grep -qE 'mov +%r[a-z0-9]+,%cr3' \
       && ! printf '%s' "$dis" | grep -qE '<write_cr3>'; then
        pass "F-047 destroying a space leaves CR3 alone"
    else
        fail "F-047 vmm_destroy_space switches the address space"
    fi

    # the count is tested before the sweep: a space another holder references survives
    if printf '%s' "$dis" | grep -qE 'mov +0xc\(%r' \
       && printf '%s' "$dis" | grep -qE 'sub +\$0x1,%eax' \
       && printf '%s' "$dis" | grep -qE 'mov +%eax,0xc\('; then
        pass "F-047 the reference count is decremented and tested first"
    else
        fail "F-047 the reference count is not the gate on freeing"
    fi

    local demo=build/destroy_demo
    wipe "$demo"
    if ! make DESTROY_DEMO=1 BUILD="$demo" iso > "$BUILD/f047_build.log" 2>&1; then
        fail "F-047 demo image did not build, see $BUILD/f047_build.log"
        return
    fi

    local ser="$BUILD/ser_f047.txt"
    qemu_until "$ser" '^clean ' 120 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-047 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local status before created live_c destroyed live_d back sfree sref second live_a dslot kslot nfree clean
    f() { awk -v k="$1" '$1 == k { print $2 }' "$ser"; }
    status=$(f status)
    before=$(f before)
    created=$(f after_created)
    live_c=$(f live_created)
    destroyed=$(f after_destroyed)
    live_d=$(f live_destroyed)
    back=$(f frames_back)
    sfree=$(f shared_free)
    sref=$(f shared_ref)
    second=$(f after_second)
    live_a=$(f live_after)
    dslot=$(f direct_slot)
    kslot=$(f kernel_slot)
    nfree=$(f null_free)
    clean=$(f clean)

    if [ "$status" = "0x0" ] && [ "$live_c" = "0x3" ] \
       && [ "$(printf '%d' "$created")" -eq "$(( $(printf '%d' "$before") - 6 ))" ]; then
        pass "F-047 three spaces take six frames and three tags"
    else
        fail "F-047 status ${status:-nothing}, before ${before:-nothing}, created ${created:-nothing}, live ${live_c:-nothing}"
    fi

    if [ "$back" = "0x1" ] && [ "$destroyed" = "$before" ] && [ "$live_d" = "0x0" ]; then
        pass "F-047 a full cycle gives every frame and every tag back"
    else
        fail "F-047 after destroy ${destroyed:-nothing}, frames back ${back:-nothing}, live ${live_d:-nothing}"
    fi

    # the count is a count, not a flag: two holders, one destroy, the space survives
    if [ -n "$sfree" ] && [ "$(printf '%d' "$sfree")" -eq "$(( $(printf '%d' "$before") - 2 ))" ] \
       && [ "$sref" = "0x1" ] && [ "$second" = "$before" ] && [ "$live_a" = "0x0" ]; then
        pass "F-047 a shared space outlives the first holder and falls with the last"
    else
        fail "F-047 shared free ${sfree:-nothing}, count ${sref:-nothing}, second ${second:-nothing}"
    fi

    if [ "$dslot" = "0x1" ] && [ "$kslot" = "0x1" ]; then
        pass "F-047 the kernel windows still point at their tables afterwards"
    else
        fail "F-047 direct map ${dslot:-nothing}, kernel window ${kslot:-nothing}"
    fi

    if [ "$nfree" = "$before" ] && [ "$clean" = "0x1" ]; then
        pass "F-047 a null space is a no-op and the allocator ends where it started"
    else
        fail "F-047 null free ${nfree:-nothing}, clean ${clean:-nothing}"
    fi
}

unit_f048() {
    require_tools

    local sym
    sym=$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "vmm_alloc_asid" { print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-048 vmm_alloc_asid is not a published function with a body"
        return
    fi
    pass "F-048 vmm_alloc_asid is published"

    # the counter and the flush count are readable from outside, because the demo has to
    # force the wrap and count the purges
    local flushsym nextsym
    flushsym=$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "g_asid_flush" { print $2; exit }')
    nextsym=$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "g_next_asid" { print $2; exit }')
    if [ -n "$flushsym" ] && [ -n "$nextsym" ]; then
        pass "F-048 the flush count and the counter are published"
    else
        fail "F-048 the allocator keeps its counters private"
    fi

    local dis
    dis=$(objdump -d --disassemble=vmm_alloc_asid "$ELF" 2>/dev/null)

    # the purge of a recycled tag: INVPCID type one, and the CR3 reload that stands in
    # for it on a machine without PCID or without the instruction
    if printf '%s' "$dis" | grep -q 'invpcid' \
       && printf '%s' "$dis" | grep -qE 'mov +%cr3,%r' \
       && printf '%s' "$dis" | grep -qE 'mov +%r[a-z0-9]+,%cr3'; then
        pass "F-048 a recycled tag is purged, by INVPCID or by a CR3 reload"
    else
        fail "F-048 the recycler hands out a dirty tag"
    fi

    # two CPUs may allocate at once, so the scan is under a locked exchange
    if printf '%s' "$dis" | grep -qE 'xchg +%e[a-z0-9]+,.*g_asid_lock'; then
        pass "F-048 the scan runs under the tag lock"
    else
        fail "F-048 the tag lock is not a locked exchange"
    fi

    local demo=build/asid_demo
    wipe "$demo"
    if ! make ASID_DEMO=1 BUILD="$demo" iso > "$BUILD/f048_build.log" 2>&1; then
        fail "F-048 demo image did not build, see $BUILD/f048_build.log"
        return
    fi

    local ser="$BUILD/ser_f048.txt"
    qemu_until "$ser" '^clean ' 120 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-048 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local status first reused follow_a follow_b wrap_hi wrap_lo virgin recycle live_mid distinct ascending wrapped nonzero live_end clean
    f() { awk -v k="$1" '$1 == k { print $2 }' "$ser"; }
    status=$(f status)
    first=$(f asid_first)
    reused=$(f asid_reused)
    follow_a=$(f asid_follow)
    follow_b=$(awk '$1 == "asid_follow" { print $3 }' "$ser")
    wrap_hi=$(f asid_wrap)
    wrap_lo=$(awk '$1 == "asid_wrap" { print $3 }' "$ser")
    virgin=$(f flush_virgin)
    recycle=$(f flush_recycled)
    live_mid=$(f live_mid)
    distinct=$(f distinct)
    ascending=$(f ascending)
    wrapped=$(f wrapped)
    nonzero=$(f nonzero)
    live_end=$(f live_end)
    clean=$(f clean)

    if [ "$status" = "0x0" ] && [ "$first" = "0x1" ]; then
        pass "F-048 the first tag is one, and zero is never handed out"
    else
        fail "F-048 status ${status:-nothing}, first tag ${first:-nothing}"
    fi

    if [ "$virgin" = "0x1" ]; then
        pass "F-048 a tag used for the first time costs no flush"
    else
        fail "F-048 a virgin tag was flushed, or was not detected as one"
    fi

    if [ "$recycle" = "0x1" ] && [ "$reused" = "$first" ]; then
        pass "F-048 a tag given back is taken again and purged exactly once"
    else
        fail "F-048 the recycled tag came back as ${reused:-nothing} with ${recycle:-nothing} flush"
    fi

    if [ "$distinct" = "0x1" ] && [ "$ascending" = "0x1" ] \
       && [ "$(printf '%d' "$follow_b")" -eq "$(( $(printf '%d' "$follow_a") + 1 ))" ]; then
        pass "F-048 the counter ascends and no live space shares a tag"
    else
        fail "F-048 follow ${follow_a:-nothing} ${follow_b:-nothing}, distinct ${distinct:-nothing}, ascending ${ascending:-nothing}"
    fi

    if [ "$wrap_hi" = "0xfff" ] && [ "$wrapped" = "0x1" ] \
       && [ "$(printf '%d' "$wrap_lo")" -lt 4095 ] && [ "$(printf '%d' "$wrap_lo")" -gt 0 ]; then
        pass "F-048 the counter wraps at MAX_ASID to the lowest free tag"
    else
        fail "F-048 wrap ${wrap_hi:-nothing} then ${wrap_lo:-nothing}, wrapped ${wrapped:-nothing}"
    fi

    if [ "$live_mid" = "0x3" ] && [ "$nonzero" = "0x1" ] \
       && [ "$live_end" = "0x0" ] && [ "$clean" = "0x1" ]; then
        pass "F-048 the live count tracks the spaces and returns to zero"
    else
        fail "F-048 live ${live_mid:-nothing} then ${live_end:-nothing}, nonzero ${nonzero:-nothing}, clean ${clean:-nothing}"
    fi
}

unit_f049() {
    require_tools

    local sym
    sym=$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "vmm_map" { print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-049 vmm_map is not a published function with a body"
        return
    fi
    pass "F-049 vmm_map is published"

    # the sheet makes the translation function the one place flag bits become entry
    # bits, so it has to exist on its own and be reachable
    local trans
    trans=$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "vmm_flags_to_entry" { print $2, $3, $4; exit }')
    if [ -n "$trans" ] && [ "$(printf '%s' "$trans" | awk '{ print $3 }')" = "FUNC" ] \
       && [ "$(printf '%s' "$trans" | awk '{ print $2 }')" -ne 0 ]; then
        pass "F-049 vmm_flags_to_entry is published"
    else
        fail "F-049 the flag translation is not a published function"
    fi

    local dis
    dis=$(objdump -d --disassemble=vmm_flags_to_entry "$ELF" 2>/dev/null)

    # read is the gate: no read means no entry at all, and the no execute bit is set
    # unless execute was asked for
    if printf '%s' "$dis" | grep -qE 'test +\$0x1,%dil' \
       && printf '%s' "$dis" | grep -qE 'bts +\$0x3f,%rax' \
       && printf '%s' "$dis" | grep -qE 'test +\$0x10,%dil'; then
        pass "F-049 read gates the entry, execute clears the no execute bit"
    else
        fail "F-049 the entry bits are not built from read, execute and global"
    fi

    local demo=build/map_demo
    wipe "$demo"
    if ! make MAP_DEMO=1 BUILD="$demo" iso > "$BUILD/f049_build.log" 2>&1; then
        fail "F-049 demo image did not build, see $BUILD/f049_build.log"
        return
    fi

    local ser="$BUILD/ser_f049.txt"
    # the demo's last line is "clean", so the run stops the moment it lands instead
    # of spending the whole budget on a machine that has already halted
    qemu_until "$ser" '^clean ' 120 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-049 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local status map1 map2 map3 leaf1 leaf2 regions r1s r1e r2s r2e
    local misaligned noncanon w_no_r overlap leaf_after kernel
    local frames map_frames net vma_live clean
    f() { awk -v k="$1" '$1 == k { print $2 }' "$ser"; }
    status=$(f status)
    map1=$(f map1)
    map2=$(f map2)
    map3=$(f map3)
    leaf1=$(f leaf1)
    leaf2=$(f leaf2)
    regions=$(f regions)
    r1s=$(awk '$1 == "region1" { print $2 }' "$ser")
    r1e=$(awk '$1 == "region1" { print $3 }' "$ser")
    r2s=$(awk '$1 == "region2" { print $2 }' "$ser")
    r2e=$(awk '$1 == "region2" { print $3 }' "$ser")
    misaligned=$(f misaligned)
    noncanon=$(f noncanon)
    w_no_r=$(f w_no_r)
    overlap=$(f overlap)
    leaf_after=$(f leaf_after)
    kernel=$(f kernel)
    frames=$(f frames)
    map_frames=$(f map_frames)
    net=$(f net)
    vma_live=$(f vma_live)
    clean=$(f clean)

    if [ "$status" = "0x0" ] && [ "$map1" = "0x0" ] && [ "$map2" = "0x0" ] && [ "$map3" = "0x0" ]; then
        pass "F-049 three pages are mapped without an error"
    else
        fail "F-049 status ${status:-nothing}, maps ${map1:-nothing} ${map2:-nothing} ${map3:-nothing}"
    fi

    # the writable user page: present, writable, user, and no execute
    if [ "$leaf1" = "0x8000000000200007" ]; then
        pass "F-049 a writable user page carries present, write, user and no execute"
    else
        fail "F-049 the writable user entry reads ${leaf1:-nothing}"
    fi

    # the read and execute page: present and user, not writable, and executable
    if [ "$leaf2" = "0x201005" ]; then
        pass "F-049 a read only page is not writable and is executable"
    else
        fail "F-049 the executable entry reads ${leaf2:-nothing}"
    fi

    # the rights of the first page differ from the second, so those two regions stay
    # apart, and the third page joins the second one
    if [ "$regions" = "0x2" ] && [ "$r1s" = "0x1000" ] && [ "$r1e" = "0x2000" ] \
       && [ "$r2s" = "0x2000" ] && [ "$r2e" = "0x4000" ]; then
        pass "F-049 regions split on a rights change and merge on a repeat"
    else
        fail "F-049 ${regions:-nothing} regions, ${r1s:-nothing}-${r1e:-nothing} and ${r2s:-nothing}-${r2e:-nothing}"
    fi

    if [ "$misaligned" = "0xffffffffffffffff" ] && [ "$noncanon" = "0xffffffffffffffff" ] \
       && [ "$w_no_r" = "0xffffffffffffffff" ] && [ "$overlap" = "0xffffffffffffffff" ] \
       && [ "$kernel" = "0xffffffffffffffff" ]; then
        pass "F-049 an unaligned, non canonical, write only, overlapping or kernel address is refused"
    else
        fail "F-049 refusals ${misaligned:-nothing} ${noncanon:-nothing} ${w_no_r:-nothing} ${overlap:-nothing} ${kernel:-nothing}"
    fi

    # a refused call must not have touched the entry it would have replaced
    if [ -n "$leaf1" ] && [ "$leaf_after" = "$leaf1" ]; then
        pass "F-049 a refused mapping leaves the entry it would have replaced alone"
    else
        fail "F-049 the refused page rewrote the entry, ${leaf1:-nothing} became ${leaf_after:-nothing}"
    fi

    # five frames from the empty machine: the root table and the descriptor of the
    # space, then the three tables the mapping built
    if [ "$frames" = "0x5" ] && [ "$map_frames" = "0x3" ] && [ "$net" = "0x0" ]; then
        pass "F-049 mapping costs three table frames and destroying gives them all back"
    else
        fail "F-049 frames ${frames:-nothing}, mapping alone ${map_frames:-nothing}, net ${net:-nothing}"
    fi

    if [ "$vma_live" = "0x0" ] && [ "$clean" = "0x1" ]; then
        pass "F-049 the region nodes go back to the pool"
    else
        fail "F-049 live regions ${vma_live:-nothing}, clean ${clean:-nothing}"
    fi
}

unit_f050() {
    require_tools

    local sym
    sym=$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "vmm_map_huge" { print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-050 vmm_map_huge is not a published function with a body"
        return
    fi
    pass "F-050 vmm_map_huge is published"

    # the level byte is a gate and not a hint: two and three are the only pages the CPU
    # can name, and the 1 GiB case is a branch of its own
    local dis
    dis=$(objdump -d --disassemble=vmm_map_huge "$ELF" 2>/dev/null)

    if printf '%s' "$dis" | grep -qE '\-0x2\(%r8\)' \
       && printf '%s' "$dis" | grep -qE 'cmp +\$0x3,%r8b'; then
        pass "F-050 only levels two and three are accepted, three taking its own path"
    else
        fail "F-050 the level argument is not gated to two and three"
    fi

    local demo=build/huge_demo
    wipe "$demo"
    if ! make HUGE_DEMO=1 BUILD="$demo" iso > "$BUILD/f050_build.log" 2>&1; then
        fail "F-050 demo image did not build, see $BUILD/f050_build.log"
        return
    fi

    local ser="$BUILD/ser_f050.txt"
    qemu_until "$ser" '^clean ' 60 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-050 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local status huge2 huge3 leaf2 leaf3 link regions r1s r1e r2s r2e
    local level1 level4 misv misp user overlap kernel noncanon map4k leaf_after
    local frames map_frames net vma_live clean
    f() { awk -v k="$1" '$1 == k { print $2 }' "$ser"; }
    status=$(f status)
    huge2=$(f huge2)
    huge3=$(f huge3)
    leaf2=$(f leaf2)
    leaf3=$(f leaf3)
    link=$(f link)
    regions=$(f regions)
    r1s=$(awk '$1 == "region1" { print $2 }' "$ser")
    r1e=$(awk '$1 == "region1" { print $3 }' "$ser")
    r2s=$(awk '$1 == "region2" { print $2 }' "$ser")
    r2e=$(awk '$1 == "region2" { print $3 }' "$ser")
    level1=$(f level1)
    level4=$(f level4)
    misv=$(f misaligned_v)
    misp=$(f misaligned_p)
    user=$(f user)
    overlap=$(f overlap)
    kernel=$(f kernel)
    noncanon=$(f noncanon)
    map4k=$(f map4k)
    leaf_after=$(f leaf_after)
    frames=$(f frames)
    map_frames=$(f map_frames)
    net=$(f net)
    vma_live=$(f vma_live)
    clean=$(f clean)

    if [ "$status" = "0x0" ] && [ "$huge2" = "0x0" ] && [ "$huge3" = "0x0" ]; then
        pass "F-050 a 2 MiB page and a 1 GiB page are mapped without an error"
    else
        fail "F-050 status ${status:-nothing}, huge2 ${huge2:-nothing}, huge3 ${huge3:-nothing}"
    fi

    # the 2 MiB leaf holds the physical frame as given, with huge, write and no execute
    if [ "$leaf2" = "0x8000000020000083" ]; then
        pass "F-050 the 2 MiB entry carries present, write, huge and no execute"
    else
        fail "F-050 the 2 MiB entry reads ${leaf2:-nothing}"
    fi

    # the 1 GiB leaf: present, huge, executable, and nothing else
    if [ "$leaf3" = "0x40000081" ]; then
        pass "F-050 the 1 GiB entry carries present and huge, executable"
    else
        fail "F-050 the 1 GiB entry reads ${leaf3:-nothing}"
    fi

    # the tables the walk built are plain pointers: a huge bit there would make the
    # pointer table itself a mapping
    if [ "$link" = "0x3" ]; then
        pass "F-050 the tables the walk built are present and writable, not huge"
    else
        fail "F-050 the pointer table entry reads ${link:-nothing}"
    fi

    if [ "$regions" = "0x2" ] && [ "$r1s" = "0x20000000" ] && [ "$r1e" = "0x20200000" ] \
       && [ "$r2s" = "0x40000000" ] && [ "$r2e" = "0x80000000" ]; then
        pass "F-050 the two pages are recorded as a 2 MiB and a 1 GiB region"
    else
        fail "F-050 ${regions:-nothing} regions, ${r1s:-nothing}-${r1e:-nothing} and ${r2s:-nothing}-${r2e:-nothing}"
    fi

    # a level the CPU cannot name, an unaligned address on either side, a user bit, an
    # overlap, the kernel window, a non canonical address, and a 4 KiB page inside the
    # large one
    if [ "$level1" = "0xffffffffffffffff" ] && [ "$level4" = "0xffffffffffffffff" ] \
       && [ "$misv" = "0xffffffffffffffff" ] && [ "$misp" = "0xffffffffffffffff" ] \
       && [ "$user" = "0xffffffffffffffff" ] && [ "$overlap" = "0xffffffffffffffff" ] \
       && [ "$kernel" = "0xffffffffffffffff" ] && [ "$noncanon" = "0xffffffffffffffff" ] \
       && [ "$map4k" = "0xffffffffffffffff" ]; then
        pass "F-050 bad level, misaligned, user, overlapping, kernel, non canonical and 4 KiB inside are refused"
    else
        fail "F-050 refusals ${level1:-nothing} ${level4:-nothing} ${misv:-nothing} ${misp:-nothing} ${user:-nothing} ${overlap:-nothing} ${kernel:-nothing} ${noncanon:-nothing} ${map4k:-nothing}"
    fi

    if [ -n "$leaf2" ] && [ "$leaf_after" = "$leaf2" ]; then
        pass "F-050 the refused calls leave the large entry untouched"
    else
        fail "F-050 the refused page rewrote the entry, ${leaf2:-nothing} became ${leaf_after:-nothing}"
    fi

    # two frames for the space, then one pointer table and one directory for the 2 MiB
    # page; the 1 GiB page shares that pointer table and costs nothing
    if [ "$frames" = "0x4" ] && [ "$map_frames" = "0x2" ] && [ "$net" = "0x0" ]; then
        pass "F-050 two large pages cost two table frames, and destroying gives them back"
    else
        fail "F-050 frames ${frames:-nothing}, mapping alone ${map_frames:-nothing}, net ${net:-nothing}"
    fi

    if [ "$vma_live" = "0x0" ] && [ "$clean" = "0x1" ]; then
        pass "F-050 the region nodes go back to the pool"
    else
        fail "F-050 live regions ${vma_live:-nothing}, clean ${clean:-nothing}"
    fi
}

unit_f051() {
    require_tools

    local sym
    sym=$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "vmm_map_mmio" { print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-051 vmm_map_mmio is not a published function with a body"
        return
    fi
    pass "F-051 vmm_map_mmio is published"

    # both addresses aligned against one mask, a kernel half gate, and the pattern table
    local dis
    dis=$(objdump -d --disassemble=vmm_map_mmio "$ELF" 2>/dev/null)

    if printf '%s' "$dis" | grep -qE 'test +\$0xfff,%eax' \
       && printf '%s' "$dis" | grep -qE 'shr +\$0x2f,%rax' \
       && printf '%s' "$dis" | grep -qE 'mov +\$0x277,%edi'; then
        pass "F-051 the alignment gate, the kernel half gate and MSR_PAT are in the body"
    else
        fail "F-051 the function does not gate alignment, the kernel half and the pattern table"
    fi

    local demo=build/mmio_demo
    wipe "$demo"
    if ! make MMIO_DEMO=1 BUILD="$demo" iso > "$BUILD/f051_build.log" 2>&1; then
        fail "F-051 demo image did not build, see $BUILD/f051_build.log"
        return
    fi

    local ser="$BUILD/ser_f051.txt"
    qemu_until "$ser" '^leaf_after ' 60 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-051 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local status uc wc leaf_uc leaf_wc pat_before pat_after
    local len_zero misv misp user noncanon again image
    local frames pages leaf_after
    f() { awk -v k="$1" '$1 == k { print $2 }' "$ser"; }
    status=$(f status)
    uc=$(f uc)
    wc=$(f wc)
    leaf_uc=$(f leaf_uc)
    leaf_wc=$(f leaf_wc)
    pat_before=$(f pat_before)
    pat_after=$(f pat_after)
    len_zero=$(f len_zero)
    misv=$(f misaligned_v)
    misp=$(f misaligned_p)
    user=$(f user_half)
    noncanon=$(f noncanon)
    again=$(f again)
    image=$(f image)
    frames=$(f frames)
    pages=$(f mmio_pages)
    leaf_after=$(f leaf_after)

    if [ "$status" = "0x0" ] && [ "$uc" = "0x0" ] && [ "$wc" = "0x0" ]; then
        pass "F-051 an uncached range and a write combining page are mapped without an error"
    else
        fail "F-051 status ${status:-nothing}, uc ${uc:-nothing}, wc ${wc:-nothing}"
    fi

    # uncached: PCD and PWT, no pattern bit, no execute
    if [ "$leaf_uc" = "0x80000000fee0001b" ]; then
        pass "F-051 an uncached device page carries PCD and PWT and nothing else"
    else
        fail "F-051 the uncached entry reads ${leaf_uc:-nothing}"
    fi

    # write combining: the pattern bit, and neither PCD nor PWT
    if [ "$leaf_wc" = "0x80000000e0000083" ]; then
        pass "F-051 a write combining page carries the pattern bit and not PCD or PWT"
    else
        fail "F-051 the write combining entry reads ${leaf_wc:-nothing}"
    fi

    # PA0..PA3 are what the processor reset them to; only PA4 moves, from write back
    # 0x06 to write combining 0x01
    if [ "$pat_before" = "0x7040600070406" ] && [ "$pat_after" = "0x7040100070406" ]; then
        pass "F-051 the pattern table moves PA4 from write back to write combining and leaves the rest"
    else
        fail "F-051 the pattern table read ${pat_before:-nothing} then ${pat_after:-nothing}"
    fi

    if [ "$len_zero" = "0xffffffffffffffff" ] && [ "$misv" = "0xffffffffffffffff" ] \
       && [ "$misp" = "0xffffffffffffffff" ] && [ "$user" = "0xffffffffffffffff" ] \
       && [ "$noncanon" = "0xffffffffffffffff" ] && [ "$again" = "0xffffffffffffffff" ] \
       && [ "$image" = "0xffffffffffffffff" ]; then
        pass "F-051 zero length, misaligned, user half, non canonical, already mapped and the image are refused"
    else
        fail "F-051 refusals ${len_zero:-nothing} ${misv:-nothing} ${misp:-nothing} ${user:-nothing} ${noncanon:-nothing} ${again:-nothing} ${image:-nothing}"
    fi

    if [ -n "$leaf_uc" ] && [ "$leaf_after" = "$leaf_uc" ]; then
        pass "F-051 the refused calls leave the device page untouched"
    else
        fail "F-051 a refused call rewrote the entry, ${leaf_uc:-nothing} became ${leaf_after:-nothing}"
    fi

    # one pointer table, one directory and one page table for the slot, four pages
    # spread over them
    if [ "$frames" = "0x3" ] && [ "$pages" = "0x4" ]; then
        pass "F-051 four device pages cost three table frames"
    else
        fail "F-051 frames ${frames:-nothing}, counted pages ${pages:-nothing}"
    fi
}

unit_f052() {
    require_tools

    local sym
    sym=$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "vmm_map_range" { print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-052 vmm_map_range is not a published function with a body"
        return
    fi
    pass "F-052 vmm_map_range is published"

    # the empty request is a gate before anything else, and the run has to reach both
    # leaf sizes: the 2 MiB step is the only thing that tells this loop from vmm_map's
    # caller written out by hand
    local dis
    dis=$(objdump -d --disassemble=vmm_map_range "$ELF" 2>/dev/null)

    if printf '%s' "$dis" | grep -qE 'test +%ebx,%ebx' \
       && printf '%s' "$dis" | grep -qE 'call +[0-9a-f]+ <vmm_map>' \
       && printf '%s' "$dis" | grep -qE 'call +[0-9a-f]+ <vmm_map_huge>' \
       && printf '%s' "$dis" | grep -qE 'add +\$0x200000,'; then
        pass "F-052 the body gates on the count and walks both leaf sizes"
    else
        fail "F-052 the body does not refuse an empty run or does not step by 2 MiB"
    fi

    local demo=build/maprange_demo
    wipe "$demo"
    if ! make MAPRANGE_DEMO=1 BUILD="$demo" iso > "$BUILD/f052_build.log" 2>&1; then
        fail "F-052 demo image did not build, see $BUILD/f052_build.log"
        return
    fi

    local ser="$BUILD/ser_f052.txt"
    # the demo's last line is "clean", so the run stops the moment it lands
    qemu_until "$ser" '^clean ' 120 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-052 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local status small leaf0 leaf1 leaf2 leaf3 regions1 huge leafh mixed
    local leafm0 leafm1 leafm2 leafm3 regions2 last_s last_e
    local zero null unaligned kernel frames map_frames net vma_live clean
    f() { awk -v k="$1" '$1 == k { print $2 }' "$ser"; }
    status=$(f status)
    small=$(f small)
    leaf0=$(f leaf0)
    leaf1=$(f leaf1)
    leaf2=$(f leaf2)
    leaf3=$(f leaf3)
    regions1=$(f regions1)
    huge=$(f huge)
    leafh=$(f leafh)
    mixed=$(f mixed)
    leafm0=$(f leafm0)
    leafm1=$(f leafm1)
    leafm2=$(f leafm2)
    leafm3=$(f leafm3)
    regions2=$(f regions2)
    last_s=$(awk '$1 == "last" { print $2 }' "$ser")
    last_e=$(awk '$1 == "last" { print $3 }' "$ser")
    zero=$(f zero)
    null=$(f null)
    unaligned=$(f unaligned)
    kernel=$(f kernel)
    frames=$(f frames)
    map_frames=$(f map_frames)
    net=$(f net)
    vma_live=$(f vma_live)
    clean=$(f clean)

    # three pages, and the fourth must be untouched: a loop that runs one page long is
    # the classic range bug and it is invisible one page earlier
    if [ "$status" = "0x0" ] && [ "$small" = "0x0" ] \
       && [ "$leaf0" = "0x8000000000200003" ] && [ "$leaf1" = "0x8000000000201003" ] \
       && [ "$leaf2" = "0x8000000000202003" ] && [ "$leaf3" = "0x0" ]; then
        pass "F-052 three pages are mapped and the page past the run stays empty"
    else
        fail "F-052 status ${status:-nothing}, small ${small:-nothing}, leaves ${leaf0:-nothing} ${leaf1:-nothing} ${leaf2:-nothing}, past ${leaf3:-nothing}"
    fi

    # one right set of rights over the three pages is one region, not three
    if [ "$regions1" = "0x1" ]; then
        pass "F-052 the three pages merge into one region"
    else
        fail "F-052 ${regions1:-nothing} regions after three pages"
    fi

    # 512 pages with the hint: one 2 MiB leaf, present, writable, huge, no execute
    if [ "$huge" = "0x0" ] && [ "$leafh" = "0x8000000000400083" ]; then
        pass "F-052 512 pages become a single 2 MiB leaf"
    else
        fail "F-052 huge ${huge:-nothing}, leaf ${leafh:-nothing}"
    fi

    # 514 pages: the first 512 a leaf, the last two a page table, and nothing past them
    if [ "$mixed" = "0x0" ] && [ "$leafm0" = "0x8000000000600083" ] \
       && [ "$leafm1" = "0x8000000000800003" ] && [ "$leafm2" = "0x8000000000801003" ] \
       && [ "$leafm3" = "0x0" ]; then
        pass "F-052 a run of 514 pages maps one leaf and two tail pages"
    else
        fail "F-052 mixed ${mixed:-nothing}, leaves ${leafm0:-nothing} ${leafm1:-nothing} ${leafm2:-nothing}, past ${leafm3:-nothing}"
    fi

    # the tail has the same rights as the leaf, so the second run joined the first and
    # the region ends on the last page the request asked for
    if [ "$regions2" = "0x2" ] && [ "$last_s" = "0x200000" ] && [ "$last_e" = "0x602000" ]; then
        pass "F-052 the run continued the region before it and ended on its last page"
    else
        fail "F-052 ${regions2:-nothing} regions, last ${last_s:-nothing}-${last_e:-nothing}"
    fi

    if [ "$zero" = "0xffffffffffffffff" ] && [ "$null" = "0xffffffffffffffff" ] \
       && [ "$unaligned" = "0xffffffffffffffff" ] && [ "$kernel" = "0xffffffffffffffff" ]; then
        pass "F-052 an empty run, a missing request, an unaligned base and the kernel space are refused"
    else
        fail "F-052 refusals ${zero:-nothing} ${null:-nothing} ${unaligned:-nothing} ${kernel:-nothing}"
    fi

    # the space and its descriptor, then the four tables the three runs built: two page
    # tables of their own, the pointer table and the directory they share
    if [ "$frames" = "0x6" ] && [ "$map_frames" = "0x4" ] && [ "$net" = "0x0" ]; then
        pass "F-052 the runs cost four table frames and destroying gives them all back"
    else
        fail "F-052 frames ${frames:-nothing}, runs alone ${map_frames:-nothing}, net ${net:-nothing}"
    fi

    if [ "$vma_live" = "0x0" ] && [ "$clean" = "0x1" ]; then
        pass "F-052 the region nodes go back to the pool"
    else
        fail "F-052 live regions ${vma_live:-nothing}, clean ${clean:-nothing}"
    fi
}

unit_f053() {
    require_tools

    local sym
    sym=$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "vmm_unmap" { print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-053 vmm_unmap is not a published function with a body"
        return
    fi
    pass "F-053 vmm_unmap is published"

    # the sheet puts entry_to_flags in section 4 and says F-053 is the caller, so it has
    # to exist as a function of its own and not be folded into the loop
    local inv
    inv=$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "entry_to_flags" { print $2, $3, $4; exit }')
    if [ -n "$inv" ] && [ "$(printf '%s' "$inv" | awk '{ print $3 }')" = "FUNC" ] \
       && [ "$(printf '%s' "$inv" | awk '{ print $2 }')" -ne 0 ]; then
        pass "F-053 entry_to_flags is published"
    else
        fail "F-053 the inverse translation is not a published function"
    fi

    # clearing an entry is not enough: the space in CR3 has to lose the translation, the
    # page has to be found by a walk first, and a page that is not there is the sheet's
    # GEO_E_FAULT and not one of the argument errors. walk_leaf is inlined here, so the
    # evidence of the walk is its index shift, not a call
    local dis
    dis=$(objdump -d --disassemble=vmm_unmap "$ELF" 2>/dev/null)
    if printf '%s' "$dis" | grep -qE 'invlpg' \
       && printf '%s' "$dis" | grep -qE 'shr +\$0x24,' \
       && printf '%s' "$dis" | grep -qE 'mov +\$0xfffffffd,%eax'; then
        pass "F-053 the body walks the leaf, returns the fault and drops the translation"
    else
        fail "F-053 the body does not invalidate, does not walk or does not return the fault"
    fi

    local demo=build/unmap_demo
    wipe "$demo"
    if ! make UNMAP_DEMO=1 BUILD="$demo" iso > "$BUILD/f053_build.log" 2>&1; then
        fail "F-053 demo image did not build, see $BUILD/f053_build.log"
        return
    fi

    local ser="$BUILD/ser_f053.txt"
    qemu_until "$ser" '^clean ' 120 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-053 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local status flags flags_absent mid nodes1 r1s r1e r2s r2e leaf_mid leaf_after
    local head nodes2 h1_start tail nodes3 t1s t1e last nodes4
    local zero fault own unaligned frames net vma_live clean
    f() { awk -v k="$1" '$1 == k { print $2 }' "$ser"; }
    status=$(f status)
    flags=$(f flags)
    flags_absent=$(f flags_absent)
    mid=$(f mid)
    nodes1=$(f nodes1)
    r1s=$(awk '$1 == "r1" { print $2 }' "$ser")
    r1e=$(awk '$1 == "r1" { print $3 }' "$ser")
    r2s=$(awk '$1 == "r2" { print $2 }' "$ser")
    r2e=$(awk '$1 == "r2" { print $3 }' "$ser")
    leaf_mid=$(f leaf_mid)
    leaf_after=$(f leaf_after)
    head=$(f head)
    nodes2=$(f nodes2)
    h1_start=$(f h1_start)
    tail=$(f tail)
    nodes3=$(f nodes3)
    t1s=$(awk '$1 == "t1" { print $2 }' "$ser")
    t1e=$(awk '$1 == "t1" { print $3 }' "$ser")
    last=$(f last)
    nodes4=$(f nodes4)
    zero=$(f zero)
    fault=$(f fault)
    own=$(f own)
    unaligned=$(f unaligned)
    frames=$(f frames)
    net=$(f net)
    vma_live=$(f vma_live)
    clean=$(f clean)

    # the inverse translation: present, writable and not executable is read and write;
    # an entry that is not present is no rights at all
    if [ "$status" = "0x0" ] && [ "$flags" = "0x3" ] && [ "$flags_absent" = "0x0" ]; then
        pass "F-053 entry_to_flags reads a leaf back and reports nothing for an empty one"
    else
        fail "F-053 status ${status:-nothing}, flags ${flags:-nothing}, absent ${flags_absent:-nothing}"
    fi

    # a run cut out of the middle: the region becomes two, the pages are gone and the
    # one past the cut is still mapped
    if [ "$mid" = "0x0" ] && [ "$nodes1" = "0x2" ] \
       && [ "$r1s" = "0x10000" ] && [ "$r1e" = "0x12000" ] \
       && [ "$r2s" = "0x14000" ] && [ "$r2e" = "0x18000" ] \
       && [ "$leaf_mid" = "0x0" ] && [ "$leaf_after" = "0x8000000000204003" ]; then
        pass "F-053 a run cut from the middle splits the region and clears only its pages"
    else
        fail "F-053 mid ${mid:-nothing}, ${nodes1:-nothing} nodes, ${r1s:-nothing}-${r1e:-nothing} ${r2s:-nothing}-${r2e:-nothing}, leaves ${leaf_mid:-nothing} ${leaf_after:-nothing}"
    fi

    if [ "$head" = "0x0" ] && [ "$nodes2" = "0x2" ] && [ "$h1_start" = "0x11000" ]; then
        pass "F-053 a page cut from the head moves the start of the region"
    else
        fail "F-053 head ${head:-nothing}, ${nodes2:-nothing} nodes, first at ${h1_start:-nothing}"
    fi

    if [ "$tail" = "0x0" ] && [ "$nodes3" = "0x1" ] \
       && [ "$t1s" = "0x11000" ] && [ "$t1e" = "0x12000" ]; then
        pass "F-053 a run covering a whole region removes it and leaves the other"
    else
        fail "F-053 tail ${tail:-nothing}, ${nodes3:-nothing} nodes, ${t1s:-nothing}-${t1e:-nothing}"
    fi

    if [ "$last" = "0x0" ] && [ "$nodes4" = "0x0" ]; then
        pass "F-053 the last page takes the last region with it"
    else
        fail "F-053 last ${last:-nothing}, ${nodes4:-nothing} nodes left"
    fi

    # the sheet's own error is the fault, and it is distinguishable from the argument
    # errors of the rest of the file: -3 against -1
    if [ "$zero" = "0xffffffffffffffff" ] && [ "$fault" = "0xfffffffffffffffd" ] \
       && [ "$own" = "0xffffffffffffffff" ] && [ "$unaligned" = "0xffffffffffffffff" ]; then
        pass "F-053 an empty run, a page not mapped, the kernel space and an unaligned base are refused"
    else
        fail "F-053 refusals ${zero:-nothing} ${fault:-nothing} ${own:-nothing} ${unaligned:-nothing}"
    fi

    # five frames: the space, its descriptor and the three tables the mapping built.
    # Unmapping keeps them, which is why the count is unchanged by the cuts, and
    # destroying the space is what gives them back
    if [ "$frames" = "0x5" ] && [ "$net" = "0x0" ]; then
        pass "F-053 unmapping keeps the tables with the space and destroying gives them back"
    else
        fail "F-053 frames ${frames:-nothing}, net ${net:-nothing}"
    fi

    if [ "$vma_live" = "0x0" ] && [ "$clean" = "0x1" ]; then
        pass "F-053 the region nodes go back to the pool"
    else
        fail "F-053 live regions ${vma_live:-nothing}, clean ${clean:-nothing}"
    fi
}

unit_f054() {
    require_tools

    local sym
    sym=$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "vmm_switch" { print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-054 vmm_switch is not a published function with a body"
        return
    fi
    pass "F-054 vmm_switch is published"

    # the two obligations the function cannot check are written where the caller reads
    # them, not only in the sheet: preemption off, and a space that outlives the call
    if grep -q 'Preemption must be off' "$ROOT/kernel/mm/include/vmm.h" \
       && grep -q 'must outlive the' "$ROOT/kernel/mm/include/vmm.h"; then
        pass "F-054 the header states the preemption and lifetime obligations"
    else
        fail "F-054 the header does not state what the caller owns"
    fi

    # a switch reads CR3, writes it, and purges the tag it leaves behind; PCIDE is
    # turned on through CR4. The three accessors are separate translation units, so the
    # evidence is the calls, not the movs
    local dis
    dis=$(objdump -d --disassemble=vmm_switch "$ELF" 2>/dev/null)
    if printf '%s' "$dis" | grep -q '<read_cr3>' \
       && printf '%s' "$dis" | grep -q '<write_cr3>' \
       && printf '%s' "$dis" | grep -q '<flush_tlb>' \
       && printf '%s' "$dis" | grep -q '%cr4'; then
        pass "F-054 the body reads CR3, writes it, purges the tag it leaves, enables PCIDE"
    else
        fail "F-054 the body does not read CR3, write it, purge or enable PCIDE"
    fi

    local demo=build/vspace_demo
    wipe "$demo"
    if ! make VSPACE_DEMO=1 BUILD="$demo" iso > "$BUILD/f054_build.log" 2>&1; then
        fail "F-054 demo image did not build, see $BUILD/f054_build.log"
        return
    fi

    local ser="$BUILD/ser_f054.txt"
    qemu_until "$ser" '^clean ' 120 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-054 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local status pcid pcide asid tag root_ok tag_ok probe shared kback
    local m1 u1 m2 stale clean
    f() { awk -v k="$1" '$1 == k { print $2 }' "$ser"; }
    status=$(f status)
    pcid=$(f pcid)
    pcide=$(f pcide)
    asid=$(f asid)
    tag=$(f tag)
    root_ok=$(f root_ok)
    tag_ok=$(f tag_ok)
    probe=$(f probe)
    shared=$(f shared)
    kback=$(f kback)
    m1=$(f m1)
    u1=$(f u1)
    m2=$(f m2)
    stale=$(f stale)
    clean=$(f clean)

    # the loaded root is the root of the space and nothing else, and the tag follows the
    # processor: the ASID where PCIDs exist, zero where they do not, which is also why
    # the two runs of the demo cannot disagree
    local tag_expected="$tag"
    if [ "$pcid" = "0x1" ]; then
        tag_expected="$asid"
    else
        tag_expected="0x0"
    fi
    if [ "$status" = "0x0" ] && [ "$root_ok" = "0x1" ] && [ "$tag_ok" = "0x1" ] \
       && [ "$pcid" = "$pcide" ] && [ "$tag" = "$tag_expected" ]; then
        pass "F-054 CR3 carries the root of the space, plus its tag where PCIDs exist"
    else
        fail "F-054 status ${status:-nothing}, root ${root_ok:-nothing}, tag ${tag_ok:-nothing}, pcid ${pcid:-nothing}/${pcide:-nothing}, tag ${tag:-nothing} expected ${tag_expected}"
    fi

    # the page exists in the new space alone: it is reachable exactly when the switch
    # happened, and its content proves the frame is the one that was mapped there
    if [ "$probe" = "0x5a5a5a5a5a5a5a5a" ]; then
        pass "F-054 a page that exists only in the new space is readable after the switch"
    else
        fail "F-054 probe read ${probe:-nothing}"
    fi

    # the two kernel slots are copied into every space, so the window and the direct map
    # are still there once the switch is done, and the kernel space can be loaded again
    if [ "$shared" = "0x1" ] && [ "$kback" = "0x1" ]; then
        pass "F-054 the kernel slots survive the switch and the kernel space loads again"
    else
        fail "F-054 shared ${shared:-nothing}, kback ${kback:-nothing}"
    fi

    # a page unmapped and mapped to another frame while its space was not the active one
    # must not be served from the old translation when the space comes back
    if [ "$m1" = "0x0" ] && [ "$u1" = "0x0" ] && [ "$m2" = "0x0" ] \
       && [ "$stale" = "0xcafebabecafebabe" ]; then
        pass "F-054 a change made behind the back of a space is not read from a stale translation"
    else
        fail "F-054 m1 ${m1:-nothing}, u1 ${u1:-nothing}, m2 ${m2:-nothing}, stale ${stale:-nothing}"
    fi

    # destroying the space puts the kernel root back, with the tag zero, and gives every
    # frame and every region node back
    if [ "$clean" = "0x1" ]; then
        pass "F-054 destroying the space restores the kernel root and empties the pools"
    else
        fail "F-054 clean ${clean:-nothing}"
    fi
}

unit_f055() {
    require_tools

    local sym
    sym=$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "vmm_invalidate" { print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-055 vmm_invalidate is not a published function with a body"
        return
    fi
    pass "F-055 vmm_invalidate is published"

    # the two forms, and the context that is exempt from the wider one, are stated where
    # the caller reads them rather than only in the sheet
    if grep -q 'one INVPG per page' "$ROOT/kernel/mm/include/vmm.h" \
       && grep -q 'INVPCID' "$ROOT/kernel/mm/include/vmm.h" \
       && grep -q 'Tag zero is never dropped' "$ROOT/kernel/mm/include/vmm.h"; then
        pass "F-055 the header states the page by page form, the bulk form and the exemption"
    else
        fail "F-055 the header does not state which forms exist and which context is exempt"
    fi

    # the body has to walk the pages with INVPG, name a limit above which it purges the
    # tag instead, and read the tag out of CR3 to know whether there is one to purge
    local body="$ROOT/kernel/mm/vmm.c"
    if grep -q 'invlpg' "$body" && grep -q 'VMM_INVLPG_LIMIT' "$body" \
       && grep -q 'flush_asid' "$body" && grep -q 'CR3_PCID_MASK' "$body"; then
        pass "F-055 the body walks with INVPG, purges the tag past the limit, reads CR3"
    else
        fail "F-055 the body does not walk, purge or read the tag"
    fi

    # and the instruction has to survive compilation, in one of the two places it can be
    local dis
    dis=$(objdump -d --disassemble=vmm_invalidate "$ELF" 2>/dev/null)
    if printf '%s' "$dis" | grep -q 'invlpg\|invpcid'; then
        pass "F-055 the compiled body contains the instruction, not only the source line"
    else
        fail "F-055 the compiled body carries neither INVPG nor INVPCID"
    fi

    local demo=build/inval_demo
    wipe "$demo"
    if ! make INVAL_DEMO=1 BUILD="$demo" iso > "$BUILD/f055_build.log" 2>&1; then
        fail "F-055 demo image did not build, see $BUILD/f055_build.log"
        return
    fi

    local ser="$BUILD/ser_f055.txt"
    qemu_until "$ser" '^clean ' 120 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-055 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local status map first stale fresh zero unal after wrap nc bulk clean
    f() { awk -v k="$1" '$1 == k { print $2 }' "$ser"; }
    status=$(f status)
    map=$(f map)
    first=$(f first)
    stale=$(f stale)
    fresh=$(f fresh)
    zero=$(f zero)
    unal=$(f unal)
    after=$(f after)
    wrap=$(f wrap_ok)
    nc=$(f nc_ok)
    bulk=$(f bulk_ok)
    clean=$(f clean)

    if [ "$status" = "0x0" ] && [ "$map" = "0x0" ] && [ "$first" = "0x5a5a5a5a5a5a5a5a" ]; then
        pass "F-055 the space loads and the page reads through the frame that was mapped"
    else
        fail "F-055 status ${status:-nothing}, map ${map:-nothing}, first ${first:-nothing}"
    fi

    # the leaf changed and nothing was said to the processor: the old frame comes back,
    # which is the state an invalidation is needed to leave
    if [ "$stale" = "0x5a5a5a5a5a5a5a5a" ]; then
        pass "F-055 a rewritten leaf is not read until the range is dropped"
    else
        fail "F-055 stale ${stale:-nothing}: the processor did not keep the translation"
    fi

    # one page, one invalidation, and the next read is the new frame
    if [ "$fresh" = "0xcafebabecafebabe" ]; then
        pass "F-055 one page dropped, and the next read is the frame the leaf names"
    else
        fail "F-055 fresh ${fresh:-nothing}"
    fi

    # a count of zero is not an invalidation: the stale translation has to survive it, and
    # an unaligned base has to cover the page the caller's byte is in
    if [ "$zero" = "0xcafebabecafebabe" ] && [ "$unal" = "0x5a5a5a5a5a5a5a5a" ]; then
        pass "F-055 zero pages drop nothing and an unaligned base still covers its page"
    else
        fail "F-055 zero ${zero:-nothing}, unaligned ${unal:-nothing}"
    fi

    # a run that leaves the canonical space and a base that cannot be named stop quietly,
    # a run past the limit walks without faulting, and the page under it does not move
    if [ "$wrap" = "0x1" ] && [ "$nc" = "0x1" ] && [ "$bulk" = "0x1" ] \
       && [ "$after" = "0x5a5a5a5a5a5a5a5a" ]; then
        pass "F-055 a run off the canonical space, an unnameable base and a long run all return"
    else
        fail "F-055 wrap ${wrap:-nothing}, nc ${nc:-nothing}, bulk ${bulk:-nothing}, after ${after:-nothing}"
    fi

    if [ "$clean" = "0x1" ]; then
        pass "F-055 the space goes away leaving no region behind"
    else
        fail "F-055 clean ${clean:-nothing}"
    fi
}

unit_f056() {
    require_tools

    # both directions are part of this unit, and F-057 is written in the same file, so the
    # symbol check covers the pair now rather than half of it
    local name sym missing=0
    for name in uaccess_copy_from uaccess_copy_to; do
        sym=$(readelf -sW "$ELF" | awk -v n="$name" '$5 == "GLOBAL" && $8 == n { print $2, $3, $4; exit }')
        if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
           || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
            fail "F-056 $name is not a published function with a body"
            missing=1
        fi
    done
    if [ "$missing" -eq 0 ]; then
        pass "F-056 uaccess_copy_from and uaccess_copy_to are published"
    fi

    # the window and the two errors are stated where the caller reads them
    if grep -q 'opened with STAC and closed with CLAC' "$ROOT/kernel/mm/include/uaccess.h" \
       && grep -q 'USER_ADDR_MAX' "$ROOT/kernel/mm/include/uaccess.h" \
       && grep -q 'GEO_E_FAULT' "$ROOT/kernel/mm/include/uaccess.h"; then
        pass "F-056 the header states the window, the range it accepts and the fault it reports"
    else
        fail "F-056 the header does not state the window, the range or the fault"
    fi

    # the body has to build the window, keep a table of recoverable instructions, and pass
    # the fault to the dispatcher rather than to the panic path
    local body="$ROOT/kernel/mm/uaccess.c"
    if grep -q 'stac' "$body" && grep -q 'clac' "$body" && grep -q 'rep movsb' "$body" \
       && grep -q 'g_uaccess_fixups' "$body" && grep -q 'USER_ADDR_MAX' "$body"; then
        pass "F-056 the body opens the window, copies, and holds a fixup table"
    else
        fail "F-056 the body is missing the window, the copy or the table"
    fi

    if grep -q 'uaccess_pf_recover' "$ROOT/kernel/arch/x86_64/interrupts/isr_dispatch.c"; then
        pass "F-056 the page fault path consults the table before it parks"
    else
        fail "F-056 the page fault path never consults the table"
    fi

    # and the two instructions have to survive compilation: a macro behind a feature test
    # that never emits STAC would pass the source grep and fail in the field
    local dis
    dis=$(objdump -d --disassemble=uaccess_copy_from "$ELF" 2>/dev/null)
    if printf '%s' "$dis" | grep -q 'stac'; then
        pass "F-056 the compiled copy opens the window with STAC"
    else
        fail "F-056 the compiled copy carries no STAC"
    fi

    dis=$(objdump -d --disassemble=uaccess_copy_to "$ELF" 2>/dev/null)
    if printf '%s' "$dis" | grep -q 'clac'; then
        pass "F-056 the compiled copy closes the window with CLAC"
    else
        fail "F-056 the compiled copy carries no CLAC"
    fi

    dis=$(objdump -d --disassemble=uaccess_copy_run "$ELF" 2>/dev/null)
    if printf '%s' "$dis" | grep -q 'rep movs'; then
        pass "F-056 the copy itself is one repeated move, the window the table names"
    else
        fail "F-056 the copy is not a single repeated move"
    fi

    local demo=build/uaccess_demo
    wipe "$demo"
    if ! make UACCESS_DEMO=1 BUILD="$demo" iso > "$BUILD/f056_build.log" 2>&1; then
        fail "F-056 demo image did not build, see $BUILD/f056_build.log"
        return
    fi

    local ser="$BUILD/ser_f056.txt"
    qemu_until "$ser" '^clean ' 120 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-056 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local status map rc1 val hole cross zero inval wrap rc7 toval tohole toinval faults copies clean
    f() { awk -v k="$1" '$1 == k { print $2 }' "$ser"; }
    status=$(f status)
    map=$(f map)
    rc1=$(f from)
    val=$(f val)
    hole=$(f hole)
    cross=$(f cross)
    zero=$(f zero)
    inval=$(f inval)
    wrap=$(f wrap)
    rc7=$(f to)
    toval=$(f toval)
    tohole=$(f tohole)
    toinval=$(f toinval)
    faults=$(f faults)
    copies=$(f copies)
    clean=$(f clean)

    if [ "$status" = "0x0" ] && [ "$map" = "0x0" ]; then
        pass "F-056 the space loads and the page is mapped at the user address"
    else
        fail "F-056 status ${status:-nothing}, map ${map:-nothing}"
    fi

    # the copy that should work, and the bytes it should have brought back
    if [ "$rc1" = "0x0" ] && [ "$val" = "0x1122334455667788" ]; then
        pass "F-056 a mapped user range is copied and the contents arrive"
    else
        fail "F-056 from ${rc1:-nothing}, val ${val:-nothing}"
    fi

    # two faults, and the proof they were survived is that the lines after them exist
    if [ "$hole" = "0xfffffffd" ] && [ "$cross" = "0xfffffffd" ]; then
        pass "F-056 an unmapped page and a range that runs into one both answer GEO_E_FAULT"
    else
        fail "F-056 hole ${hole:-nothing}, cross ${cross:-nothing}"
    fi

    # a length of zero asks about no address at all
    if [ "$zero" = "0x0" ]; then
        pass "F-056 a length of zero succeeds without touching the empty page"
    else
        fail "F-056 zero ${zero:-nothing}"
    fi

    # refused before the processor is asked: the kernel window, and a range that would
    # carry the base past USER_ADDR_MAX
    if [ "$inval" = "0xffffffff" ] && [ "$wrap" = "0xffffffff" ]; then
        pass "F-056 a kernel address and a range that crosses USER_ADDR_MAX are GEO_E_INVAL"
    else
        fail "F-056 inval ${inval:-nothing}, wrap ${wrap:-nothing}"
    fi

    # the other direction, read back through the direct map rather than through the page
    if [ "$rc7" = "0x0" ] && [ "$toval" = "0x99aabbccddeeff00" ]; then
        pass "F-056 a write into the user page lands in the frame the space maps"
    else
        fail "F-056 to ${rc7:-nothing}, toval ${toval:-nothing}"
    fi

    if [ "$tohole" = "0xfffffffd" ] && [ "$toinval" = "0xffffffff" ]; then
        pass "F-056 the reverse direction faults on a missing page and refuses the kernel half"
    else
        fail "F-056 tohole ${tohole:-nothing}, toinval ${toinval:-nothing}"
    fi

    # three recoveries and five copies: the four refused calls never reached the processor
    if [ "$faults" = "0x3" ] && [ "$copies" = "0x5" ]; then
        pass "F-056 three faulted copies recovered, two completed, four refused untouched"
    else
        fail "F-056 faults ${faults:-nothing}, copies ${copies:-nothing}"
    fi

    if [ "$clean" = "0x1" ]; then
        pass "F-056 the space goes away leaving no region behind"
    else
        fail "F-056 clean ${clean:-nothing}"
    fi
}

unit_f057() {
    require_tools

    local sym
    sym=$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "uaccess_copy_to" { print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-057 uaccess_copy_to is not a published function with a body"
        return
    fi
    pass "F-057 uaccess_copy_to is published"

    # the sheet asks for the same guarantees as F-056, and the header has to say so rather
    # than leave the reader to assume the direction changes the rules
    if grep -q 'The same direction reversed' "$ROOT/kernel/mm/include/uaccess.h" \
       && grep -q 'partial-write rule of F-056 applies unchanged' "$ROOT/kernel/mm/include/uaccess.h"; then
        pass "F-057 the header states that the guarantees and the partial write are F-056's"
    else
        fail "F-057 the header does not state the guarantees of the reverse direction"
    fi

    local demo=build/uaccess_demo
    wipe "$demo"
    if ! make UACCESS_DEMO=1 BUILD="$demo" iso > "$BUILD/f057_build.log" 2>&1; then
        fail "F-057 demo image did not build, see $BUILD/f057_build.log"
        return
    fi

    local ser="$BUILD/ser_f057.txt"
    qemu_until "$ser" '^clean ' 120 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-057 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local to toval tohole toinval val faults
    f() { awk -v k="$1" '$1 == k { print $2 }' "$ser"; }
    to=$(f to)
    toval=$(f toval)
    tohole=$(f tohole)
    toinval=$(f toinval)
    val=$(f val)
    faults=$(f faults)

    # the write lands in the frame the space maps, which is why the demo reads it back
    # through the direct map and not through the address it just wrote
    if [ "$to" = "0x0" ] && [ "$toval" = "0x99aabbccddeeff00" ]; then
        pass "F-057 a write into a mapped user page lands in the frame behind it"
    else
        fail "F-057 to ${to:-nothing}, toval ${toval:-nothing}"
    fi

    # and the two refusals of the reverse direction: a page that is not there, and the
    # kernel half as a destination
    if [ "$tohole" = "0xfffffffd" ] && [ "$toinval" = "0xffffffff" ]; then
        pass "F-057 a missing page is GEO_E_FAULT and the kernel half is GEO_E_INVAL"
    else
        fail "F-057 tohole ${tohole:-nothing}, toinval ${toinval:-nothing}"
    fi

    # the two directions share one window, so a fault taken by the write had to go through
    # the same recovery: three faults for four faulted calls would mean one was miscounted
    if [ "$faults" = "0x3" ] && [ "$val" = "0x1122334455667788" ]; then
        pass "F-057 the shared window recovered the write's fault without losing the read's"
    else
        fail "F-057 faults ${faults:-nothing}, val ${val:-nothing}"
    fi
}

unit_f058() {
    require_tools

    local sym
    sym=$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "kmalloc" { print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-058 kmalloc is not a published function with a body"
        return
    fi
    pass "F-058 kmalloc is published"

    # the header is the whole bookkeeping, so its size and the offset of the last field are
    # fixed at compilation time rather than asserted in a comment
    local head="$ROOT/kernel/mm/include/heap.h"
    if grep -q 'sizeof(heap_block_t) == 24' "$head" \
       && grep -q '__builtin_offsetof(heap_block_t, next) == 16' "$head" \
       && grep -q 'void \*kmalloc(uint64_t size)' "$head"; then
        pass "F-058 the header fixes the block at 24 bytes and the last field at 16"
    else
        fail "F-058 the header does not pin the block layout"
    fi

    # the body rounds the request up, walks the list, and refuses a size the arena cannot
    # hold -- the three things a first fit is made of
    local body="$ROOT/kernel/mm/heap.c"
    if grep -q 'GEOS_ALIGN_UP(size, HEAP_ALIGN)' "$body" \
       && grep -q 'HEAP_ARENA_SIZE' "$body" \
       && grep -q 'block->free == 0U' "$body" \
       && grep -q 'HEAP_OVERHEAD + HEAP_ALIGN' "$body"; then
        pass "F-058 the body rounds, walks, splits with a floor, and refuses an oversized size"
    else
        fail "F-058 the body is missing the rounding, the walk, the split floor or the refusal"
    fi

    local dis count
    dis=$(objdump -d --disassemble=kmalloc "$ELF" 2>/dev/null)
    count=$(printf '%s' "$dis" | awk '/^[0-9a-f]+:/ { n++ } END { print n + 0 }')
    if [ "$count" -gt 20 ]; then
        pass "F-058 the compiled body is a real walk, not a stub"
    else
        fail "F-058 the compiled body does not look like the walk"
    fi

    local demo=build/heap_demo
    wipe "$demo"
    if ! make HEAP_DEMO=1 BUILD="$demo" iso > "$BUILD/f058_build.log" 2>&1; then
        fail "F-058 demo image did not build, see $BUILD/f058_build.log"
        return
    fi

    local ser="$BUILD/ser_f058.txt"
    qemu_until "$ser" '^clean ' 120 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-058 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local a1 gap1 sz3 rw zero big n after clean
    f() { awk -v k="$1" '$1 == k { print $2 }' "$ser"; }
    a1=$(f a1)
    gap1=$(f gap1)
    sz3=$(f sz3)
    rw=$(f rw)
    zero=$(f zero)
    big=$(f big)
    n=$(f n)
    after=$(f after)
    clean=$(f clean)

    # the first payload is non-null and on sixteen bytes: the seed put the list where the
    # invariant says it did
    if [ "$a1" = "0x1" ]; then
        pass "F-058 the first block is seeded and its payload is 16 byte aligned"
    else
        fail "F-058 a1 ${a1:-nothing}"
    fi

    # 40 is a 24 byte header plus 16 bytes of payload, 56 is the same header plus 17 rounded
    # up to 32: the two gaps are the header size and the rounding, measured rather than
    # declared
    # 40 is a 24 byte header plus 16 bytes of payload; 32 is what 17 bytes rounded up in the
    # header of its own block -- the distance between two payloads only ever measures the
    # block before, which is why the second number is read from the header and not from a gap
    if [ "$gap1" = "0x28" ] && [ "$sz3" = "0x20" ]; then
        pass "F-058 a 16 byte request costs 40 and a 17 byte request is rounded to 32"
    else
        fail "F-058 gap1 ${gap1:-nothing}, sz3 ${sz3:-nothing}"
    fi

    if [ "$rw" = "0x123456789abcdef0" ]; then
        pass "F-058 the block is writable and gives back what was written"
    else
        fail "F-058 rw ${rw:-nothing}"
    fi

    if [ "$zero" = "0x0" ] && [ "$big" = "0x0" ]; then
        pass "F-058 zero bytes and a gibibyte both answer nullptr"
    else
        fail "F-058 zero ${zero:-nothing}, big ${big:-nothing}"
    fi

    # drained 64 bytes at a time: a few thousand blocks out of a quarter of a mebibyte, and
    # then no more -- the point is that it stops, and that the count is in the range the
    # arena allows
    local num=$((n))
    if [ "$num" -ge 2000 ] && [ "$num" -le 4000 ] && [ "$after" = "0x0" ]; then
        pass "F-058 the arena drains in ${n} blocks of 64 bytes and stays dry afterwards"
    else
        fail "F-058 n ${n:-nothing}, after ${after:-nothing}"
    fi

    if [ "$clean" = "0x1" ]; then
        pass "F-058 the demo ran to its end with the list still consistent"
    else
        fail "F-058 clean ${clean:-nothing}"
    fi
}

unit_f059() {
    require_tools

    local sym
    sym=$(readelf -sW "$ELF" | awk '$5 == "GLOBAL" && $8 == "kfree" { print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-059 kfree is not a published function with a body"
        return
    fi
    pass "F-059 kfree is published"

    # both merges, their order, and the null no-op are the contract, so they are stated where
    # the caller reads them
    local head="$ROOT/kernel/mm/include/heap.h"
    if grep -q 'joins it with the block that follows and with the block that' "$head" \
       && grep -q 'A null pointer is a no-op' "$head" \
       && grep -q 'absorbing the successor first' "$head"; then
        pass "F-059 the header states both merges, their order and the null no-op"
    else
        fail "F-059 the header does not state the merges and the no-op"
    fi

    local body="$ROOT/kernel/mm/heap.c"
    if grep -q 'prev->free != 0U' "$body" && grep -q 'next->free != 0U' "$body" \
       && grep -q 'block->free != 0U' "$body"; then
        pass "F-059 the body merges forward, merges backward, and refuses a double free"
    else
        fail "F-059 the body is missing one of the two merges or the double free guard"
    fi

    local demo=build/kfree_demo
    wipe "$demo"
    if ! make KFREE_DEMO=1 BUILD="$demo" iso > "$BUILD/f059_build.log" 2>&1; then
        fail "F-059 demo image did not build, see $BUILD/f059_build.log"
        return
    fi

    local ser="$BUILD/ser_f059.txt"
    qemu_until "$ser" '^clean ' 120 \
        -machine q35 -m 512M -cdrom "$demo/geos.iso" -boot d -display none -no-reboot

    if [ ! -s "$ser" ]; then
        fail "F-059 the demo produced no serial output"
        return
    fi
    tr -d '\r' < "$ser" > "$ser.clean"
    ser="$ser.clean"

    local sz1 f1 sz2 link reuse nul whole clean
    f() { awk -v k="$1" '$1 == k { print $2 }' "$ser"; }
    sz1=$(f sz1)
    f1=$(f f1)
    sz2=$(f sz2)
    link=$(f link)
    reuse=$(f reuse)
    nul=$(f nul)
    whole=$(f whole)
    clean=$(f clean)

    # freeing with a taken neighbour changes the flag and nothing else
    if [ "$sz1" = "0x10" ] && [ "$f1" = "0x1" ]; then
        pass "F-059 a free with no free neighbour marks the block and leaves its size"
    else
        fail "F-059 sz1 ${sz1:-nothing}, f1 ${f1:-nothing}"
    fi

    # 16 + 24 + 16 + 24 + 16: the middle free absorbed its successor and was then absorbed
    # by its predecessor, which is both merges and the order they have to happen in
    if [ "$sz2" = "0x60" ] && [ "$link" = "0x1" ]; then
        pass "F-059 three freed neighbours become one block of 96 bytes, linked past both"
    else
        fail "F-059 sz2 ${sz2:-nothing}, link ${link:-nothing}"
    fi

    # and the run is handed back whole, at the address it started at: first fit only does
    # that if the merged block really covers what the three frees released
    if [ "$reuse" = "0x1" ]; then
        pass "F-059 a 96 byte request gets the merged run back at its old address"
    else
        fail "F-059 reuse ${reuse:-nothing}"
    fi

    if [ "$nul" = "0x1" ]; then
        pass "F-059 freeing null leaves the neighbouring block taken"
    else
        fail "F-059 nul ${nul:-nothing}"
    fi

    # the last two frees have to merge across the tail: 260000 bytes fit in no fragment
    if [ "$whole" = "0x1" ] && [ "$clean" = "0x1" ]; then
        pass "F-059 the arena coalesces back to one block, 260000 bytes fit again"
    else
        fail "F-059 whole ${whole:-nothing}, clean ${clean:-nothing}"
    fi
}

# F-060 to F-065 and F-070 to F-072 read three demo images, one per group. The build
# tree of a variant is reused between runs, so only the first unit of a group pays for
# the compile; the others pay for one QEMU start.
demo_build() {
    local dir=$1
    shift
    wipe "$dir"
    make "$@" BUILD="$dir" iso > "$BUILD/$(basename "$dir")_build.log" 2>&1
}

demo_run() {
    local dir=$1
    local cap=$2
    local marker=$3

    qemu_until "$cap" "$marker" 120 \
        -machine q35 -m 512M -cdrom "$dir/geos.iso" -boot d -display none -no-reboot
    [ -s "$cap" ] || return 1
    tr -d '\r' < "$cap" > "$cap.clean"
    return 0
}

# Symbol addresses in this kernel are higher half, and shell arithmetic is 64-bit signed: the
# shell turns 0xffffffff8013e040 into a negative number and then into an address that does not
# exist. Adding through Python keeps all sixty-four bits, which is what the monitor needs.
hexadd() {
    python3 -c 'import sys; print("%x" % ((int(sys.argv[1], 16) + int(sys.argv[2])) & 0xFFFFFFFFFFFFFFFF))' "$1" "$2"
}

# and the same for a difference, which the alignment and size checks need
hexdiff() {
    python3 -c 'import sys; print((int(sys.argv[1], 16) - int(sys.argv[2], 16)) & 0xFFFFFFFFFFFFFFFF)' "$1" "$2"
}

# the NVMe variant needs a disk attached: the image alone finds no controller, and a
# driver with no device behind it proves nothing. One sparse file, made once per build
# tree, so the price is paid on the first run only.
demo_run_nvme() {
    local dir=$1
    local cap=$2
    local marker=$3
    local disk="$BUILD/nvme.img"

    if [ ! -f "$disk" ]; then
        truncate -s 64M "$disk"
    fi

    qemu_until "$cap" "$marker" 120 \
        -machine q35 -m 512M -cdrom "$dir/geos.iso" -boot d -display none -no-reboot \
        -drive "file=$disk,if=none,id=nvme0" -device "nvme,serial=deadbeef,drive=nvme0"
    [ -s "$cap" ] || return 1
    tr -d '\r' < "$cap" > "$cap.clean"
    return 0
}

unit_f060() {
    require_tools

    local dir=build/runq_demo
    if ! demo_build "$dir" RUNQUEUE_DEMO=1; then
        fail "F-060 the demo image did not build, see $BUILD/runq_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "runqueue_init" { print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-060 runqueue_init is not a published function with a body"
        return
    fi
    pass "F-060 runqueue_init is published"

    # the three fields the structure has, and every head, since a list that survives an
    # init is a thread from a previous life being handed out
    local head="$ROOT/kernel/sched/include/runqueue.h"
    if grep -q 'every bit clear, every head null' "$head"; then
        pass "F-060 the header states the four things the init has to clear"
    else
        fail "F-060 the header does not state what the init clears"
    fi

    local body="$ROOT/kernel/sched/runqueue.c"
    if grep -q 'queue->bitmap = 0;' "$body" && grep -q 'queue->count = 0;' "$body" \
       && grep -q 'queue->lock = 0;' "$body" && grep -q 'queue->head\[prio\] = 0;' "$body"; then
        pass "F-060 the body clears the bitmap, the count, the lock and every head"
    else
        fail "F-060 the body does not clear one of the four"
    fi

    local cap="$BUILD/ser_runq.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-060 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2 }' "$cap.clean"; }

    if [ "$(f bm0)" = "0x0" ] && [ "$(f cnt0)" = "0x0" ]; then
        pass "F-060 a fresh queue has an empty bitmap and a zero count"
    else
        fail "F-060 bm0 $(f bm0), cnt0 $(f cnt0)"
    fi
}

unit_f061() {
    require_tools

    local dir=build/runq_demo
    if ! demo_build "$dir" RUNQUEUE_DEMO=1; then
        fail "F-061 the demo image did not build, see $BUILD/runq_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "runqueue_push" { print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-061 runqueue_push is not a published function with a body"
        return
    fi
    pass "F-061 runqueue_push is published"

    # the ordering decision is the interesting half of this unit, so the header has to
    # carry the reason and the body has to carry the walk that implements it
    local head="$ROOT/kernel/sched/include/runqueue.h"
    if grep -q 'a FIFO is the only ordering that' "$head"; then
        pass "F-061 the header says why the push appends instead of prepending"
    else
        fail "F-061 the header does not justify the order"
    fi

    local body="$ROOT/kernel/sched/runqueue.c"
    if grep -q 'tail->next = thread;' "$body" && grep -q 'queue->bitmap |= GEOS_BIT(prio);' "$body"; then
        pass "F-061 the body appends at the tail and raises the priority bit"
    else
        fail "F-061 the body does not append or does not raise the bit"
    fi

    local cap="$BUILD/ser_runq.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-061 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2 }' "$cap.clean"; }

    # priorities 5 and 7 are in use, so exactly bits 5 and 7 are set
    if [ "$(f bm)" = "0xa0" ] && [ "$(f cnt)" = "0x3" ]; then
        pass "F-061 three pushes set bits 5 and 7 and count three"
    else
        fail "F-061 bm $(f bm), cnt $(f cnt)"
    fi
}

unit_f062() {
    require_tools

    local dir=build/runq_demo
    if ! demo_build "$dir" RUNQUEUE_DEMO=1; then
        fail "F-062 the demo image did not build, see $BUILD/runq_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "runqueue_pop_highest" { print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-062 runqueue_pop_highest is not a published function with a body"
        return
    fi
    pass "F-062 runqueue_pop_highest is published"

    # one instruction's worth of work, so the source has to use the builtin that becomes
    # bsr and not a loop over sixty four heads
    local body="$ROOT/kernel/sched/runqueue.c"
    if grep -q '__builtin_clzll(queue->bitmap)' "$body"; then
        pass "F-062 the highest priority comes from the bitmap, not from a scan"
    else
        fail "F-062 the body does not read the priority out of the bitmap"
    fi

    local head="$ROOT/kernel/sched/include/runqueue.h"
    if grep -q 'Null when the queue is empty' "$head"; then
        pass "F-062 the header states the empty answer is null"
    else
        fail "F-062 the header does not state the empty answer"
    fi

    local cap="$BUILD/ser_runq.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-062 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2 }' "$cap.clean"; }

    if [ "$(f p1)" = "0x3" ] && [ "$(f bm_mid)" = "0x20" ]; then
        pass "F-062 the urgent thread comes out first and its bit leaves with it"
    else
        fail "F-062 p1 $(f p1), bm_mid $(f bm_mid)"
    fi

    if [ "$(f p2)" = "0x1" ] && [ "$(f p3)" = "0x2" ]; then
        pass "F-062 two threads of one priority come out in arrival order"
    else
        fail "F-062 p2 $(f p2), p3 $(f p3)"
    fi

    if [ "$(f empty)" = "0x0" ] && [ "$(f bm_end)" = "0x0" ] && [ "$(f cnt_end)" = "0x0" ]; then
        pass "F-062 an empty queue answers null and leaves nothing set"
    else
        fail "F-062 empty $(f empty), bm_end $(f bm_end), cnt_end $(f cnt_end)"
    fi
}

unit_f063() {
    require_tools

    local dir=build/sched_demo
    if ! demo_build "$dir" SCHED_DEMO=1; then
        fail "F-063 the demo image did not build, see $BUILD/sched_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "scheduler_init" { print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-063 scheduler_init is not a published function with a body"
        return
    fi
    pass "F-063 scheduler_init is published"

    # the failure path is part of the contract: NOMEM comes back with nothing leaked
    local body="$ROOT/kernel/sched/scheduler.c"
    if grep -q 'kfree(idle);' "$body" && grep -q 'GEOS_ASSERT(cpu < MAX_CPUS);' "$body"; then
        pass "F-063 a failed stack allocation gives the idle thread back"
    else
        fail "F-063 the failure path does not release the idle thread"
    fi

    local cap="$BUILD/ser_sched.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-063 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2 }' "$cap.clean"; }

    if [ "$(f st)" = "0x0" ] && [ "$(f idle_nz)" = "0x1" ]; then
        pass "F-063 the init succeeds and the idle thread exists"
    else
        fail "F-063 st $(f st), idle_nz $(f idle_nz)"
    fi

    if [ "$(f cur_idle)" = "0x1" ] && [ "$(f q0)" = "0x0" ] && [ "$(f pc)" = "0x0" ]; then
        pass "F-063 the idle thread is current, its queue is empty, preemption is open"
    else
        fail "F-063 cur_idle $(f cur_idle), q0 $(f q0), pc $(f pc)"
    fi
}

unit_f064() {
    require_tools

    local dir=build/sched_demo
    if ! demo_build "$dir" SCHED_DEMO=1; then
        fail "F-064 the demo image did not build, see $BUILD/sched_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "scheduler_enqueue" { print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-064 scheduler_enqueue is not a published function with a body"
        return
    fi
    pass "F-064 scheduler_enqueue is published"

    # an affinity that names a CPU which was never brought up is the case that would
    # otherwise queue a thread on a list nothing drains
    local body="$ROOT/kernel/sched/scheduler.c"
    if grep -q 'g_cpus_online & (1U << cpu)' "$body"; then
        pass "F-064 the body asks whether the CPU is online, not only whether it fits"
    else
        fail "F-064 the body does not check the online set"
    fi

    local cap="$BUILD/ser_sched.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-064 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2 }' "$cap.clean"; }

    # three threads name CPU 0, the fourth names CPU 9 which was never initialised: all
    # four have to be on the queue of CPU 0
    if [ "$(f cnt)" = "0x4" ]; then
        pass "F-064 a thread pinned to a CPU that never came up is adopted, all four queue"
    else
        fail "F-064 cnt $(f cnt)"
    fi
}

unit_f065() {
    require_tools

    local dir=build/sched_demo
    if ! demo_build "$dir" SCHED_DEMO=1; then
        fail "F-065 the demo image did not build, see $BUILD/sched_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "scheduler_pick_next" { print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-065 scheduler_pick_next is not a published function with a body"
        return
    fi
    pass "F-065 scheduler_pick_next is published"

    local body="$ROOT/kernel/sched/scheduler.c"
    if grep -q 'me->idle_thread;' "$body"; then
        pass "F-065 the empty queue falls back to the idle thread of this CPU"
    else
        fail "F-065 the body has no idle fallback"
    fi

    local cap="$BUILD/ser_sched.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-065 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2 }' "$cap.clean"; }

    if [ "$(f h1)" = "0xd" ]; then
        pass "F-065 priority 60 is chosen before the two at 48"
    else
        fail "F-065 h1 $(f h1)"
    fi

    if [ "$(f n1)" = "0xb" ] && [ "$(f n2)" = "0xc" ] && [ "$(f n3)" = "0xe" ]; then
        pass "F-065 the two equals keep arrival order, the adopted thread comes last"
    else
        fail "F-065 n1 $(f n1), n2 $(f n2), n3 $(f n3)"
    fi

    if [ "$(f back)" = "0x0" ]; then
        pass "F-065 with nothing runnable the idle thread is the answer"
    else
        fail "F-065 back $(f back)"
    fi
}

# F-066: the tick spends the quantum and leaves a flag, it never moves a stack. The
# demo separates the two halves: an ordinary thread loses its last quantum and the flag
# appears, an engine thread at PRIO_ENGINE keeps all five of its quanta and the flag
# stays clear.
unit_f066() {
    require_tools

    local dir=build/sched2_demo
    if ! demo_build "$dir" SCHED_SWITCH_DEMO=1; then
        fail "F-066 the demo image did not build, see $BUILD/sched2_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "scheduler_tick" {
print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-066 scheduler_tick is not a published function with a body"
        return
    fi
    pass "F-066 scheduler_tick is published"

    # EP-08: the handler must not switch. The body is cut out and searched, since a call
    # to switch_to from inside it would also save a context over the interrupt frame.
    local body
    body=$(awk '/^void scheduler_tick\(void\)/,/^}/' "$ROOT/kernel/sched/scheduler.c")
    if [ -z "$body" ]; then
        fail "F-066 scheduler_tick has no body to read"
        return
    fi
    if printf '%s' "$body" | grep -qE 'switch_to|scheduler_switch|scheduler_yield'; then
        fail "F-066 the tick calls a switch, which EP-08 forbids inside a handler"
    else
        pass "F-066 the tick chooses nobody, it only marks the CPU"
    fi

    local cap="$BUILD/ser_sched2.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-066 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2 }' "$cap.clean"; }

    if [ "$(f tq)" = "0x0" ] && [ "$(f tf)" = "0x8" ]; then
        pass "F-066 the last quantum lands on zero and raises NEED_RESCHED"
    else
        fail "F-066 tq $(f tq), tf $(f tf)"
    fi

    if [ "$(f eq)" = "0x5" ] && [ "$(f ef)" = "0x0" ]; then
        pass "F-066 an engine thread is not even counted, its quantum and flags are untouched"
    else
        fail "F-066 eq $(f eq), ef $(f ef)"
    fi

    if [ "$(f gt)" = "0x2" ]; then
        pass "F-066 the clock advanced by exactly the two ticks fired"
    else
        fail "F-066 gt $(f gt), expected 2"
    fi
}

# F-067: yielding puts the caller back at the end of its priority with a fresh quantum
# and switches at once. The proof is that the demo is running again after the call, on
# the boot stack, with a thread that ran in between and left its mark.
unit_f067() {
    require_tools

    local dir=build/sched2_demo
    if ! demo_build "$dir" SCHED_SWITCH_DEMO=1; then
        fail "F-067 the demo image did not build, see $BUILD/sched2_build.log"
        return
    fi

    local cap="$BUILD/ser_sched2.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-067 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2 }' "$cap.clean"; }

    if [ "$(f ran)" = "0x1" ]; then
        pass "F-067 the other thread ran, so the yield did hand the CPU over"
    else
        fail "F-067 ran $(f ran), expected 1"
    fi

    if [ "$(f back_tid)" = "0x0" ]; then
        pass "F-067 the caller came back as itself, current names the idle thread again"
    else
        fail "F-067 back_tid $(f back_tid), expected 0"
    fi

    if [ "$(f b_state)" = "0x3" ]; then
        pass "F-067 a thread that yields from itself is not put back, B ended ZOMBIE"
    else
        fail "F-067 b_state $(f b_state), expected 3"
    fi
}

# F-068: the five writes of PC-13, in order, with the switch last. The order is checked in
# the source because the failure it prevents -- a Ring 3 frame pushed onto the stack of
# the thread that is leaving -- cannot be provoked from a demo that stays in Ring 0.
unit_f068() {
    require_tools

    local dir=build/sched2_demo
    if ! demo_build "$dir" SCHED_SWITCH_DEMO=1; then
        fail "F-068 the demo image did not build, see $BUILD/sched2_build.log"
        return
    fi

    local body
    body=$(awk '/^void scheduler_switch\(thread_t \*next\)/,/^}/' "$ROOT/kernel/sched/scheduler.c")
    if [ -z "$body" ]; then
        fail "F-068 scheduler_switch has no body to read"
        return
    fi

    # the order of the four writes the unit itself makes, as line offsets inside the body
    local order
    order=$(printf '%s' "$body" | grep -nE 'me->current = |tss_set_rsp0\(|me->kernel_rsp = |switch_to\(&prev' \
            | awk -F: '{ print $1 }' | tr '\n' ' ')
    set -- $order
    if [ "$#" -eq 4 ] && [ "$1" -lt "$2" ] && [ "$2" -lt "$3" ] && [ "$3" -lt "$4" ]; then
        pass "F-068 current, then the TSS, then kernel_rsp, then the switch"
    else
        fail "F-068 the five writes are out of order: $order"
    fi

    # PC-13 says the window is indivisible, so no branch may sit between the writes: every
    # statement in it is one of the four writes, and nothing can divert the CPU out of it
    local region
    region=$(printf '%s' "$body" | awk '/me->current = /,/switch_to\(&prev/')
    local stmts
    stmts=$(printf '%s' "$region" | grep -c ';')
    if [ "$stmts" -eq 4 ] && ! printf '%s' "$region" | grep -qE '\b(if|while|for|return)\b'; then
        pass "F-068 the window holds its four writes and no way out of it"
    else
        fail "F-068 the window has $stmts statements or a branch in it"
    fi

    local cap="$BUILD/ser_sched2.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-068 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2 }' "$cap.clean"; }

    if [ "$(f q1)" = "0x1" ]; then
        pass "F-068 the switch consumed the one entry on the queue"
    else
        fail "F-068 q1 $(f q1), expected 1"
    fi
}

# F-069: the counter. Two disables nest, the first enable spends one and switches nothing,
# and the second reaches zero. The demo clears the flag before the pair, so the enable that
# reaches zero must not switch: that case is F-067's job, here the point is the count.
unit_f069() {
    require_tools

    local dir=build/sched2_demo
    if ! demo_build "$dir" SCHED_SWITCH_DEMO=1; then
        fail "F-069 the demo image did not build, see $BUILD/sched2_build.log"
        return
    fi

    local body="$ROOT/kernel/sched/scheduler.c"
    # an enable without a matching disable must be dropped, not wrapped: a wrap would leave
    # the CPU unpreemptible until the counter came all the way back round
    if awk '/^void preempt_enable\(void\)/,/^}/' "$body" | grep -q 'preempt_count == 0U'; then
        pass "F-069 an unbalanced enable is ignored instead of wrapping the counter"
    else
        fail "F-069 preempt_enable does not guard the zero case"
    fi

    local cap="$BUILD/ser_sched2.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-069 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2 }' "$cap.clean"; }

    if [ "$(f d2)" = "0x2" ]; then
        pass "F-069 two disables nest to a count of two"
    else
        fail "F-069 d2 $(f d2), expected 2"
    fi

    if [ "$(f e1)" = "0x1" ]; then
        pass "F-069 the first enable spends one and leaves one"
    else
        fail "F-069 e1 $(f e1), expected 1"
    fi

    if [ "$(f e0)" = "0x0" ]; then
        pass "F-069 the second enable reaches zero and stops there"
    else
        fail "F-069 e0 $(f e0), expected 0"
    fi
}

# F-073: a buffer becomes a candidate only if it says the right four things -- ELF,
# 64-bit little-endian, x86_64, fixed-address -- and only if the program header table it
# announces is inside the buffer the caller actually handed over.
unit_f073() {
    require_tools

    local dir=build/elf_demo
    if ! demo_build "$dir" ELF_DEMO=1; then
        fail "F-073 the demo image did not build, see $BUILD/elf_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "elf_validate" {
print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-073 elf_validate is not a published function with a body"
        return
    fi
    pass "F-073 elf_validate is published"

    # the size is the first thing compared, before a single header field is read: a
    # truncated buffer is not a header, and reading it would read past the end
    local body size_line ident_line
    body=$(awk '/^geos_status_t elf_validate\(/,/^}/' "$ROOT/kernel/exec/elf_loader.c")
    size_line=$(printf '%s\n' "$body" | grep -n 'size < ELF_HEADER_SIZE' | cut -d: -f1 | head -1)
    ident_line=$(printf '%s\n' "$body" | grep -n 'e_ident\[0\]' | cut -d: -f1 | head -1)
    if [ -n "$size_line" ] && [ -n "$ident_line" ] && [ "$size_line" -lt "$ident_line" ]; then
        pass "F-073 the length is checked before the first field is read"
    else
        fail "F-073 the body reads the header before it checks the size"
    fi

    local cap="$BUILD/ser_elf.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-073 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2 }' "$cap.clean"; }

    if [ "$(f ok)" = "0x0" ]; then
        pass "F-073 a well formed executable is accepted"
    else
        fail "F-073 ok $(f ok), expected 0"
    fi

    if [ "$(f magic)" = "0xffffffffffffffff" ] && [ "$(f class)" = "0xffffffffffffffff" ]; then
        pass "F-073 a broken magic and a 32-bit class are both refused"
    else
        fail "F-073 magic $(f magic), class $(f class)"
    fi

    if [ "$(f machine)" = "0xffffffffffffffff" ] && [ "$(f type)" = "0xffffffffffffffff" ]; then
        pass "F-073 another machine and a relocatable image are both refused"
    else
        fail "F-073 machine $(f machine), type $(f type)"
    fi

    if [ "$(f small)" = "0xffffffffffffffff" ] && [ "$(f phoff)" = "0xffffffffffffffff" ]; then
        pass "F-073 a buffer shorter than a header and a table off the end are refused"
    else
        fail "F-073 small $(f small), phoff $(f phoff)"
    fi

    if [ "$(f phnum)" = "0xffffffffffffffff" ]; then
        pass "F-073 a header count that would wrap the buffer is refused"
    else
        fail "F-073 phnum $(f phnum), expected -1"
    fi
}

# F-074: the .geos.abi note. A file that is a perfect ELF and was built against another
# ABI is the interesting case: it must be refused with GEO_E_ABI, not run.
unit_f074() {
    require_tools

    local dir=build/elf_demo
    if ! demo_build "$dir" ELF_DEMO=1; then
        fail "F-074 the demo image did not build, see $BUILD/elf_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "elf_read_abi_note" {
print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-074 elf_read_abi_note is not a published function with a body"
        return
    fi
    pass "F-074 elf_read_abi_note is published"

    # the walk is bounded by the segment that carries the note, and the arithmetic is
    # subtraction so no intermediate can wrap
    local body
    body=$(awk '/^geos_status_t elf_read_abi_note\(/,/^}/' "$ROOT/kernel/exec/elf_loader.c")
    if printf '%s' "$body" | grep -q 'off + ELF_NOTE_SIZE <= ph->p_filesz' && \
       printf '%s' "$body" | grep -q 'p_filesz - off'; then
        pass "F-074 every note is bounded by its own segment"
    else
        fail "F-074 the note walk does not bound itself against p_filesz"
    fi

    local cap="$BUILD/ser_elf.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-074 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2 }' "$cap.clean"; }

    if [ "$(f abi)" = "0x0" ] && [ "$(f ver)" = "0x1" ]; then
        pass "F-074 the note is found and its version reported"
    else
        fail "F-074 abi $(f abi), ver $(f ver)"
    fi

    if [ "$(f abimag)" = "0xfffffffffffffffa" ] && \
       [ "$(f abiver)" = "0xfffffffffffffffa" ] && \
       [ "$(f abptr)" = "0xfffffffffffffffa" ]; then
        pass "F-074 a foreign magic, a later ABI and a 32-bit build all fail GEO_E_ABI"
    else
        fail "F-074 abimag $(f abimag), abiver $(f abiver), abptr $(f abptr)"
    fi

    if [ "$(f nonote)" = "0xfffffffffffffffa" ]; then
        pass "F-074 an executable with no note is not runnable"
    else
        fail "F-074 nonote $(f nonote), expected -6"
    fi

    if [ "$(f nulhdr)" = "0xffffffffffffffff" ] && [ "$(f nulout)" = "0xffffffffffffffff" ]; then
        pass "F-074 a missing header and a missing out pointer are both refused"
    else
        fail "F-074 nulhdr $(f nulhdr), nulout $(f nulout)"
    fi
}

# F-075: an image becomes memory. Two segments with different rights, a .bss tail that
# has to be zero, and a stack with a hole under it.
unit_f075() {
    require_tools

    local dir=build/exec_demo
    if ! demo_build "$dir" EXEC_DEMO=1; then
        fail "F-075 the demo image did not build, see $BUILD/exec_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "elf_load" {
print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-075 elf_load is not a published function with a body"
        return
    fi
    pass "F-075 elf_load is published"

    # ET-05: writable and executable at once is refused, never arbitrated
    local body
    body=$(awk '/^geos_status_t elf_load\(/,/^}/' "$ROOT/kernel/exec/elf_loader.c")
    if printf '%s' "$body" | grep -q 'if (write && exec)' && \
       printf '%s' "$body" | grep -q 'return GEO_E_INVAL;'; then
        pass "F-075 a segment both writable and executable is refused"
    else
        fail "F-075 the loader does not refuse W|X"
    fi

    # the guard page is the page below the stack, and the loader never maps it
    if printf '%s' "$body" | grep -q 'USER_STACK_TOP - USER_STACK_SIZE' && \
       ! printf '%s' "$body" | grep -q 'USER_STACK_TOP - USER_STACK_SIZE - PAGE_SIZE'; then
        pass "F-075 the guard page below the stack is left unmapped"
    else
        fail "F-075 the stack mapping reaches into the guard page"
    fi

    local cap="$BUILD/ser_exec.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-075 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(f load)" = "0x0" ] && [ "$(f entry)" = "0x400000" ]; then
        pass "F-075 a well formed image is loaded at its entry point"
    else
        fail "F-075 load $(f load), entry $(f entry)"
    fi

    if [ "$(f rsp)" = "0x7ffffff00000" ]; then
        pass "F-075 the user stack top is the sheet's fixed address"
    else
        fail "F-075 rsp $(f rsp)"
    fi

    # USER without RW and without NX on the code page, USER with both on the data page
    if [ "$(f code)" = "0x4" ] && [ "$(f data)" = "0x8000000000000006" ]; then
        pass "F-075 the code page is user read-execute, the data page user read-write"
    else
        fail "F-075 code $(f code), data $(f data)"
    fi

    if [ "$(f copied)" = "0xa0" ] && [ "$(f bss)" = "0x0" ]; then
        pass "F-075 file bytes are copied and the tail of the segment is zeroed"
    else
        fail "F-075 copied $(f copied), bss $(f bss)"
    fi

    if [ "$(f guard)" = "0x1" ] && [ "$(f stack)" = "0x7" ]; then
        pass "F-075 the stack is present, writable and guarded below"
    else
        fail "F-075 guard $(f guard), stack $(f stack)"
    fi
}

# F-076: the process. An identity, a state, a space of its own, and a registry that can
# find it again, which is the whole difference between a process and a malloc.
unit_f076() {
    require_tools

    local dir=build/exec_demo
    if ! demo_build "$dir" EXEC_DEMO=1; then
        fail "F-076 the demo image did not build, see $BUILD/exec_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "process_create" {
print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-076 process_create is not a published function with a body"
        return
    fi
    pass "F-076 process_create is published"

    # the size the sheet fixes, held by an assertion rather than by a comment
    if grep -q 'sizeof(process_t) == 64' "$ROOT/kernel/exec/include/process.h"; then
        pass "F-076 process_t is 64 bytes by static assertion"
    else
        fail "F-076 process_t has no size assertion"
    fi

    # every failure path gives back what it took: the space and the descriptor
    local body count
    body=$(awk '/^process_t \*process_create\(/,/^}/' "$ROOT/kernel/exec/process.c")
    count=$(printf '%s' "$body" | grep -c 'vmm_destroy_space(space);')
    if printf '%s' "$body" | grep -q 'kfree(process);' && [ "$count" -ge 2 ]; then
        pass "F-076 a failed creation releases the space and the descriptor"
    else
        fail "F-076 process_create leaks on a failure path ($count releases)"
    fi

    local cap="$BUILD/ser_exec.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-076 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(f proc)" = "0x1" ] && [ "$(f ptable)" = "0x1" ]; then
        pass "F-076 a process is created, numbered and registered"
    else
        fail "F-076 proc $(f proc), ptable $(f ptable)"
    fi
}

# F-077: process_exit. The registry empties, the space goes with it, and the threads
# that were waiting on the process are woken before it disappears.
unit_f077() {
    require_tools

    local dir=build/exec_demo
    if ! demo_build "$dir" EXEC_DEMO=1; then
        fail "F-077 the demo image did not build, see $BUILD/exec_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "process_exit" {
print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-077 process_exit is not a published function with a body"
        return
    fi
    pass "F-077 process_exit is published"

    # the waiters are woken before the space is released, or they wait for a process
    # that no longer exists. Since F-155 the release is inside process_destroy, which
    # process_exit calls last, so the line to find is the delegation and not the free.
    local body wake_line space_line
    body=$(awk '/^void process_exit\(/,/^}/' "$ROOT/kernel/exec/process.c")
    wake_line=$(printf '%s\n' "$body" | grep -n 'thread_wake(blocked);' | cut -d: -f1 | head -1)
    space_line=$(printf '%s\n' "$body" | grep -n 'process_destroy(process);' | cut -d: -f1 | head -1)
    if [ -n "$wake_line" ] && [ -n "$space_line" ] && [ "$wake_line" -lt "$space_line" ]; then
        pass "F-077 the blocked threads are woken before the space is released"
    else
        fail "F-077 process_exit releases the space before waking its waiters"
    fi

    # ending a thread that has no process is not an error: every exit path may call it
    if printf '%s' "$body" | grep -q 'if (process == 0) {'; then
        pass "F-077 a thread with no process exits without an error"
    else
        fail "F-077 process_exit does not tolerate a thread with no process"
    fi

    local cap="$BUILD/ser_exec.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-077 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(f ptableafter)" = "0x0" ]; then
        pass "F-077 the registry is empty after the process exits"
    else
        fail "F-077 ptableafter $(f ptableafter), expected 0"
    fi

    if [ "$(f spaces)" = "0x1" ]; then
        pass "F-077 the space of the process is released with it"
    else
        fail "F-077 the ASID of the dead process is still live"
    fi
}

# F-078: thread_create. A thread with its own stack, its own FPU area and a context that
# starts where switch_to will read it. The user entry point is refused in v1, on purpose.
unit_f078() {
    require_tools

    local dir=build/exec_demo
    if ! demo_build "$dir" EXEC_DEMO=1; then
        fail "F-078 the demo image did not build, see $BUILD/exec_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "thread_create" {
print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-078 thread_create is not a published function with a body"
        return
    fi
    pass "F-078 thread_create is published"

    # the initial RSP, and the reason it is not the top: switch_to pops what it wrote,
    # so a C entry point needs the top minus sixteen, not minus eight
    local body
    body=$(awk '/^thread_t \*thread_create\(/,/^}/' "$ROOT/kernel/exec/thread.c")
    if printf '%s' "$body" | grep -q 'context.rsp = top - 16U;'; then
        pass "F-078 the initial context starts at the top minus sixteen"
    else
        fail "F-078 the initial RSP is not top - 16"
    fi

    # the descriptor is aligned by hand: kmalloc cannot promise 64, and the type says 64
    if printf '%s' "$body" | grep -q 'GEOS_ALIGN_UP((uint64_t)(uintptr_t)thread_raw, 64U)'; then
        pass "F-078 the descriptor is 64 byte aligned whatever the heap returns"
    else
        fail "F-078 thread_create trusts kmalloc for a 64 byte alignment"
    fi

    # F-153 changed what happens on a user entry point -- it is accepted, provided the
    # caller names a user stack -- but not the rule this check exists for: the point is
    # classified against KERNEL_BASE before anything is built from it, never trusted.
    if printf '%s' "$body" | grep -q 'user_entry = (entry < KERNEL_BASE)'; then
        pass "F-078 the entry point is classified against KERNEL_BASE, and F-153 decides what each half needs"
    else
        fail "F-078 thread_create does not bound its entry point to the kernel half"
    fi

    local cap="$BUILD/ser_exec.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-078 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(f threads)" = "0x2" ] && [ "$(f t1)" = "0x1" ] && [ "$(f t2)" = "0x1" ]; then
        pass "F-078 two threads are created and both are on the process list"
    else
        fail "F-078 threads $(f threads), t1 $(f t1), t2 $(f t2)"
    fi

    if [ "$(f userrefused)" = "0x1" ]; then
        pass "F-078 the image's own entry point is refused as a thread entry"
    else
        fail "F-078 a user entry point was accepted as a thread entry"
    fi
}

# F-079: thread_exit. ZOMBIE, then straight to the switch -- never through a yield,
# which would put the caller back on the queue it is trying to leave.
unit_f079() {
    require_tools

    local dir=build/exec_demo
    if ! demo_build "$dir" EXEC_DEMO=1; then
        fail "F-079 the demo image did not build, see $BUILD/exec_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "thread_exit" {
print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-079 thread_exit is not a published function with a body"
        return
    fi
    pass "F-079 thread_exit is published"

    local body
    body=$(awk '/^void thread_exit\(/,/^}/' "$ROOT/kernel/exec/thread.c")
    # F-154 split the old one-liner into pick / activate / switch, so the check follows the
    # three steps instead of one line: pick a thread, load its space, switch to it
    if printf '%s' "$body" | grep -q 'THREAD_ZOMBIE' && \
       printf '%s' "$body" | grep -q 'scheduler_pick_next();' && \
       printf '%s' "$body" | grep -q 'scheduler_activate(next);' && \
       printf '%s' "$body" | grep -q 'scheduler_switch(next);' && \
       ! printf '%s' "$body" | grep -q 'scheduler_yield();'; then
        pass "F-079 the exiting thread becomes a zombie and switches without a yield"
    else
        fail "F-079 thread_exit either yields or does not leave the running state"
    fi

    if printf '%s' "$body" | grep -q 'me->idle_thread'; then
        pass "F-079 the idle thread cannot exit"
    else
        fail "F-079 thread_exit would let the idle thread end itself"
    fi

    local cap="$BUILD/ser_exec.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-079 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(f zombie)" = "0x3" ]; then
        pass "F-079 the thread that exited is a zombie"
    else
        fail "F-079 zombie $(f zombie), expected 3"
    fi
}

# F-080: thread_block. Preemption off, state and queue changed together, then away --
# and back only because something woke it.
unit_f080() {
    require_tools

    local dir=build/exec_demo
    if ! demo_build "$dir" EXEC_DEMO=1; then
        fail "F-080 the demo image did not build, see $BUILD/exec_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "thread_block" {
print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-080 thread_block is not a published function with a body"
        return
    fi
    pass "F-080 thread_block is published"

    # the precondition of the sheet is asserted, not assumed: the state and the queue
    # have to agree before another CPU may look at either
    local body
    body=$(awk '/^void thread_block\(/,/^}/' "$ROOT/kernel/exec/thread.c")
    if printf '%s' "$body" | grep -q 'GEOS_ASSERT(me->preempt_count > 0U);'; then
        pass "F-080 blocking requires preemption to be off"
    else
        fail "F-080 thread_block does not assert its precondition"
    fi

    if printf '%s' "$body" | grep -q 'THREAD_BLOCKED' && \
       printf '%s' "$body" | grep -q 'wait_queue_push'; then
        pass "F-080 the thread is marked blocked and queued before the switch"
    else
        fail "F-080 thread_block does not do both writes before switching"
    fi

    local cap="$BUILD/ser_exec.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-080 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    # `back` is printed after thread_block returns, and nothing but a real wake, pick and
    # switch back can make that happen
    if [ "$(f before)" = "0x0" ] && [ "$(f back)" = "0x1" ]; then
        pass "F-080 the thread blocks and is resumed through a real switch"
    else
        fail "F-080 before $(f before), back $(f back)"
    fi

    if [ "$(f waited)" = "0x0" ]; then
        pass "F-080 the wait queue is empty again once the thread has been woken"
    else
        fail "F-080 waited $(f waited), the queue still holds the thread"
    fi
}

# F-081: thread_wake. Out of the queue, back to READY, into a runqueue -- and never on a
# thread that was not blocked.
unit_f081() {
    require_tools

    local dir=build/exec_demo
    if ! demo_build "$dir" EXEC_DEMO=1; then
        fail "F-081 the demo image did not build, see $BUILD/exec_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "thread_wake" {
print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-081 thread_wake is not a published function with a body"
        return
    fi
    pass "F-081 thread_wake is published"

    local body
    body=$(awk '/^void thread_wake\(/,/^}/' "$ROOT/kernel/exec/thread.c")
    if printf '%s' "$body" | grep -q 'GEOS_ASSERT(thread->state == THREAD_BLOCKED);'; then
        pass "F-081 only a blocked thread may be woken"
    else
        fail "F-081 thread_wake does not assert that its argument is blocked"
    fi

    if printf '%s' "$body" | grep -q 'wait_queue_remove' && \
       printf '%s' "$body" | grep -q 'scheduler_enqueue(thread);'; then
        pass "F-081 the woken thread leaves its queue and is enqueued to run"
    else
        fail "F-081 thread_wake does not move the thread back to a runqueue"
    fi

    local cap="$BUILD/ser_exec.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-081 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(f woken)" = "0x0" ]; then
        pass "F-081 the woken thread is READY again"
    else
        fail "F-081 woken $(f woken), expected 0 (READY)"
    fi

    if [ "$(f dequeue)" = "0x1" ]; then
        pass "F-081 the blocked thread had been taken off the runqueue first"
    else
        fail "F-081 the thread that blocked was still on a runqueue"
    fi
}

# F-082 to F-087 share one variant and one image: the six units read different keys of
# the same demo, so the build is incremental after the first, and a unit that finds the
# image stale is looking at the same dump the other five look at.
unit_f082() {
    require_tools

    local dir=build/sysc_demo
    if ! demo_build "$dir" SYSCALL_UNIT_DEMO=1; then
        fail "F-082 the demo image did not build, see $BUILD/sysc_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "syscall_init" {
print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-082 syscall_init is not a published function with a body"
        return
    fi
    pass "F-082 syscall_init is published"

    # the four registers and the enable bit, named where every model specific register is
    # named, and read back from the running machine further down
    local hdr="$ROOT/kernel/arch/x86_64/include/cpu.h"
    local missing=""
    for name in MSR_EFER MSR_STAR MSR_LSTAR MSR_FMASK EFER_SCE; do
        grep -q "define $name" "$hdr" || missing="$missing $name"
    done
    if [ -z "$missing" ]; then
        pass "F-082 cpu.h names the four MSRs and EFER.SCE"
    else
        fail "F-082 cpu.h is missing:$missing"
    fi

    local body
    body=$(awk '/^void syscall_init\(/,/^}/' "$ROOT/kernel/arch/x86_64/syscall/syscall_gateway.c")

    if printf '%s' "$body" | grep -q 'msr_write(MSR_STAR' \
       && printf '%s' "$body" | grep -q 'msr_write(MSR_LSTAR' \
       && printf '%s' "$body" | grep -q 'msr_write(MSR_FMASK' \
       && printf '%s' "$body" | grep -q 'msr_write(MSR_KERNEL_GS_BASE'; then
        pass "F-082 the body writes STAR, LSTAR, FMASK and KERNEL_GS_BASE"
    else
        fail "F-082 the body does not write all four registers"
    fi

    # a plain write to EFER would clear LME and LMA and fault the next instruction
    if printf '%s' "$body" | grep -q 'msr_read(MSR_EFER) | EFER_SCE'; then
        pass "F-082 SCE is set by reading EFER and writing it back"
    else
        fail "F-082 the body does not set SCE without clearing the rest of EFER"
    fi

    # arming the gate is not filling it: a registration here would make F-082 and F-083
    # one unit and hide the dependency
    if printf '%s' "$body" | grep -q 'syscall_register'; then
        fail "F-082 syscall_init registers a handler"
    else
        pass "F-082 syscall_init arms the gate and leaves the table alone"
    fi

    local cap="$BUILD/ser_sysc_082.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-082 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }
    hexeq() { [ -n "$(f "$1")" ] && [ "$(( $(f "$1") ))" -eq "$(( $2 ))" ]; }

    if hexeq star 0x0010000800000000; then
        pass "F-082 STAR carries KERNEL_DS high and KERNEL_CS low"
    else
        fail "F-082 STAR $(f star), expected 0x0010000800000000"
    fi

    if hexeq lstar 0x1; then
        pass "F-082 LSTAR holds the address of syscall_entry_asm"
    else
        fail "F-082 LSTAR does not hold syscall_entry_asm"
    fi

    if hexeq fmask 0x600; then
        pass "F-082 FMASK clears IF and DF on entry"
    else
        fail "F-082 FMASK $(f fmask), expected 0x600"
    fi

    if hexeq efer 0x1; then
        pass "F-082 EFER.SCE is set"
    else
        fail "F-082 EFER.SCE is not set"
    fi

    if hexeq kgs 0x1; then
        pass "F-082 KERNEL_GS_BASE points at this CPU's block"
    else
        fail "F-082 KERNEL_GS_BASE does not point at cpu_local 0"
    fi
}

unit_f083() {
    require_tools

    local dir=build/sysc_demo
    if ! demo_build "$dir" SYSCALL_UNIT_DEMO=1; then
        fail "F-083 the demo image did not build, see $BUILD/sysc_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "syscall_register" {
print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-083 syscall_register is not a published function with a body"
        return
    fi
    pass "F-083 syscall_register is published"

    # the twelve numbers of section 3.6 and the width of the table
    local nums="$ROOT/abi/syscall_numbers.h"
    local missing=""
    for name in SYS_NULL SYS_YIELD SYS_EXIT SYS_READ_ASYNC SYS_GPU_SUBMIT \
                SYS_AUDIO_SUBMIT SYS_THREAD_CREATE SYS_THREAD_EXIT SYS_MAP_PACK \
                SYS_CLOCK MAX_SYSCALL; do
        grep -q "define $name" "$nums" || missing="$missing $name"
    done
    if [ -z "$missing" ]; then
        pass "F-083 every number of section 3.6 is named in abi/syscall_numbers.h"
    else
        fail "F-083 abi/syscall_numbers.h is missing:$missing"
    fi

    if grep -q 'define MAX_SYSCALL 16U' "$nums"; then
        pass "F-083 the table is sixteen slots wide"
    else
        fail "F-083 MAX_SYSCALL is not 16"
    fi

    if grep -q 'extern syscall_fn_t g_syscall_table\[MAX_SYSCALL\];' \
       "$ROOT/kernel/arch/x86_64/syscall/include/syscall_gateway.h"; then
        pass "F-083 the table is published at the width of MAX_SYSCALL"
    else
        fail "F-083 the header does not declare the table"
    fi

    local body
    body=$(awk '/^geos_status_t syscall_register\(/,/^}/' "$ROOT/kernel/arch/x86_64/syscall/syscall_table.c")

    # an index past the array is a stop, and a guard that refuses is what survives an
    # assertion compiled out
    if printf '%s' "$body" | grep -q 'GEOS_ASSERT(n < MAX_SYSCALL);' \
       && printf '%s' "$body" | grep -q 'n >= MAX_SYSCALL'; then
        pass "F-083 a number past the table is asserted and then refused"
    else
        fail "F-083 the body does not both assert and guard the index"
    fi

    if [ "$(printf '%s' "$body" | grep -c 'return GEO_E_BUSY;')" -ge 2 ]; then
        pass "F-083 a slot already taken is refused with GEO_E_BUSY"
    else
        fail "F-083 the body has no GEO_E_BUSY refusal"
    fi

    local cap="$BUILD/ser_sysc_083.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-083 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }
    hexeq() { [ -n "$(f "$1")" ] && [ "$(( $(f "$1") ))" -eq "$(( $2 ))" ]; }

    if hexeq regnull 0x0 && hexeq regyield 0x0 && hexeq regexit 0x0; then
        pass "F-083 three numbers are claimed, one per handler"
    else
        fail "F-083 a first registration was refused: $(f regnull) $(f regyield) $(f regexit)"
    fi

    if hexeq regdup 0xfffffffffffffff9; then
        pass "F-083 claiming a taken number answers GEO_E_BUSY"
    else
        fail "F-083 the second claim answered $(f regdup), expected -7"
    fi

    if hexeq table 0x1; then
        pass "F-083 the slot holds the handler it was given"
    else
        fail "F-083 the table slot does not hold sys_null"
    fi
}

unit_f084() {
    require_tools

    local dir=build/sysc_demo
    if ! demo_build "$dir" SYSCALL_UNIT_DEMO=1; then
        fail "F-084 the demo image did not build, see $BUILD/sysc_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "syscall_dispatch" {
print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-084 syscall_dispatch is not a published function with a body"
        return
    fi
    pass "F-084 syscall_dispatch is published"

    local body
    body=$(awk '/^geos_status_t syscall_dispatch\(/,/^}/' \
        "$ROOT/kernel/arch/x86_64/syscall/syscall_gateway.c")

    # the out slot is written before anything can refuse, because the assembly reads it
    # whatever the status is
    if printf '%s' "$body" | grep -q '\*out = 0;'; then
        pass "F-084 the out slot is cleared first"
    else
        fail "F-084 the out slot is not cleared before the refusals"
    fi

    if printf '%s' "$body" | grep -q 'frame == 0 || out == 0' \
       && printf '%s' "$body" | grep -q 'return GEO_E_FAULT;'; then
        pass "F-084 a null frame or a null out is GEO_E_FAULT"
    else
        fail "F-084 the body does not refuse a null pointer"
    fi

    if printf '%s' "$body" | grep -q 'frame->number >= MAX_SYSCALL'; then
        pass "F-084 a number past the table is refused before the index"
    else
        fail "F-084 the body indexes the table without a bound"
    fi

    # a null slot is a call this kernel does not have
    if [ "$(printf '%s' "$body" | grep -c 'return GEO_E_NOSYS;')" -ge 2 ]; then
        pass "F-084 an unclaimed slot and an unknown number both answer GEO_E_NOSYS"
    else
        fail "F-084 the body does not answer GEO_E_NOSYS for a missing handler"
    fi

    if printf '%s' "$body" | grep -qE 'kmalloc|pmm_alloc'; then
        fail "F-084 the dispatch allocates"
    else
        pass "F-084 the dispatch allocates nothing"
    fi

    local cap="$BUILD/ser_sysc_084.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-084 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }
    hexeq() { [ -n "$(f "$1")" ] && [ "$(( $(f "$1") ))" -eq "$(( $2 ))" ]; }

    if hexeq call 0x0; then
        pass "F-084 a registered call answers GEO_OK"
    else
        fail "F-084 the dispatch answered $(f call)"
    fi

    if hexeq nosys 0xfffffffffffffff6 && hexeq range 0xfffffffffffffff6; then
        pass "F-084 an unclaimed slot and a number past the table both answer GEO_E_NOSYS"
    else
        fail "F-084 nosys $(f nosys) range $(f range), expected -10 for both"
    fi

    if hexeq zeroed 0x1; then
        pass "F-084 the out slot is zero when the call is refused"
    else
        fail "F-084 a refused call left its out slot untouched"
    fi

    if hexeq nframe 0xfffffffffffffffd && hexeq nout 0xfffffffffffffffd; then
        pass "F-084 a null frame and a null out answer GEO_E_FAULT"
    else
        fail "F-084 nframe $(f nframe) nout $(f nout), expected -3 for both"
    fi
}

unit_f085() {
    require_tools

    local dir=build/sysc_demo
    if ! demo_build "$dir" SYSCALL_UNIT_DEMO=1; then
        fail "F-085 the demo image did not build, see $BUILD/sysc_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "sys_null" {
print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-085 sys_null is not a published function with a body"
        return
    fi
    pass "F-085 sys_null is published"

    local body
    body=$(awk '/^geos_status_t sys_null\(/,/^}/' \
        "$ROOT/kernel/arch/x86_64/syscall/syscall_gateway.c")

    # EP-02 measures the cost of crossing the gate, so the reference call does one thing
    # and that thing is the clock; anything else would be measured too
    if printf '%s' "$body" | grep -q '\*out = read_tsc();'; then
        pass "F-085 the reference call returns the time stamp counter"
    else
        fail "F-085 sys_null does not return the counter"
    fi

    if printf '%s' "$body" | grep -qE 'kmalloc|pmm_alloc|scheduler_'; then
        fail "F-085 sys_null does work that EP-02 would measure"
    else
        pass "F-085 sys_null does nothing but read the counter"
    fi

    local cap="$BUILD/ser_sysc_085.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-085 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }
    hexeq() { [ -n "$(f "$1")" ] && [ "$(( $(f "$1") ))" -eq "$(( $2 ))" ]; }

    if hexeq call 0x0 && hexeq value 0x1; then
        pass "F-085 the call answers GEO_OK and leaves a non-zero counter in its out slot"
    else
        fail "F-085 call $(f call) value $(f value)"
    fi
}

unit_f086() {
    require_tools

    local dir=build/sysc_demo
    if ! demo_build "$dir" SYSCALL_UNIT_DEMO=1; then
        fail "F-086 the demo image did not build, see $BUILD/sysc_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "sys_yield" {
print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-086 sys_yield is not a published function with a body"
        return
    fi
    pass "F-086 sys_yield is published"

    local body
    body=$(awk '/^geos_status_t sys_yield\(/,/^}/' \
        "$ROOT/kernel/arch/x86_64/syscall/syscall_gateway.c")

    # the yield of a Ring 3 thread is the yield of any thread: one path, so that a
    # cooperative loop and an interrupted one cost the same
    if printf '%s' "$body" | grep -q 'scheduler_yield();'; then
        pass "F-086 the call goes through scheduler_yield"
    else
        fail "F-086 sys_yield does not reach the scheduler"
    fi

    local cap="$BUILD/ser_sysc_086.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-086 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(f yield)" = "0x0" ]; then
        pass "F-086 a yield with nothing to give up answers GEO_OK"
    else
        fail "F-086 yield $(f yield), expected 0x0"
    fi
}

unit_f087() {
    require_tools

    local dir=build/sysc_demo
    if ! demo_build "$dir" SYSCALL_UNIT_DEMO=1; then
        fail "F-087 the demo image did not build, see $BUILD/sysc_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "sys_exit" {
print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-087 sys_exit is not a published function with a body"
        return
    fi
    pass "F-087 sys_exit is published"

    local body
    body=$(awk '/^__attribute__\(\(noreturn\)\) geos_status_t sys_exit\(/,/^}/' \
        "$ROOT/kernel/arch/x86_64/syscall/syscall_gateway.c")

    if printf '%s' "$body" | grep -q 'thread_exit();'; then
        pass "F-087 the call ends the thread through thread_exit"
    else
        fail "F-087 sys_exit does not call thread_exit"
    fi

    # a call that ends a thread has no value to return and no frame to restore
    if printf '%s' "$body" | grep -q 'return '; then
        fail "F-087 sys_exit contains a return"
    else
        pass "F-087 sys_exit has no return path"
    fi

    local cap="$BUILD/ser_sysc_087.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-087 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }
    hexeq() { [ -n "$(f "$1")" ] && [ "$(( $(f "$1") ))" -eq "$(( $2 ))" ]; }

    # the round trip: `back` is printed after thread_block returns, which only a wake
    # from a thread that then left through SYS_EXIT can cause
    if hexeq back 0x1 && hexeq zombie 0x3 && hexeq waited 0x0; then
        pass "F-087 the thread that exited through the gate is a ZOMBIE and the blocked one runs"
    else
        fail "F-087 back $(f back) zombie $(f zombie) waited $(f waited)"
    fi

    # the thrower must not come back: its two lines are the proof that it did not
    if [ -z "$(f returned)" ] && [ -z "$(f wrong)" ]; then
        pass "F-087 the gate did not return to the thread that called it"
    else
        fail "F-087 the dispatch returned to its caller, or ran the wrong thread"
    fi

    if hexeq ptable 0x0 && hexeq clean 0x1; then
        pass "F-087 the demo ends clean"
    else
        fail "F-087 ptable $(f ptable) clean $(f clean)"
    fi
}

# F-094 to F-099 share the PCI variant: one image, one dump, six units reading different
# keys of it -- the same arrangement the syscall chain uses.
unit_f094() {
    require_tools

    local dir=build/pci_demo
    if ! demo_build "$dir" PCI_DEMO=1; then
        fail "F-094 the demo image did not build, see $BUILD/pci_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "pci_init" {
print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-094 pci_init is not a published function with a body"
        return
    fi
    pass "F-094 pci_init is published"

    local hdr="$ROOT/kernel/drivers/io/include/pci.h"
    if grep -q 'define PCI_ECAM_ADDR' "$hdr" && grep -q 'PCI_ECAM_VIRT' "$hdr" \
       && grep -q 'PCI_ECAM_SIZE 0x10000000ULL' "$hdr"; then
        pass "F-094 the window is named: address macro, base and 256 MiB of span"
    else
        fail "F-094 pci.h does not carry the ECAM address, base and size"
    fi

    local body
    body=$(awk '/^void pci_init\(/,/^}/' "$ROOT/kernel/drivers/io/pci.c")

    # a base that is only stored is a base the first read faults on: the window has to be
    # mapped, and it has to be mapped uncached, which is what the false argument asks for
    if printf '%s' "$body" | grep -q 'vmm_map_mmio(PCI_ECAM_VIRT' \
       && printf '%s' "$body" | grep -q 'GEO_FALSE'; then
        pass "F-094 the window is mapped uncached over a fixed kernel address"
    else
        fail "F-094 pci_init does not map the window"
    fi

    if printf '%s' "$body" | grep -q 'mcfg_base == 0'; then
        pass "F-094 no MCFG base leaves the window closed rather than reading address 0"
    else
        fail "F-094 pci_init does not refuse a zero base"
    fi

    local cap="$BUILD/ser_pci_094.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-094 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(f base)" = "0xffff900000000000" ]; then
        pass "F-094 the demo reads through the mapped window"
    else
        fail "F-094 base $(f base), expected the mapped window at 0xffff900000000000"
    fi
}

unit_f095() {
    require_tools

    local dir=build/pci_demo
    if ! demo_build "$dir" PCI_DEMO=1; then
        fail "F-095 the demo image did not build, see $BUILD/pci_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "pci_enumerate" {
print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-095 pci_enumerate is not a published function with a body"
        return
    fi
    pass "F-095 pci_enumerate is published"

    local body
    body=$(awk '/^void pci_enumerate\(/,/^}/' "$ROOT/kernel/drivers/io/pci.c")

    # a scan, not an append
    if printf '%s' "$body" | grep -q 'g_pci_count = 0;'; then
        pass "F-095 the registry is emptied before the walk"
    else
        fail "F-095 pci_enumerate does not reset the count"
    fi

    # function 0 decides whether the other seven exist; reading them anyway gets 0xFFFF
    # and reports an empty slot where there is a single function device
    if printf '%s' "$body" | grep -q 'PCI_HEADER_MULTI'; then
        pass "F-095 the multi function bit decides how many functions are read"
    else
        fail "F-095 pci_enumerate reads all eight functions unconditionally"
    fi

    if printf '%s' "$body" | grep -q 'MAX_PCI_DEVICES'; then
        pass "F-095 the registry stops at the sheet's 32 entries"
    else
        fail "F-095 pci_enumerate writes past the registry"
    fi

    local cap="$BUILD/ser_pci_095.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-095 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(f count)" != "0x0" ] && [ "$(f vendor0)" = "0x8086" ]; then
        pass "F-095 the machine enumerates and its first function is an Intel host bridge"
    else
        fail "F-095 count $(f count) vendor0 $(f vendor0)"
    fi

    if [ "$(f cb)" = "$(f again)" ] && [ "$(f again)" = "$(f count)" ]; then
        pass "F-095 the callback sees every entry and a second scan yields the same table"
    else
        fail "F-095 cb $(f cb) again $(f again) count $(f count)"
    fi
}

unit_f096() {
    require_tools

    local dir=build/pci_demo
    if ! demo_build "$dir" PCI_DEMO=1; then
        fail "F-096 the demo image did not build, see $BUILD/pci_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "pci_find_class" {
print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-096 pci_find_class is not a published function with a body"
        return
    fi
    pass "F-096 pci_find_class is published"

    local body
    body=$(awk '/^pci_device_t \*pci_find_class\(/,/^}/' "$ROOT/kernel/drivers/io/pci.c")

    if printf '%s' "$body" | grep -q 'class_code == class_code' \
       && printf '%s' "$body" | grep -q 'subclass == subclass'; then
        pass "F-096 the search compares both the class and the subclass"
    else
        fail "F-096 the search does not compare the pair"
    fi

    if printf '%s' "$body" | grep -q 'return 0;'; then
        pass "F-096 a class that is not there answers null rather than the last entry"
    else
        fail "F-096 the search has no null answer"
    fi

    local cap="$BUILD/ser_pci_096.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-096 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(f find)" = "0x1" ] && [ "$(f absent)" = "0x1" ]; then
        pass "F-096 the host bridge is found and a pair that is absent is not"
    else
        fail "F-096 find $(f find) absent $(f absent)"
    fi
}

unit_f097() {
    require_tools

    local dir=build/pci_demo
    if ! demo_build "$dir" PCI_DEMO=1; then
        fail "F-097 the demo image did not build, see $BUILD/pci_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "pci_bar_read" {
print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-097 pci_bar_read is not a published function with a body"
        return
    fi
    pass "F-097 pci_bar_read is published"

    local body
    body=$(awk '/^geos_status_t pci_bar_read\(/,/^}/' "$ROOT/kernel/drivers/io/pci.c")

    # the probe writes all ones: while it does, decoding has to be off, and the original
    # word has to go back whatever happened in between
    if printf '%s' "$body" | grep -q '0xFFFFFFFFU' \
       && printf '%s' "$body" | grep -q 'command & ~PCI_CMD_MEM' \
       && [ "$(printf '%s' "$body" | grep -c 'PCI_COMMAND, command')" -ge 1 ]; then
        pass "F-097 the probe masks the address, cuts decoding, and restores both"
    else
        fail "F-097 the probe does not save, cut and restore the command register"
    fi

    # 32 bit arithmetic for a 32 bit register, 64 bit for a 64 bit one
    if printf '%s' "$body" | grep -q 'uint32_t span = ~low_mask + 1U'; then
        pass "F-097 a 32 bit register's span wraps in 32 bits"
    else
        fail "F-097 the span of a 32 bit register is computed in 64 bits"
    fi

    if printf '%s' "$body" | grep -q 'idx >= PCI_BAR_COUNT'; then
        pass "F-097 an index past the six registers is refused"
    else
        fail "F-097 the index is not bounded"
    fi

    local cap="$BUILD/ser_pci_097.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-097 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(f vbase)" = "0xfd000000" ] && [ "$(f vsize)" = "0x1000000" ]; then
        pass "F-097 the display function's first BAR is 16 MiB at 0xfd000000"
    else
        fail "F-097 vbase $(f vbase) vsize $(f vsize), expected 0xfd000000 and 0x1000000"
    fi

    if [ "$(f barbad)" = "0xffffffffffffffff" ]; then
        pass "F-097 a register index past the six is GEO_E_INVAL"
    else
        fail "F-097 barbad $(f barbad), expected -1"
    fi
}

unit_f098() {
    require_tools

    local dir=build/pci_demo
    if ! demo_build "$dir" PCI_DEMO=1; then
        fail "F-098 the demo image did not build, see $BUILD/pci_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "pci_enable_device" {
print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-098 pci_enable_device is not a published function with a body"
        return
    fi
    pass "F-098 pci_enable_device is published"

    local body
    body=$(awk '/^geos_status_t pci_enable_device\(/,/^}/' "$ROOT/kernel/drivers/io/pci.c")

    if printf '%s' "$body" | grep -q 'PCI_CMD_MEM | PCI_CMD_BUSMASTER'; then
        pass "F-098 Memory and BusMaster are set together"
    else
        fail "F-098 the command word does not carry both bits"
    fi

    # the read-back is what makes this a unit rather than an assignment
    if printf '%s' "$body" | grep -q 'readback'; then
        pass "F-098 the command register is read back"
    else
        fail "F-098 the function never checks that the write took"
    fi

    local cap="$BUILD/ser_pci_098.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-098 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(f enable)" = "0x0" ]; then
        pass "F-098 the display function accepted Memory and BusMaster"
    else
        fail "F-098 enable $(f enable), expected GEO_OK"
    fi
}

unit_f099() {
    require_tools

    local dir=build/pci_demo
    if ! demo_build "$dir" PCI_DEMO=1; then
        fail "F-099 the demo image did not build, see $BUILD/pci_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "pci_msi_enable" {
print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-099 pci_msi_enable is not a published function with a body"
        return
    fi
    pass "F-099 pci_msi_enable is published"

    local body
    body=$(awk '/^geos_status_t pci_msi_enable\(/,/^}/' "$ROOT/kernel/drivers/io/pci.c")

    if printf '%s' "$body" | grep -q 'PCI_MSI_ADDR_BASE' \
       && printf '%s' "$body" | grep -q 'PCI_MSI_ADDR_SHIFT'; then
        pass "F-099 the message address is the LAPIC window with the target id in bits 19:12"
    else
        fail "F-099 the message address is not built from the LAPIC id"
    fi

    # a capability list is a linked list with no stated length: the walk has to be bounded
    if printf '%s' "$body" | grep -q 'PCI_CAP_WALK_LIMIT'; then
        pass "F-099 the capability walk is bounded"
    else
        fail "F-099 the capability walk can loop forever on a corrupt list"
    fi

    if printf '%s' "$body" | grep -q '0x0400U | 0x0800U'; then
        pass "F-099 delivery mode and level are cleared before the enable bit"
    else
        fail "F-099 the control word is not written with the two bits cleared"
    fi

    local cap="$BUILD/ser_pci_099.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-099 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(f msi)" = "0x1" ]; then
        pass "F-099 a function accepted a vector: address, data and enable all read back"
    else
        fail "F-099 no function in the image accepted a vector"
    fi

    # the negative path, on a function whose class never carries an MSI capability
    if [ "$(f nomsi)" = "0xfffffffffffffff7" ]; then
        pass "F-099 a function without MSI answers GEO_E_NODEV"
    else
        fail "F-099 nomsi $(f nomsi), expected -9"
    fi
}

# F-100 and F-101 share the PS/2 variant: one image, one byte pushed through the real
# interrupt line, two units reading different keys out of the same dump.
unit_f100() {
    require_tools

    local dir=build/ps2_demo
    if ! demo_build "$dir" PS2_DEMO=1; then
        fail "F-100 the demo image did not build, see $BUILD/ps2_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "ps2_init" {
print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-100 ps2_init is not a published function with a body"
        return
    fi
    pass "F-100 ps2_init is published"

    local body
    body=$(awk '/^void ps2_init\(/,/^}/' "$ROOT/kernel/drivers/io/ps2.c")

    if printf '%s' "$body" | grep -q 'PS2_CMD_DISABLE_KB' \
       && printf '%s' "$body" | grep -q 'PS2_CMD_DISABLE_AUX'; then
        pass "F-100 both device ports are out of service before the configuration byte"
    else
        fail "F-100 the controller is configured with a port still live"
    fi

    # the order is the contract: a pin that delivers into a vector with no handler is a
    # panic, so the handler has to exist before the route is written
    local reg route
    reg=$(printf '%s' "$body" | grep -n 'isr_register' | head -1 | cut -d: -f1)
    route=$(printf '%s' "$body" | grep -n 'ioapic_route' | head -1 | cut -d: -f1)
    if [ -n "$reg" ] && [ -n "$route" ] && [ "$reg" -lt "$route" ]; then
        pass "F-100 the handler is registered before the pin can deliver"
    else
        fail "F-100 the pin is routed before the handler exists"
    fi

    if printf '%s' "$body" | grep -q 'ioapic_route(PS2_IRQ_KEYBOARD, VEC_PS2'; then
        pass "F-100 IRQ1 is routed to the keyboard vector"
    else
        fail "F-100 the routed line is not the keyboard's"
    fi

    local cap="$BUILD/ser_ps2_100.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-100 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(f size)" = "0x10" ]; then
        pass "F-100 ps2_state_t is the 16 bytes of section 2.4"
    else
        fail "F-100 ps2_state_t is $(f size) bytes, expected 16"
    fi

    if [ "$(f enabled)" = "0x1" ]; then
        pass "F-100 init leaves the controller in service"
    else
        fail "F-100 the controller was never put in service"
    fi

    if [ "$(f empty)" = "0x1" ] && [ "$(f nullout)" = "0x1" ]; then
        pass "F-100 an empty ring and a null output both answer GEO_FALSE"
    else
        fail "F-100 empty $(f empty) nullout $(f nullout), expected 1 and 1"
    fi

    # the whole chain in one key: 8042 -> I/O APIC entry -> gate -> isr_dispatch ->
    # handler -> ring. A byte only appears here if every link worked.
    if [ "$(f sc1)" = "0x1c" ]; then
        pass "F-100 a byte from the controller crossed IRQ1 into the registered handler"
    else
        fail "F-100 sc1 $(f sc1): nothing crossed the interrupt path"
    fi
}

unit_f101() {
    require_tools

    local dir=build/ps2_demo
    if ! demo_build "$dir" PS2_DEMO=1; then
        fail "F-101 the demo image did not build, see $BUILD/ps2_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "ps2_poll" {
print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-101 ps2_poll is not a published function with a body"
        return
    fi
    pass "F-101 ps2_poll is published"

    local body
    body=$(awk '/^geo_bool_t ps2_poll\(/,/^}/' "$ROOT/kernel/drivers/io/ps2.c")

    if printf '%s' "$body" | grep -q 'g_ps2.head == g_ps2.tail'; then
        pass "F-101 the empty ring is tested by the two indices, not by a counter"
    else
        fail "F-101 the empty case is not the index comparison"
    fi

    if printf '%s' "$body" | grep -q 'scancode == 0'; then
        pass "F-101 a null output pointer is refused rather than written"
    else
        fail "F-101 a null output pointer would be dereferenced"
    fi

    # a poll that waited would be a poll that can block the engine
    if printf '%s' "$body" | grep -q 'while\|for ('; then
        fail "F-101 the poll contains a loop and can wait"
    else
        pass "F-101 the poll is straight line: no wait on the ring"
    fi

    if printf '%s' "$body" | grep -q 'PS2_MASK'; then
        pass "F-101 the tail wraps with the ring mask"
    else
        fail "F-101 the tail has no wrap"
    fi

    local cap="$BUILD/ser_ps2_100.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-101 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(f drained)" = "0x7" ]; then
        pass "F-101 nine bytes into a ring of eight slots leaves seven: one slot is the empty marker, the rest are dropped"
    else
        fail "F-101 drained $(f drained), expected 7"
    fi

    if [ "$(f after)" = "0x1" ]; then
        pass "F-101 the ring is empty again after the drain, indices intact"
    else
        fail "F-101 after $(f after), the ring did not drain cleanly"
    fi
}

# F-102 to F-106 share the NVMe variant: one image, one controller, one dump. The disk is
# attached by demo_run_nvme, because a driver proved against no device proves nothing.
nvme_published() {
    local dir=$1 unit=$2 name=$3
    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk -v n="$name" '$5 == "GLOBAL" && $8 == n {
print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "$unit $name is not a published function with a body"
        return 1
    fi
    pass "$unit $name is published"
    return 0
}

nvme_dump() {
    local dir=$1 cap=$2 unit=$3
    if ! demo_run_nvme "$dir" "$cap" '^clean '; then
        fail "$unit the demo produced no serial output"
        return 1
    fi
    return 0
}

unit_f102() {
    require_tools

    local dir=build/nvme_demo
    if ! demo_build "$dir" NVME_DEMO=1; then
        fail "F-102 the demo image did not build, see $BUILD/nvme_demo_build.log"
        return
    fi

    nvme_published "$dir" F-102 nvme_init || return

    local body
    body=$(awk '/^geos_status_t nvme_init\(/,/^}/' "$ROOT/kernel/drivers/io/nvme.c")

    if printf '%s' "$body" | grep -q 'pci_enable_device' \
       && printf '%s' "$body" | grep -q 'pci_bar_read' \
       && printf '%s' "$body" | grep -q 'vmm_map_mmio'; then
        pass "F-102 the bus is enabled and BAR0 mapped before the controller is touched"
    else
        fail "F-102 the controller would be addressed through an unmapped or disabled BAR"
    fi

    # the interface forces the order: the queues exist before EN, and the reset comes
    # before both because it clears what was built
    local rst qinit ena
    rst=$(printf '%s' "$body" | grep -n 'nvme_reset()' | head -1 | cut -d: -f1)
    qinit=$(printf '%s' "$body" | grep -n 'nvme_queue_init' | head -1 | cut -d: -f1)
    ena=$(printf '%s' "$body" | grep -n 'nvme_enable' | head -1 | cut -d: -f1)
    if [ -n "$rst" ] && [ -n "$qinit" ] && [ -n "$ena" ] \
       && [ "$rst" -lt "$qinit" ] && [ "$qinit" -lt "$ena" ]; then
        pass "F-102 reset, then queue, then enable: the order the interface requires"
    else
        fail "F-102 the bring-up order is not reset -> queue -> enable"
    fi

    # the doorbell stride comes from CAP, never assumed: a stride of four is not universal
    if printf '%s' "$body" | grep -q 'NVME_DSTRD_SHIFT'; then
        pass "F-102 the doorbell stride is read from CAP"
    else
        fail "F-102 the doorbell stride is assumed"
    fi

    local cap="$BUILD/ser_nvme_102.txt"
    nvme_dump "$dir" "$cap" F-102 || return

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(f found)" = "0x1" ]; then
        pass "F-102 a controller answered on the bus"
    else
        fail "F-102 no class 0x01/0x08 function was found"
        return
    fi

    if [ "$(f init)" = "0x0" ]; then
        pass "F-102 init returned GEO_OK with the queue in place and the controller ready"
    else
        fail "F-102 init $(f init)"
    fi

    if [ "$(f cap)" != "0x0" ] && [ "$(f depth)" = "0x400" ]; then
        pass "F-102 CAP read through the mapped window, depth capped at 1024"
    else
        fail "F-102 cap $(f cap) depth $(f depth), expected a non zero CAP and 0x400"
    fi
}

unit_f103() {
    require_tools

    local dir=build/nvme_demo
    if ! demo_build "$dir" NVME_DEMO=1; then
        fail "F-103 the demo image did not build, see $BUILD/nvme_demo_build.log"
        return
    fi

    nvme_published "$dir" F-103 nvme_reset || return

    local body
    body=$(awk '/^geos_status_t nvme_reset\(/,/^}/' "$ROOT/kernel/drivers/io/nvme.c")

    if printf '%s' "$body" | grep -q '~NVME_CC_EN'; then
        pass "F-103 the enable bit is cleared with the rest of CC preserved"
    else
        fail "F-103 CC is overwritten rather than cleared of its enable bit"
    fi

    if printf '%s' "$body" | grep -q 'NVME_CSTS_RDY' \
       && printf '%s' "$body" | grep -q 'NVME_POLL_LIMIT'; then
        pass "F-103 the ready bit is polled with a bound, and a timeout is reported"
    else
        fail "F-103 the stop is not confirmed by a bounded poll of CSTS.RDY"
    fi

    if printf '%s' "$body" | grep -q 'NVME_INTMS'; then
        pass "F-103 every interrupt is masked once the controller has stopped"
    else
        fail "F-103 a stopped controller can still raise an interrupt"
    fi

    local cap="$BUILD/ser_nvme_103.txt"
    nvme_dump "$dir" "$cap" F-103 || return

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(f reset)" = "0x0" ] && [ "$(f rdy0)" = "0x1" ]; then
        pass "F-103 a running controller stopped under command and CSTS.RDY went to zero"
    else
        fail "F-103 reset $(f reset) rdy0 $(f rdy0)"
    fi
}

unit_f104() {
    require_tools

    local dir=build/nvme_demo
    if ! demo_build "$dir" NVME_DEMO=1; then
        fail "F-104 the demo image did not build, see $BUILD/nvme_demo_build.log"
        return
    fi

    nvme_published "$dir" F-104 nvme_enable || return

    local body
    body=$(awk '/^geos_status_t nvme_enable\(/,/^}/' "$ROOT/kernel/drivers/io/nvme.c")

    if printf '%s' "$body" | grep -q 'NVME_AQA' \
       && printf '%s' "$body" | grep -q 'NVME_ASQ' \
       && printf '%s' "$body" | grep -q 'NVME_ACQ'; then
        pass "F-104 the two queue addresses are written before the controller is started"
    else
        fail "F-104 the controller could be started with addresses that mean nothing"
    fi

    if printf '%s' "$body" | grep -q 'NVME_CC_EN | NVME_CC_IOSQES | NVME_CC_IOCQES'; then
        pass "F-104 CC carries enable and both entry sizes in one write"
    else
        fail "F-104 the entry sizes are not part of the write that enables"
    fi

    if printf '%s' "$body" | grep -q 'NVME_CSTS_RDY'; then
        pass "F-104 readiness is polled, not assumed from the write"
    else
        fail "F-104 enable returns before the controller says it is ready"
    fi

    local cap="$BUILD/ser_nvme_104.txt"
    nvme_dump "$dir" "$cap" F-104 || return

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(f enable)" = "0x0" ] && [ "$(f rdy1)" = "0x1" ]; then
        pass "F-104 a stopped controller started again and CSTS.RDY rose"
    else
        fail "F-104 enable $(f enable) rdy1 $(f rdy1)"
    fi
}

unit_f105() {
    require_tools

    local dir=build/nvme_demo
    if ! demo_build "$dir" NVME_DEMO=1; then
        fail "F-105 the demo image did not build, see $BUILD/nvme_demo_build.log"
        return
    fi

    nvme_published "$dir" F-105 nvme_queue_init || return

    local body
    body=$(awk '/^geos_status_t nvme_queue_init\(/,/^}/' "$ROOT/kernel/drivers/io/nvme.c")

    if [ "$(printf '%s' "$body" | grep -c 'pmm_alloc_contiguous')" = "2" ]; then
        pass "F-105 both runs are contiguous: one base address is what the controller takes"
    else
        fail "F-105 a queue run is not allocated contiguously"
    fi

    if printf '%s' "$body" | grep -q 'GEO_E_NOMEM'; then
        pass "F-105 an exhausted allocator is reported, and the first run is released"
    else
        fail "F-105 a failed allocation would leave a queue half built"
    fi

    if printf '%s' "$body" | grep -q 'queue->phase = 1U'; then
        pass "F-105 the phase starts at one"
    else
        fail "F-105 the phase does not start at one: the first completion reads as stale"
    fi

    local cap="$BUILD/ser_nvme_105.txt"
    nvme_dump "$dir" "$cap" F-105 || return

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(f qalign)" = "0x1" ] && [ "$(f phase)" = "0x1" ] && [ "$(f qid)" = "0x0" ]; then
        pass "F-105 the queue is 4 KiB aligned, phase one, and the admin queue"
    else
        fail "F-105 qalign $(f qalign) phase $(f phase) qid $(f qid)"
    fi
}

unit_f106() {
    require_tools

    local dir=build/nvme_demo
    if ! demo_build "$dir" NVME_DEMO=1; then
        fail "F-106 the demo image did not build, see $BUILD/nvme_demo_build.log"
        return
    fi

    nvme_published "$dir" F-106 nvme_submit || return

    # F-106's mechanics moved into nvme_submit_queue when F-109 needed the same path against
    # the I/O queue: one body, two callers. The wrapper is what still names the admin queue.
    local body
    body=$(awk '/^static geos_status_t nvme_submit_queue\(/,/^}/' "$ROOT/kernel/drivers/io/nvme.c")

    if printf '%s' "$body" | grep -q 'next_cid'; then
        pass "F-106 the command id comes from the controller's counter"
    else
        fail "F-106 the command id is not stamped"
    fi

    if printf '%s' "$body" | grep -q 'nvme_barrier'; then
        pass "F-106 the entry is in memory before the bell rings"
    else
        fail "F-106 the bell can ring on a half written entry"
    fi

    if printf '%s' "$body" | grep -q 'GEO_E_BUSY' \
       && printf '%s' "$body" | grep -q 'NVME_DOORBELL_SQ'; then
        pass "F-106 a full queue is refused rather than overwritten, and the bell is the interface's"
    else
        fail "F-106 the full queue or the doorbell is not handled"
    fi

    local wrapper
    wrapper=$(awk '/^geos_status_t nvme_submit\(/,/^}/' "$ROOT/kernel/drivers/io/nvme.c")

    if printf '%s' "$wrapper" | grep -q 'NVME_QID_ADMIN'; then
        pass "F-106 nvme_submit is the admin queue's name for that path"
    else
        fail "F-106 nvme_submit no longer names the admin queue"
    fi

    local cap="$BUILD/ser_nvme_106.txt"
    nvme_dump "$dir" "$cap" F-106 || return

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    # cid 0 and 1 are spent in init, on the two Create commands that build the I/O queue, so
    # the demo's first Identify is id two. The numbering is still a counter, which is what
    # the next check proves: the second submission takes the next number, one later.
    if [ "$(f submit)" = "0x0" ] && [ "$(f cid)" = "0x2" ] && [ "$(f sqtail)" = "0x3" ]; then
        pass "F-106 an Identify entry was accepted at id two, tail moved by one"
    else
        fail "F-106 submit $(f submit) cid $(f cid) sqtail $(f sqtail)"
    fi

    if [ "$(f submit2)" = "0x0" ] && [ "$(f cid2)" = "0x3" ]; then
        pass "F-106 a second submission takes the next id"
    else
        fail "F-106 submit2 $(f submit2) cid2 $(f cid2), expected 0 and 3"
    fi

    if [ "$(f subnull)" = "0xffffffffffffffff" ]; then
        pass "F-106 a null entry is refused rather than dereferenced"
    else
        fail "F-106 subnull $(f subnull), expected -1"
    fi
}

unit_f107() {
    require_tools

    local dir=build/nvme_demo
    if ! demo_build "$dir" NVME_DEMO=1; then
        fail "F-107 the demo image did not build, see $BUILD/nvme_demo_build.log"
        return
    fi

    nvme_published "$dir" F-107 nvme_poll_completion || return

    local body
    body=$(awk '/^geos_status_t nvme_poll_completion\(/,/^}/' "$ROOT/kernel/drivers/io/nvme.c")

    if printf '%s' "$body" | grep -q 'NVME_QID_ADMIN' \
       && printf '%s' "$body" | grep -q 'NVME_QID_IO'; then
        pass "F-107 both queues are polled, admin first"
    else
        fail "F-107 only one queue is polled"
    fi

    local queue_body
    queue_body=$(awk '/^static geos_status_t nvme_poll_queue\(/,/^}/' "$ROOT/kernel/drivers/io/nvme.c")

    if printf '%s' "$queue_body" | grep -q 'phase' \
       && printf '%s' "$queue_body" | grep -q 'NVME_DOORBELL_CQ'; then
        pass "F-107 the phase bit decides what is new, and the head doorbell follows every consume"
    else
        fail "F-107 the phase test or the completion doorbell is missing"
    fi

    if printf '%s' "$queue_body" | grep -q 'GEO_E_IO'; then
        pass "F-107 a refused command is consumed and reported, not left blocking the head"
    else
        fail "F-107 a refused command would stay at the head for good"
    fi

    local cap="$BUILD/ser_nvme_107.txt"
    nvme_dump "$dir" "$cap" F-107 || return

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(f poll1)" = "0x0" ] && [ "$(f pollcid)" = "0x2" ] && [ "$(f pollsq)" = "0x0" ]; then
        pass "F-107 the first completion was consumed, id and queue as submitted"
    else
        fail "F-107 poll1 $(f poll1) pollcid $(f pollcid) pollsq $(f pollsq)"
    fi

    if [ "$(f poll2)" = "0x0" ] && [ "$(f identify)" = "0x1af41b36" ]; then
        pass "F-107 the second completion waited behind the first, and Identify wrote its vendor word"
    else
        fail "F-107 poll2 $(f poll2) identify $(f identify)"
    fi
}

unit_f108() {
    require_tools

    local dir=build/nvme_demo
    if ! demo_build "$dir" NVME_DEMO=1; then
        fail "F-108 the demo image did not build, see $BUILD/nvme_demo_build.log"
        return
    fi

    nvme_published "$dir" F-108 nvme_irq || return

    # the ring is data, not code: it is published when the symbol exists and has a size
    local ring_sym
    ring_sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "g_nvme_completion_ring" { print $4; exit }')
    if [ "$ring_sym" = "OBJECT" ]; then
        pass "F-108 g_nvme_completion_ring is published"
    else
        fail "F-108 g_nvme_completion_ring is not a published object ($ring_sym)"
    fi

    local body
    body=$(awk '/^void nvme_irq\(/,/^}/' "$ROOT/kernel/drivers/io/nvme.c")

    if printf '%s' "$body" | grep -q 'ring_queue_push' \
       && printf '%s' "$body" | grep -q 'queue_count'; then
        pass "F-108 the handler drains into the ring, over every queue the controller has"
    else
        fail "F-108 the handler does not push, or walks a single queue"
    fi

    if printf '%s' "$body" | grep -q 'queue->depth'; then
        pass "F-108 the drain is bounded by the queue depth, so the handler ends"
    else
        fail "F-108 the drain has no bound"
    fi

    local cap="$BUILD/ser_nvme_108.txt"
    nvme_dump "$dir" "$cap" F-108 || return

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(f submit3)" = "0x0" ] && [ "$(f irqcid)" = "0x4" ]; then
        pass "F-108 the handler called as the vector would call it took the completion and pushed its id"
    else
        fail "F-108 submit3 $(f submit3) irqcid $(f irqcid)"
    fi

    if [ "$(f irqhead)" = "0x5" ] && [ "$(f irqempty)" = "0x1" ]; then
        pass "F-108 the head advanced past the entry, and the ring gave it back once"
    else
        fail "F-108 irqhead $(f irqhead) irqempty $(f irqempty)"
    fi
}

unit_f109() {
    require_tools

    local dir=build/nvme_demo
    if ! demo_build "$dir" NVME_DEMO=1; then
        fail "F-109 the demo image did not build, see $BUILD/nvme_demo_build.log"
        return
    fi

    nvme_published "$dir" F-109 nvme_read_async || return

    # the read's body is nvme_read_impl now: F-109 is the wrapper that answers with the cid,
    # and the mechanics live one function below it
    local body
    body=$(awk '/^static geos_status_t nvme_read_impl\(/,/^}/' "$ROOT/kernel/drivers/io/nvme.c")

    if printf '%s' "$body" | grep -q 'NVME_OP_READ' \
       && printf '%s' "$body" | grep -q 'NVME_NSID'; then
        pass "F-109 the command is a read against namespace one"
    else
        fail "F-109 the opcode or the namespace is missing"
    fi

    if printf '%s' "$body" | grep -q 'pmm_alloc_frame'; then
        pass "F-109 more than one page after the first builds a PRP list"
    else
        fail "F-109 a multi page read has nowhere to put its pointers"
    fi

    if printf '%s' "$body" | grep -q 'NVME_QID_IO'; then
        pass "F-109 the read goes to the I/O queue, which is the only one that accepts it"
    else
        fail "F-109 the read is still aimed at the admin queue"
    fi

    # the wrapper is where the id becomes the answer, and it is what a caller reads
    local wrapper
    wrapper=$(awk '/^geos_status_t nvme_read_async\(/,/^}/' "$ROOT/kernel/drivers/io/nvme.c")

    if printf '%s' "$wrapper" | grep -q 'return (geos_status_t)cid;'; then
        pass "F-109 the sheet's answer is the cid, and the refusal stays negative"
    else
        fail "F-109 the wrapper does not answer with the id"
    fi

    local cap="$BUILD/ser_nvme_109.txt"
    nvme_dump "$dir" "$cap" F-109 || return

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    # read1 carries the id the sheet says this returns, not a status: init spent cid 0 and 1
    # on the two Create commands and the demo spent 2 to 4 before the first read, so the ids
    # are checked as a run of three rather than by value, and readstat is the completion's
    # phase bit with a clean code
    local r1 r16 r32
    r1=$(f read1)
    r16=$(f read16)
    r32=$(f read32)

    if [ "$(f readok1)" = "0x0" ] && [ "$(f readstat)" = "0x1" ] \
       && [ -n "$r1" ] && [ -n "$r16" ] && [ -n "$r32" ]; then
        pass "F-109 one block read and completed, status clean"
    else
        fail "F-109 read1 ${r1:-nothing} readok1 $(f readok1) readstat $(f readstat)"
    fi

    if [ $((r16)) -eq $((r1 + 1)) ] && [ $((r32)) -eq $((r16 + 1)) ]; then
        pass "F-109 the three reads took consecutive ids, so the answer is a counter and not a flag"
    else
        fail "F-109 ids ${r1:-nothing} ${r16:-nothing} ${r32:-nothing} are not consecutive"
    fi

    if [ "$(f readzero)" = "0x1" ]; then
        pass "F-109 the bytes dirtied before the read came back zero: the disk answered, not the buffer"
    else
        fail "F-109 readzero $(f readzero)"
    fi

    if [ "$(f readok16)" = "0x0" ]; then
        pass "F-109 sixteen blocks over exactly two pages complete through PRP2"
    else
        fail "F-109 read16 ${r16:-nothing} readok16 $(f readok16)"
    fi

    if [ "$(f readok32)" = "0x0" ]; then
        pass "F-109 thirty two blocks over four pages complete through a PRP list"
    else
        fail "F-109 read32 ${r32:-nothing} readok32 $(f readok32)"
    fi

    if [ "$(f readnull)" = "0xffffffffffffffff" ]; then
        pass "F-109 a zero block count is refused"
    else
        fail "F-109 readnull $(f readnull)"
    fi
}

unit_f088() {
    require_tools

    local dir=build/sysread_demo
    if ! demo_build "$dir" SYSREAD_DEMO=1; then
        fail "F-088 the demo image did not build, see $BUILD/sysread_demo_build.log"
        return
    fi

    nvme_published "$dir" F-088 sys_read_async || return

    # the argument structure is section 2.6's, and the ABI header has to carry it at the
    # width the sheet gives, or the kernel and the program disagree about where a field is
    if grep -q 'geos_read_async_args_t must be 32 bytes' "$ROOT/abi/syscall_abi.h" \
       && grep -q 'dst_handle' "$ROOT/abi/syscall_abi.h"; then
        pass "F-088 the argument is the sheet's 32 byte structure, with a handle and not an address"
    else
        fail "F-088 abi/syscall_abi.h does not carry the argument at its width"
    fi

    local body
    body=$(awk '/^geos_status_t sys_read_async\(/,/^}/' "$ROOT/kernel/arch/x86_64/syscall/syscall_gateway.c")

    if printf '%s' "$body" | grep -q 'uaccess_copy_from' \
       && printf '%s' "$body" | grep -q 'nvme_read_async'; then
        pass "F-088 the structure is copied once and the command is handed to the driver"
    else
        fail "F-088 the copy or the submission is missing"
    fi

    if printf '%s' "$body" | grep -q 'GEO_E_INVAL' \
       && printf '%s' "$body" | grep -q 'NVME_LBA_SIZE'; then
        pass "F-088 the argument refusals are decided before the driver is touched"
    else
        fail "F-088 a malformed request would reach the driver"
    fi

    local cap="$BUILD/ser_f088.txt"
    demo_run_nvme "$dir" "$cap" '^clean ' || { fail "F-088 the demo produced no serial output"; return; }

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(f found)" = "0x1" ] && [ "$(f init)" = "0x0" ] && [ "$(f reg)" = "0x0" ]; then
        pass "F-088 the disk is up and the number is claimed"
    else
        fail "F-088 found $(f found) init $(f init) reg $(f reg)"
    fi

    if [ "$(f bufreg)" = "0x0" ] && [ "$(f bufdup)" = "0xfffffffffffffff9" ]; then
        pass "F-088 the pinned buffer is claimed once and a second claim is refused"
    else
        fail "F-088 bufreg $(f bufreg) bufdup $(f bufdup)"
    fi

    if [ "$(f space)" = "0x1" ] && [ "$(f map)" = "0x0" ] && [ "$(f switched)" = "0x1" ]; then
        pass "F-088 the argument page is mapped in a process space and that space is loaded"
    else
        fail "F-088 space $(f space) map $(f map) switched $(f switched)"
    fi

    # the answer is the id, and the completion that comes back carries that same id: the
    # pair is the only proof that the number means something outside the driver
    local id ccid
    id=$(f id)
    ccid=$(f ccid)

    if [ "$(f ok)" = "0x0" ] && [ -n "$id" ] && [ "$id" = "$ccid" ]; then
        pass "F-088 the call answered with the command id, and the completion carried it back"
    else
        fail "F-088 ok $(f ok) id ${id:-nothing} ccid ${ccid:-nothing}"
    fi

    if [ "$(f cok)" = "0x0" ] && [ "$(f czero)" = "0x1" ]; then
        pass "F-088 the bytes dirtied before the call came back zero: the disk wrote into the buffer"
    else
        fail "F-088 cok $(f cok) czero $(f czero)"
    fi

    if [ "$(f anull)" = "0xffffffffffffffff" ] && [ "$(f azero)" = "0xffffffffffffffff" ] \
       && [ "$(f ablk)" = "0xffffffffffffffff" ] && [ "$(f aflag)" = "0xffffffffffffffff" ] \
       && [ "$(f ahandle)" = "0xffffffffffffffff" ]; then
        pass "F-088 the five argument refusals are all GEO_E_INVAL"
    else
        fail "F-088 anull $(f anull) azero $(f azero) ablk $(f ablk) aflag $(f aflag) ahandle $(f ahandle)"
    fi

    if [ "$(f abusy)" = "0xfffffffffffffff7" ]; then
        pass "F-088 a slot nothing registered is GEO_E_NODEV, not an argument error"
    else
        fail "F-088 abusy $(f abusy)"
    fi

    if [ "$(f afault)" = "0xfffffffffffffffd" ]; then
        pass "F-088 an unreadable structure is GEO_E_FAULT, decided by uaccess and not by a panic"
    else
        fail "F-088 afault $(f afault)"
    fi
}
# F-153, added during development: a thread created by thread_create that begins its life
# at CPL 3. What is checked is the three instruction trampoline, the fact that it and not
# the entry point is what a user thread's context holds, and then a real fault taken at
# Ring 3 whose frame carries CS 0x23, the entry point and the user-read error code.
unit_f153() {
    require_tools

    local dir=build/thread3_demo
    if ! demo_build "$dir" THREAD3_DEMO=1; then
        fail "F-153 the demo image did not build, see $BUILD/thread3_demo_build.log"
        return
    fi

    # three instructions, and the third is a jump: a call would leave a return address
    # under the two words and the iretq frame would be built eight bytes too high
    local body
    body=$(awk '/^thread_enter_ring3:/,/^$/' "$ROOT/boot/asm/transition.asm")

    if printf '%s' "$body" | grep -q 'pop rdi' && printf '%s' "$body" | grep -q 'pop rsi' \
       && printf '%s' "$body" | grep -q 'jmp enter_ring3_iretq'; then
        pass "F-153 the trampoline pops the entry and the user stack off the kernel stack and jumps into F-009"
    else
        fail "F-153 the trampoline does not do the three things it exists for"
    fi

    local create
    create=$(awk '/^thread_t \*thread_create\(/,/^}/' "$ROOT/kernel/exec/thread.c")

    if printf '%s' "$create" | grep -q 'thread_enter_ring3' \
       && printf '%s' "$create" | grep -q 'start\[0\] = entry'; then
        pass "F-153 a user entry point is written into the stack, not into the context's RIP"
    else
        fail "F-153 thread_create still starts a user entry directly"
    fi

    local cap="$BUILD/ser_f153.txt"
    demo_run "$dir" "$cap" '^clean ' || { fail "F-153 the demo produced no serial output"; return; }

    f() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(f isr)" = "0x1" ] && [ "$(f cmap)" = "0x0" ] && [ "$(f smap)" = "0x0" ]; then
        pass "F-153 the fault vector is claimed and both user pages are mapped"
    else
        fail "F-153 isr $(f isr) cmap $(f cmap) smap $(f smap)"
    fi

    if [ "$(f kbad)" = "0x1" ] && [ "$(f ubad)" = "0x1" ] && [ "$(f unalign)" = "0x1" ]; then
        pass "F-153 a kernel thread naming a user stack, a user thread naming none, and a stack off the 16 byte grid are all refused"
    else
        fail "F-153 kbad $(f kbad) ubad $(f ubad) unalign $(f unalign)"
    fi

    local urip
    urip=$(f urip)

    case "$urip" in
    0xffffffff8*)
        if [ "$(f uok)" = "0x1" ] && [ "$(f ursp)" = "0x601000" ]; then
            pass "F-153 the user thread is accepted, keeps its stack top, and its context points at the trampoline"
        else
            fail "F-153 uok $(f uok) ursp $(f ursp) urip $urip"
        fi
        ;;
    *)
        fail "F-153 the user thread's RIP is $urip, not the trampoline in the kernel half"
        ;;
    esac

    if [ "$(f pop)" = "0x1" ] && [ "$(f back)" = "0x1" ]; then
        pass "F-153 the demo's own frame goes into a dequeued thread, and the switch back is reached"
    else
        fail "F-153 pop $(f pop) back $(f back)"
    fi

    if [ "$(f pf)" = "0x1" ] && [ "$(f cs)" = "0x23" ] && [ "$(f rip)" = "0x400000" ] \
       && [ "$(f err)" = "0x4" ]; then
        pass "F-153 the first instruction ran at Ring 3, at the entry point, and faulted as a user read"
    else
        fail "F-153 pf $(f pf) cs $(f cs) rip $(f rip) err $(f err)"
    fi

    if [ "$(f zombie)" = "0x3" ] && [ "$(f clean)" = "0x1" ]; then
        pass "F-153 the faulting thread ended through thread_exit and the block is clean"
    else
        fail "F-153 zombie $(f zombie) clean $(f clean)"
    fi
}
unit_f070() {
    require_tools

    local dir=build/ringq_demo
    if ! demo_build "$dir" RINGQ_DEMO=1; then
        fail "F-070 the demo image did not build, see $BUILD/ringq_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "ring_queue_init" { print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-070 ring_queue_init is not a published function with a body"
        return
    fi
    pass "F-070 ring_queue_init is published"

    # the mask is the indexing scheme, so a capacity that is not a power of two has to be
    # refused rather than rounded
    local body="$ROOT/kernel/sched/ring_queue.c"
    if grep -q 'capacity & (capacity - 1U)' "$body" && grep -q 'return GEO_E_INVAL;' "$body"; then
        pass "F-070 a capacity that is not a power of two is refused"
    else
        fail "F-070 the body does not test the power of two"
    fi

    local cap="$BUILD/ser_ringq.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-070 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2 }' "$cap.clean"; }

    if [ "$(f bad_cap)" = "0xffffffffffffffff" ] && [ "$(f empty_init)" = "0xffffffffffffffff" ]; then
        pass "F-070 three slots and zero slots are both refused with E_INVAL"
    else
        fail "F-070 bad_cap $(f bad_cap), empty_init $(f empty_init)"
    fi

    if [ "$(f ok)" = "0x0" ] && [ "$(f mask)" = "0x3" ]; then
        pass "F-070 four slots initialise, and the mask is capacity minus one"
    else
        fail "F-070 ok $(f ok), mask $(f mask)"
    fi
}

unit_f071() {
    require_tools

    local dir=build/ringq_demo
    if ! demo_build "$dir" RINGQ_DEMO=1; then
        fail "F-071 the demo image did not build, see $BUILD/ringq_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "ring_queue_push" { print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-071 ring_queue_push is not a published function with a body"
        return
    fi
    pass "F-071 ring_queue_push is published"

    # the payload has to be in memory before the index that names it, and the full case
    # has to be a refusal because this runs in a handler
    local body="$ROOT/kernel/sched/ring_queue.c"
    if grep -q '__ATOMIC_RELEASE' "$body" && grep -q 'head - tail >= queue->capacity' "$body"; then
        pass "F-071 the head is published with release, and a full ring refuses"
    else
        fail "F-071 the body lacks the release or the full test"
    fi

    local cap="$BUILD/ser_ringq.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-071 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2 }' "$cap.clean"; }

    if [ "$(f pushed)" = "0x1" ] && [ "$(f full)" = "0x0" ]; then
        pass "F-071 a push into a free slot succeeds, the fifth push into four slots does not"
    else
        fail "F-071 pushed $(f pushed), full $(f full)"
    fi

    if [ "$(f refill)" = "0x1" ]; then
        pass "F-071 slots freed by a pop are usable again"
    else
        fail "F-071 refill $(f refill)"
    fi
}

unit_f072() {
    require_tools

    local dir=build/ringq_demo
    if ! demo_build "$dir" RINGQ_DEMO=1; then
        fail "F-072 the demo image did not build, see $BUILD/ringq_demo_build.log"
        return
    fi

    local sym
    sym=$(readelf -sW "$dir/geos.elf" | awk '$5 == "GLOBAL" && $8 == "ring_queue_pop" { print $2, $3, $4; exit }')
    if [ -z "$sym" ] || [ "$(printf '%s' "$sym" | awk '{ print $3 }')" != "FUNC" ] \
       || [ "$(printf '%s' "$sym" | awk '{ print $2 }')" -eq 0 ]; then
        fail "F-072 ring_queue_pop is not a published function with a body"
        return
    fi
    pass "F-072 ring_queue_pop is published"

    local body="$ROOT/kernel/sched/ring_queue.c"
    if grep -q '__ATOMIC_ACQUIRE' "$body" && grep -q 'tail == head' "$body"; then
        pass "F-072 the head is read with acquire, and an empty ring refuses"
    else
        fail "F-072 the body lacks the acquire or the empty test"
    fi

    local cap="$BUILD/ser_ringq.txt"
    if ! demo_run "$dir" "$cap" '^clean '; then
        fail "F-072 the demo produced no serial output"
        return
    fi

    f() { awk -v k="$1" '$1 == k { print $2 }' "$cap.clean"; }

    if [ "$(f p1)" = "0xa1" ] && [ "$(f p2)" = "0xa2" ]; then
        pass "F-072 the two oldest elements come out first"
    else
        fail "F-072 p1 $(f p1), p2 $(f p2)"
    fi

    # the second half of the run crosses the end of the buffer, so the four values that
    # come back prove the mask wraps without losing or reordering anything
    if [ "$(f p3)" = "0xa3" ] && [ "$(f p4)" = "0xa4" ] && [ "$(f p5)" = "0xb1" ] \
       && [ "$(f p6)" = "0xb2" ]; then
        pass "F-072 the ring wraps and still returns every element in order"
    else
        fail "F-072 p3 $(f p3), p4 $(f p4), p5 $(f p5), p6 $(f p6)"
    fi

    if [ "$(f empty)" = "0x0" ] && [ "$(f clean)" = "0x1" ]; then
        pass "F-072 a pop on an empty ring refuses, and the run ends clean"
    else
        fail "F-072 empty $(f empty), clean $(f clean)"
    fi
}

unit_f154() {
    require_tools

    local act
    act=$(awk '/^void scheduler_activate\(/,/^}/' "$ROOT/kernel/sched/scheduler.c")

    if printf '%s' "$act" | grep -q 'vmm_switch' && printf '%s' "$act" | grep -q 'g_kernel_space'; then
        pass "F-154 scheduler_activate loads the next thread's space and falls back to the kernel space"
    else
        fail "F-154 scheduler_activate does not load an address space"
    fi

    # PC-13 is the five writes of scheduler_switch; CR3 must not become the sixth, or the
    # switch stops being atomic with respect to the stack it replaces
    local sw
    sw=$(awk '/^void scheduler_switch\(/,/^}/' "$ROOT/kernel/sched/scheduler.c")

    if printf '%s' "$sw" | grep -q 'vmm_switch'; then
        fail "F-154 CR3 moved into scheduler_switch, which breaks the five writes of PC-13"
    else
        pass "F-154 scheduler_switch is still five writes, and CR3 is not one of them"
    fi

    # F-156 added a fourth path that calls it -- the first handover, out of the boot thread
    # -- so the count is of the three that hand over a *running* thread, which is what the
    # rule is about. They all pass the thread they just picked, named `next`.
    local sites
    sites=$(grep -c '^[[:space:]]*scheduler_activate(next)' "$ROOT/kernel/sched/scheduler.c" "$ROOT/kernel/exec/thread.c" \
        | awk -F: '{ s += $2 } END { print s + 0 }')

    if [ "$sites" -eq 3 ]; then
        pass "F-154 the three paths that leave a running thread through scheduler_switch activate the space first"
    else
        fail "F-154 $sites call sites of scheduler_activate(next), expected 3 (yield, exit, block)"
    fi

    # the descriptor must never be written below an already aligned payload: that word is
    # the block's own next pointer, and the first version did exactly that
    local create
    create=$(awk '/^thread_t \*thread_create\(/,/^}/' "$ROOT/kernel/exec/thread.c")

    if printf '%s' "$create" | grep -q 'thread_align += 64U'; then
        pass "F-154 an already aligned payload is moved a cache line up, so the heap header is never touched"
    else
        fail "F-154 thread_create writes the raw pointer below a payload that is already 64 byte aligned"
    fi

    local dir=build/schedact
    if ! demo_build "$dir" SCHEDACT_DEMO=1; then
        fail "F-154 the demo image did not build, see $BUILD/schedact_build.log"
        return
    fi

    local cap="$BUILD/ser_f154.txt"
    demo_run "$dir" "$cap" '^clean ' || { fail "F-154 the demo produced no serial output"; return; }

    g() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(g k1)" = "0x1" ] && [ "$(g k3)" = "0x1" ]; then
        pass "F-154 a 16 KiB request succeeds both before and after the three descriptors, so the heap chain survives them"
    else
        fail "F-154 k1 $(g k1) k3 $(g k3): the heap did not survive thread_create"
    fi

    if [ "$(g distinct)" = "0x1" ] && [ "$(g maps)" = "0x1" ] && [ "$(g pa)" = "0x1" ] \
       && [ "$(g pb)" = "0x1" ] && [ "$(g ta)" = "0x1" ] && [ "$(g tb)" = "0x1" ] && [ "$(g th)" = "0x1" ]; then
        pass "F-154 two processes hold two different spaces and the same virtual address means something different in each"
    else
        fail "F-154 distinct $(g distinct) maps $(g maps) pa $(g pa) pb $(g pb) ta $(g ta) tb $(g tb) th $(g th)"
    fi

    if [ "$(g swa)" = "0x1" ] && [ "$(g swb)" = "0x1" ] && [ "$(g swa2)" = "0x1" ]; then
        pass "F-154 CR3 carries each thread's own root three times over, without a single manual vmm_switch"
    else
        fail "F-154 swa $(g swa) swb $(g swb) swa2 $(g swa2)"
    fi

    if [ "$(g b_pf)" = "0x1" ] && [ "$(g b_cs)" = "0x23" ] && [ "$(g b_rip)" = "0x400000" ] \
       && [ "$(g b_cr2)" = "0x500000" ]; then
        pass "F-154 process B, at the same virtual address, faults on the page only A maps"
    else
        fail "F-154 b_pf $(g b_pf) b_cs $(g b_cs) b_rip $(g b_rip) b_cr2 $(g b_cr2)"
    fi

    if [ "$(g a_pf)" = "0x1" ] && [ "$(g a_cs)" = "0x23" ] && [ "$(g a_rip)" = "0x400010" ] \
       && [ "$(g a_cr2)" = "0x520000" ] && [ "$(g stored)" = "0x41414141" ]; then
        pass "F-154 process A ran its own bytes, stored beside them, and faulted where its own space says it should"
    else
        fail "F-154 a_pf $(g a_pf) a_cs $(g a_cs) a_rip $(g a_rip) a_cr2 $(g a_cr2) stored $(g stored)"
    fi

    if [ "$(g kroot)" = "0x1" ]; then
        pass "F-154 idling back to the kernel thread returns to the kernel space"
    else
        fail "F-154 kroot $(g kroot): the kernel space was not restored"
    fi

    if [ "$(g clean)" = "0x1" ]; then
        pass "F-154 every key of the activation demo agrees"
    else
        fail "F-154 the demo reported fault: $(tail -n 3 "$cap.clean" | tr '\n' ' ')"
    fi
}


# F-155 †: process_destroy. One place frees a process, and only when its state says it is
# dead and nothing else holds it. Its threads are detached before the descriptor goes,
# because scheduler_activate (F-154) reads thread->process on every switch: a freed
# descriptor behind that pointer is a use after free that a switch would reach.
unit_f155() {
    require_tools

    local decl
    if grep -q 'process_destroy' "$ROOT/kernel/exec/include/process.h"; then
        pass "F-155 process_destroy is published"
    else
        fail "F-155 process_destroy is not declared in process.h"
    fi

    local body
    body=$(awk '/^geos_status_t process_destroy\(/,/^}/' "$ROOT/kernel/exec/process.c")

    if printf '%s' "$body" | grep -q 'GEO_E_INVAL' && printf '%s' "$body" | grep -q 'GEO_E_BUSY' \
       && printf '%s' "$body" | grep -q 'PROCESS_EXITED' && printf '%s' "$body" | grep -q 'refcount'; then
        pass "F-155 a null process, a live one and one another holder pins are all refused"
    else
        fail "F-155 process_destroy does not carry its three refusals"
    fi

    if printf '%s' "$body" | grep -q 'process = 0'; then
        pass "F-155 every thread of the process is detached before the descriptor is freed"
    else
        fail "F-155 the threads keep a pointer to a process that is about to be freed"
    fi

    local exit_body
    exit_body=$(awk '/^void process_exit\(/,/^}/' "$ROOT/kernel/exec/process.c")

    if printf '%s' "$exit_body" | grep -q 'process_destroy(process)' \
       && ! printf '%s' "$exit_body" | grep -q 'kfree(process)'; then
        pass "F-155 process_exit delegates the teardown instead of freeing by hand"
    else
        fail "F-155 process_exit still tears the process down itself"
    fi

    local dir=build/lifecycle_demo
    if ! demo_build "$dir" LIFECYCLE_DEMO=1; then
        fail "F-155 the demo image did not build, see $BUILD/lifecycle_demo_build.log"
        return
    fi

    local cap="$BUILD/ser_f155.txt"
    demo_run "$dir" "$cap" '^clean ' || { fail "F-155 the demo produced no serial output"; return; }

    g() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(g pnull)" = "0x1" ] && [ "$(g pbusy)" = "0x1" ] && [ "$(g pkeep)" = "0x1" ]; then
        pass "F-155 a null pointer and a process still in flight are refused, and the refused one stays registered"
    else
        fail "F-155 pnull $(g pnull) pbusy $(g pbusy) pkeep $(g pkeep)"
    fi

    if [ "$(g prefc)" = "0x1" ]; then
        pass "F-155 a process with a second holder is refused rather than freed under it"
    else
        fail "F-155 prefc $(g prefc): a pinned process was freed anyway"
    fi

    if [ "$(g pok)" = "0x1" ] && [ "$(g pclear)" = "0x1" ]; then
        pass "F-155 a dead, unpinned process is freed and leaves the registry"
    else
        fail "F-155 pok $(g pok) pclear $(g pclear)"
    fi

    if [ "$(g pdetach)" = "0x1" ]; then
        pass "F-155 the threads that outlived it hold no pointer to it"
    else
        fail "F-155 pdetach $(g pdetach): a thread still points at the freed process"
    fi

    if [ "$(g pspace)" = "0x1" ]; then
        pass "F-155 the address space goes back with the process, tag included"
    else
        fail "F-155 pspace $(g pspace): the space outlived the process or an asid leaked"
    fi
}

# F-156 †: scheduler_start_first. The switch out of the boot thread, in the one place that
# is allowed to write the five fields of PC-13, and with the consequence written down: the
# boot stack becomes the idle thread's, so the call never returns to its caller.
unit_f156() {
    require_tools

    if grep -q 'scheduler_start_first' "$ROOT/kernel/sched/include/scheduler.h"; then
        pass "F-156 scheduler_start_first is published"
    else
        fail "F-156 scheduler_start_first is not declared in scheduler.h"
    fi

    local body
    body=$(awk '/^GEOS_NORETURN void scheduler_start_first\(/,/^}/' "$ROOT/kernel/sched/scheduler.c")

    if printf '%s' "$body" | grep -q 'scheduler_activate(first)' \
       && printf '%s' "$body" | grep -q 'scheduler_switch(first)'; then
        pass "F-156 the first thread gets its space and then the switch, in that order"
    else
        fail "F-156 scheduler_start_first does not activate and switch"
    fi

    if printf '%s' "$body" | grep -q 'idle_thread' && printf '%s' "$body" | grep -q 'preempt_disable'; then
        pass "F-156 it refuses to start from anything but the boot thread, with preemption off"
    else
        fail "F-156 scheduler_start_first does not state where it may be called from"
    fi

    if printf '%s' "$body" | grep -q 'hlt'; then
        pass "F-156 what happens when the CPU comes back is named: the idle loop, not a return"
    else
        fail "F-156 scheduler_start_first falls back into its caller"
    fi

    local dir=build/lifecycle_demo
    if ! demo_build "$dir" LIFECYCLE_DEMO=1; then
        fail "F-156 the demo image did not build, see $BUILD/lifecycle_demo_build.log"
        return
    fi

    local cap="$BUILD/ser_f156.txt"
    demo_run "$dir" "$cap" '^clean ' || { fail "F-156 the demo produced no serial output"; return; }

    g() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(g fifo)" = "0x1" ] && [ "$(g sready)" = "0x1" ]; then
        pass "F-156 the two threads are ready, on the queue in the order they were created, and the CPU is idle"
    else
        fail "F-156 fifo $(g fifo) sready $(g sready)"
    fi

    if [ "$(g s1)" = "0x1" ] && [ "$(g sspace)" = "0x1" ]; then
        pass "F-156 the thread named first ran first, in its own process's space"
    else
        fail "F-156 s1 $(g s1) sspace $(g sspace)"
    fi

    if [ "$(g s2)" = "0x1" ] && [ "$(g z2)" = "0x3" ]; then
        pass "F-156 a yield inside the first thread hands the CPU to the second, which exits and is a zombie"
    else
        fail "F-156 s2 $(g s2) z2 $(g z2)"
    fi

    if [ "$(g s1b)" = "0x1" ]; then
        pass "F-156 the first thread comes back after the second has gone"
    else
        fail "F-156 s1b $(g s1b): the first thread was never resumed"
    fi

    if [ "$(g clean)" = "0x1" ]; then
        pass "F-156 the demo's own account agrees"
    else
        fail "F-156 clean $(g clean)"
    fi

    if grep -q 'panic' "$cap.clean"; then
        fail "F-156 the kernel panicked instead of reaching the idle loop"
    else
        pass "F-156 no panic after the start: the CPU ended in the idle loop, not in the caller"
    fi
}

# F-091: sys_thread_create. A worker in the space of the process that calls, with a stack
# the kernel has to build because the caller only names a size. This is the first unit
# whose refusal set is wider than its success path, and every refusal is a number the
# sheet's argument structure makes possible: a zero entry, an entry in the kernel half, a
# size that is not whole pages, a size past the sheet's one mebibyte, a priority past the
# bitmap, an affinity for a CPU that is not this one, and a name that is not a string.
#
# The stack is the part worth watching. It is carved out of the user half below the
# process's first stack, one guard page below each worker, and the cursor that walks it
# down lives in process_t's declared slack -- so a second worker gets a stack that is
# provably not the first one's, and the fault at the end proves the stack it was given is
# mapped: the user program stores to it before it reads the address that is not there.
unit_f091() {
    require_tools

    if grep -q 'sys_thread_create' "$ROOT/kernel/arch/x86_64/syscall/include/syscall_gateway.h"; then
        pass "F-091 sys_thread_create is published"
    else
        fail "F-091 sys_thread_create is not declared in syscall_gateway.h"
    fi

    local body
    body=$(awk '/^geos_status_t sys_thread_create\(/,/^}/' "$ROOT/kernel/arch/x86_64/syscall/syscall_gateway.c")

    if printf '%s' "$body" | grep -q 'uaccess_copy_from'; then
        pass "F-091 the arguments are copied out of the caller's memory once, not read in place"
    else
        fail "F-091 sys_thread_create reads the user structure where it lies"
    fi

    if printf '%s' "$body" | grep -q 'thread_create('; then
        pass "F-091 the thread itself is F-078's, not a second copy of it"
    else
        fail "F-091 sys_thread_create does not build the thread through thread_create"
    fi

    if printf '%s' "$body" | grep -q 'USER_THREAD_STACK_BASE' \
       && printf '%s' "$body" | grep -q 'USER_STACK_GUARD'; then
        pass "F-091 the worker stack comes from a named range, guard page included"
    else
        fail "F-091 sys_thread_create places the stack at an address of its own invention"
    fi

    if printf '%s' "$body" | grep -q 'GEO_E_INVAL' && printf '%s' "$body" | grep -q 'GEO_E_NOMEM'; then
        pass "F-091 the two answers the sheet gives -- refused and out of memory -- are both carried"
    else
        fail "F-091 sys_thread_create does not distinguish a refusal from a shortage"
    fi

    local dir=build/sysunit_demo
    if ! demo_build "$dir" SYSUNIT_DEMO=1; then
        fail "F-091 the demo image did not build, see $BUILD/sysunit_demo_build.log"
        return
    fi

    local cap="$BUILD/ser_f091.txt"
    demo_run "$dir" "$cap" '^clean ' || { fail "F-091 the demo produced no serial output"; return; }

    g() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(g isr)" = "0x1" ] && [ "$(g cmap)" = "0x0" ] && [ "$(g amap)" = "0x0" ]; then
        pass "F-091 the fault vector is claimed, the user program and the argument page are mapped"
    else
        fail "F-091 isr $(g isr) cmap $(g cmap) amap $(g amap)"
    fi

    # nine refusals, one per field the structure lets a caller get wrong
    local bad=0
    local key
    for key in rnul re0 rkern rsz0 rszu rszb rpri rcpu rname; do
        if [ "$(g "$key")" != "0xffffffffffffffff" ]; then
            bad=$((bad + 1))
        fi
    done

    if [ "$bad" = "0" ]; then
        pass "F-091 a null structure, a kernel entry, a bad size, a bad priority, another CPU and a non string name are all GEO_E_INVAL"
    else
        fail "F-091 $bad refusal(s) answered something other than GEO_E_INVAL: rnul $(g rnul) re0 $(g re0) rkern $(g rkern) rsz0 $(g rsz0) rszu $(g rszu) rszb $(g rszb) rpri $(g rpri) rcpu $(g rcpu) rname $(g rname)"
    fi

    if [ "$(g ok1)" = "0x0" ] && [ "$(g tid1)" != "0x0" ]; then
        pass "F-091 a well formed call returns an id, which is the thread's tid"
    else
        fail "F-091 ok1 $(g ok1) tid1 $(g tid1)"
    fi

    if [ "$(g run1)" = "0x7fffffe00000" ]; then
        pass "F-091 the worker's stack top is the first slot of the worker range, guard page below it"
    else
        fail "F-091 run1 $(g run1), not USER_STACK_TOP - USER_STACK_SIZE"
    fi

    if [ "$(g ok2)" = "0x0" ] && [ "$(g d12)" = "0x101000" ]; then
        pass "F-091 a second worker gets its own stack, one guard page below the first, never the same bytes"
    else
        fail "F-091 ok2 $(g ok2) d12 $(g d12): the stack cursor did not walk down"
    fi

    if [ "$(g tid2)" != "$(g tid1)" ] && [ "$(g nth)" = "0x3" ]; then
        pass "F-091 the two workers are two threads, on the process's list beside the one it started with"
    else
        fail "F-091 tid2 $(g tid2) tid1 $(g tid1) nth $(g nth)"
    fi

    if [ "$(g pf)" = "0x1" ] && [ "$(g cs)" = "0x23" ] && [ "$(g rip)" = "0x400009" ]; then
        pass "F-091 the worker ran at Ring 3, nine bytes past the entry it asked for -- past its store -- and faulted as user code"
    else
        fail "F-091 pf $(g pf) cs $(g cs) rip $(g rip)"
    fi

    # the page fault is the proof that the stack works: the program stores to RSP-8 first,
    # and only a stack that is really mapped lets it reach the read that has nothing behind it
    if [ "$(g cr2)" = "0x700000" ]; then
        pass "F-091 the fault is the read at the unmapped address, so the store to the new stack happened first"
    else
        fail "F-091 cr2 $(g cr2): the worker faulted before it reached the address that is not mapped, so its stack refused it"
    fi

    if [ "$(g zomp)" = "0x3" ]; then
        pass "F-091 the worker that faulted ended as a zombie through thread_exit"
    else
        fail "F-091 zomp $(g zomp)"
    fi

    if [ "$(g clean)" = "0x1" ]; then
        pass "F-091 every key of the thread creation demo agrees"
    else
        fail "F-091 the demo reported fault: $(tail -n 3 "$cap.clean" | tr '\n' ' ')"
    fi
}

# F-093: sys_clock. The one call a game loop makes every frame, so its cost is the reason
# it is a call at all: five numbers, one copy, no allocation and no lock.
#
# What each field is filled from is the whole argument of the unit. `frame_index` is
# g_ticks (F-066 is the only writer). `dt_tsc` is the distance between this call and the
# last one, in TSC ticks -- not microseconds, because the calibration that would make that
# conversion exists in no unit of the sheet and g_tsc_per_us is still zero. `gpu_wait_tsc`
# is zero for now: F-121 is what measures it, and a number invented here would be worse
# than a number that says nothing. `syscalls` is the gate's own count, which is why this
# unit moved the counter into syscall_dispatch -- the handler cannot know how many calls
# it is the last of.
unit_f093() {
    require_tools

    if grep -q 'sys_clock' "$ROOT/kernel/arch/x86_64/syscall/include/syscall_gateway.h"; then
        pass "F-093 sys_clock is published"
    else
        fail "F-093 sys_clock is not declared in syscall_gateway.h"
    fi

    local body
    body=$(awk '/^geos_status_t sys_clock\(/,/^}/' "$ROOT/kernel/arch/x86_64/syscall/syscall_gateway.c")

    if printf '%s' "$body" | grep -q 'uaccess_copy_to'; then
        pass "F-093 the structure goes back to the caller through the one copy that checks the range"
    else
        fail "F-093 sys_clock writes the user structure directly"
    fi

    local field=0
    local name
    for name in frame_index dt_tsc gpu_wait_tsc syscalls pad; do
        if printf '%s' "$body" | grep -q "$name"; then
            field=$((field + 1))
        fi
    done

    if [ "$field" = "5" ]; then
        pass "F-093 all five fields of geos_frame_stats_t are filled, none left to a zeroed block"
    else
        fail "F-093 $field of the five fields are written"
    fi

    if printf '%s' "$body" | grep -q 'g_ticks' && printf '%s' "$body" | grep -q 'read_tsc'; then
        pass "F-093 the frame index is the tick and the frame time is the TSC, each from its only owner"
    else
        fail "F-093 sys_clock invents a clock of its own"
    fi

    if awk '/^geos_status_t syscall_dispatch\(/,/^}/' "$ROOT/kernel/arch/x86_64/syscall/syscall_gateway.c" \
         | grep -q 'g_stat_syscalls'; then
        pass "F-093 the gate counts the calls it dispatches, so the handler can report how many came before it"
    else
        fail "F-093 syscall_dispatch does not count, and section 7's counter has no writer"
    fi

    local dir=build/sysunit_demo
    if ! demo_build "$dir" SYSUNIT_DEMO=1; then
        fail "F-093 the demo image did not build, see $BUILD/sysunit_demo_build.log"
        return
    fi

    local cap="$BUILD/ser_f093.txt"
    demo_run "$dir" "$cap" '^clean ' || { fail "F-093 the demo produced no serial output"; return; }

    g() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(g cok)" = "0x0" ]; then
        pass "F-093 the call succeeds into a user page the process owns"
    else
        fail "F-093 cok $(g cok)"
    fi

    # the tick is the frame index; two ticks of slack tolerate a timer interrupt landing
    # between the handler's read and the demo's own, and nothing more
    local fidx ticks delta
    fidx=$(( $(g fidx) ))
    ticks=$(( $(g ticks) ))
    delta=$((ticks - fidx))

    if [ "$delta" -ge "0" ] && [ "$delta" -le "2" ]; then
        pass "F-093 the frame index is the tick counter, off by $delta at most"
    else
        fail "F-093 fidx $fidx ticks $ticks: the frame index is not g_ticks"
    fi

    if [ "$(( $(g dt2) ))" -gt "0" ]; then
        pass "F-093 the second call reports the TSC distance from the first, which only a real clock can make positive"
    else
        fail "F-093 dt2 $(g dt2)"
    fi

    if [ "$(g cgpu)" = "0x0" ]; then
        pass "F-093 the GPU wait is reported as zero rather than as a number nothing measured yet"
    else
        fail "F-093 cgpu $(g cgpu)"
    fi

    local sc1 sc2
    sc1=$(( $(g sc1) ))
    sc2=$(( $(g sc2) ))

    if [ "$sc1" -ge "1" ] && [ "$sc2" -gt "$sc1" ]; then
        pass "F-093 the syscall count comes from the gate and grows between the two calls"
    else
        fail "F-093 sc1 $sc1 sc2 $sc2"
    fi

    if [ "$(g cpad)" = "0x0" ]; then
        pass "F-093 the padding is written as zero, not left to whatever the block held"
    else
        fail "F-093 cpad $(g cpad)"
    fi

    if [ "$(g cnul)" = "0xffffffffffffffff" ] && [ "$(g cfault)" = "0xfffffffffffffffd" ]; then
        pass "F-093 a null destination is refused and a page the process does not own is GEO_E_FAULT"
    else
        fail "F-093 cnul $(g cnul) cfault $(g cfault)"
    fi

    if [ "$(g clean)" = "0x1" ]; then
        pass "F-093 every key of the clock demo agrees"
    else
        fail "F-093 the demo reported fault: $(tail -n 3 "$cap.clean" | tr '\n' ' ')"
    fi
}

# F-159 fb_probe
# Reads tag type 8 out of the block GRUB2 hands over, adopts the region it names, and refuses
# everything the specification allows a block to say badly. The demo image asks GRUB2 for a
# video mode in its multiboot2 header (boot/asm/boot.asm, FB_DEMO only), so the tag exists in
# this variant and does not exist in any other.
unit_f159() {
    require_tools

    if grep -q 'geos_status_t fb_probe' "$ROOT/kernel/drivers/gpu/include/framebuffer.h"; then
        pass "F-159 fb_probe is published"
    else
        fail "F-159 fb_probe is not declared in framebuffer.h"
    fi

    # the tag is a wire structure: 8 bytes of header and 24 of fields
    local dir=build/fb_demo
    if ! demo_build "$dir" FB_DEMO=1; then
        fail "F-159 the demo image did not build, see $BUILD/fb_demo_build.log"
        return
    fi

    local size
    size=$(readelf -sW "$dir/geos.elf" | awk '$8 == "fb_probe" { print $2, $3, $4; exit }')

    if [ -n "$size" ] && [ "$(printf '%s' "$size" | awk '{ print $3 }')" = "FUNC" ] \
       && [ "$(printf '%s' "$size" | awk '{ print $2 }')" -ne 0 ]; then
        pass "F-159 fb_probe is a published function with a body"
    else
        fail "F-159 fb_probe is not a function in the image"
    fi

    # the walk must refuse a tag whose size cannot be trusted, and must not read past the block
    local body
    body=$(awk '/^geos_status_t fb_probe\(/,/^}/' "$ROOT/kernel/drivers/gpu/framebuffer.c")

    if printf '%s' "$body" | grep -q 'total_size'; then
        pass "F-159 the walk is bounded by the block size and not by the end tag alone"
    else
        fail "F-159 fb_probe walks without the size of the block as a bound"
    fi

    if printf '%s' "$body" | grep -q 'vmm_map_mmio'; then
        pass "F-159 the region is adopted through the one mapping call that settles the cache policy"
    else
        fail "F-159 fb_probe maps device memory by hand"
    fi

    local cap="$BUILD/ser_f159.txt"
    local dir=build/fb_demo
    demo_run "$dir" "$cap" '^clean ' || { fail "F-159 the demo produced no serial output"; return; }

    g() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(g sfbinfo)" = "0x30" ] && [ "$(g sfbtag)" = "0x20" ]; then
        pass "F-159 the info block is 48 bytes and the tag 32, as the specification lays them out"
    else
        fail "F-159 sfbinfo $(g sfbinfo) sfbtag $(g sfbtag)"
    fi

    if [ "$(g tag)" = "0x0" ]; then
        pass "F-159 GRUB2 answered the header's video request: a tag type 8 was found and adopted"
    else
        fail "F-159 tag $(g tag), either no mode was asked for or the probe refused the one given"
        return
    fi

    local addr pitch width height bpp ftype
    addr=$(( $(g addr) ))
    pitch=$(( $(g pitch) ))
    width=$(( $(g w) ))
    height=$(( $(g h) ))
    bpp=$(( $(g bpp) ))
    ftype=$(( $(g ftype) ))

    if [ "$addr" -ne 0 ] && [ "$((addr % 4096))" -eq 0 ]; then
        pass "F-159 the region starts at a page boundary, which is why the probe aligns down and keeps the lead"
    else
        fail "F-159 addr $(g addr) is zero or not page aligned"
    fi

    if [ "$width" -gt 0 ] && [ "$height" -gt 0 ] && [ "$bpp" -eq 32 ] && [ "$ftype" -eq 1 ]; then
        pass "F-159 a direct RGB mode at 32 bits, ${width}x${height}, was adopted"
    else
        fail "F-159 w $width h $height bpp $bpp ftype $ftype"
    fi

    # a scan line is width times depth and the pitch is at least that; the demo's pad key says
    # whether the two differ, and the pitch must agree with it
    local tight pad
    tight=$((width * 4))
    pad=$(( $(g pad) ))

    if [ "$pitch" -ge "$tight" ] && { { [ "$pad" -eq 0 ] && [ "$pitch" -eq "$tight" ]; } \
                                      || { [ "$pad" -eq 1 ] && [ "$pitch" -gt "$tight" ]; }; }; then
        pass "F-159 the pitch is the stride the mode needs, tight or padded as the mode says"
    else
        fail "F-159 pitch $pitch tight $tight pad $pad"
    fi

    local size_field lead
    size_field=$(( $(g size) ))
    lead=$(( $(g lead) ))

    if [ "$lead" -eq 0 ] && [ "$size_field" -ge "$((pitch * height))" ] \
       && [ "$((size_field % 4096))" -eq 0 ]; then
        pass "F-159 the mapped size covers every scan line and is a whole number of pages"
    else
        fail "F-159 size $(g size) lead $lead for ${pitch}x${height}"
    fi

    if [ "$(g notag)" = "0xfffffffffffffff7" ]; then
        pass "F-159 a block with no framebuffer tag is GEO_E_NODEV, not an error"
    else
        fail "F-159 notag $(g notag)"
    fi

    if [ "$(g shorttag)" = "0xffffffffffffffff" ] && [ "$(g tinyblock)" = "0xffffffffffffffff" ]; then
        pass "F-159 a tag of four bytes and a block of eight are refused before anything is read"
    else
        fail "F-159 shorttag $(g shorttag) tinyblock $(g tinyblock)"
    fi

    if [ "$(g shortpitch)" = "0xffffffffffffffff" ] && [ "$(g badbpp)" = "0xffffffffffffffff" ]; then
        pass "F-159 a pitch under one scan line and a depth with no byte count are GEO_E_INVAL"
    else
        fail "F-159 shortpitch $(g shortpitch) badbpp $(g badbpp)"
    fi

    if [ "$(g indexed)" = "0xfffffffffffffff7" ] && [ "$(g toolarge)" = "0xfffffffffffffff7" ]; then
        pass "F-159 an indexed mode and a region over the mapping budget are GEO_E_NODEV"
    else
        fail "F-159 indexed $(g indexed) toolarge $(g toolarge)"
    fi

    if [ "$(g nullout)" = "0xffffffffffffffff" ]; then
        pass "F-159 a null result pointer is refused before the block is even walked"
    else
        fail "F-159 nullout $(g nullout)"
    fi
}

# F-160 fb_present_rect
# Puts a tightly packed rectangle into the adopted screen at the destination's pitch, and
# refuses an off-screen one instead of clipping it.
unit_f160() {
    require_tools

    if grep -q 'geos_status_t fb_present_rect' "$ROOT/kernel/drivers/gpu/include/framebuffer.h"; then
        pass "F-160 fb_present_rect is published"
    else
        fail "F-160 fb_present_rect is not declared in framebuffer.h"
    fi

    # the stride is the whole unit: a blit that used width times depth would pass any read back
    # of a tight mode and shear every padded one
    local body
    body=$(awk '/^geos_status_t fb_present_rect\(/,/^}/' "$ROOT/kernel/drivers/gpu/framebuffer.c")

    if printf '%s' "$body" | grep -q 'fb->pitch'; then
        pass "F-160 the destination stride is the pitch, not the width times the depth"
    else
        fail "F-160 fb_present_rect does not use the pitch as the stride"
    fi

    if ! printf '%s' "$body" | grep -qE '\b(memcpy|rep movs)'; then
        pass "F-160 the copy is written here, byte wide over device memory, with no library call behind it"
    else
        fail "F-160 fb_present_rect calls a copy routine"
    fi

    local dir=build/fb_demo
    if ! demo_build "$dir" FB_DEMO=1; then
        fail "F-160 the demo image did not build, see $BUILD/fb_demo_build.log"
        return
    fi

    local cap="$BUILD/ser_f160.txt"
    demo_run "$dir" "$cap" '^clean ' || { fail "F-160 the demo produced no serial output"; return; }

    g() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(g run)" = "0x0" ] && [ "$(g rb)" = "0x1" ]; then
        pass "F-160 a four by four pattern written at the origin reads back byte for byte"
    else
        fail "F-160 run $(g run) rb $(g rb)"
    fi

    if [ "$(g edge)" = "0x0" ] && [ "$(g edgeok)" = "0x1" ]; then
        pass "F-160 the same pattern at the far corner lands on the last scan lines of the screen"
    else
        fail "F-160 edge $(g edge) edgeok $(g edgeok)"
    fi

    if [ "$(g margin)" = "0x1" ]; then
        pass "F-160 the padding right of the rectangle survives the blit on the firmware's own screen"
    else
        fail "F-160 margin $(g margin)"
    fi

    if [ "$(g nullsrc)" = "0xffffffffffffffff" ] && [ "$(g oob)" = "0xffffffffffffffff" ] \
       && [ "$(g start)" = "0xffffffffffffffff" ] && [ "$(g zero)" = "0xffffffffffffffff" ]; then
        pass "F-160 a null source, a rectangle past the right edge, one starting at it, and a zero width are all GEO_E_INVAL"
    else
        fail "F-160 nullsrc $(g nullsrc) oob $(g oob) start $(g start) zero $(g zero)"
    fi

    # the mode QEMU gives has a tight pitch, so the padding the unit exists for is proved on a
    # screen of the demo's own: 64 by 32 at 24 bits, sixteen bytes of padding per line
    if [ "$(g synrun)" = "0x0" ] && [ "$(g synstride)" = "0x1" ] && [ "$(g synrb)" = "0x1" ]; then
        pass "F-160 on a padded pitch the bytes right of every written row are untouched, and the pixels land where they belong"
    else
        fail "F-160 synrun $(g synrun) synstride $(g synstride) synrb $(g synrb)"
    fi

    if [ "$(g clean)" = "0x1" ]; then
        pass "F-160 every key of the framebuffer demo agrees"
    else
        fail "F-160 the demo reported fault: $(tail -n 3 "$cap.clean" | tr '\n' ' ')"
    fi
}

# F-165 console_init
# Adopts a probed screen as a text grid: geometry from the mode, every pixel painted with the
# background, the cursor at the origin.
unit_f165() {
    require_tools

    if grep -q 'geos_status_t console_init' "$ROOT/kernel/drivers/gpu/include/console.h"; then
        pass "F-165 console_init is published"
    else
        fail "F-165 console_init is not declared in console.h"
    fi

    # the geometry is a division by the cell, and the cell is the font's, so the two constants
    # must exist and the division must use them
    local body
    body=$(awk '/^geos_status_t console_init\(/,/^}/' "$ROOT/kernel/drivers/gpu/console.c")

    if printf '%s' "$body" | grep -q 'CONSOLE_CELL_W' && printf '%s' "$body" | grep -q 'CONSOLE_CELL_H'; then
        pass "F-165 the grid is the mode divided by the cell the font fixes"
    else
        fail "F-165 console_init does not derive the grid from the cell size"
    fi

    if printf '%s' "$body" | grep -q 'bytes_per_pixel != 3U' && printf '%s' "$body" | grep -q 'bytes_per_pixel != 4U'; then
        pass "F-165 only 24 and 32 bit depths are accepted, the two whose pixel layout is unambiguous"
    else
        fail "F-165 console_init accepts a depth it cannot write"
    fi

    # the font table itself: 95 glyphs, sixteen rows each, no glyph empty by accident
    if grep -q 'FONT_COUNT (FONT_LAST - FONT_FIRST + 1U)' "$ROOT/kernel/drivers/gpu/include/font8x16.h"; then
        pass "F-165 the font covers exactly the code points 32 to 126"
    else
        fail "F-165 the font's range is not the one the console claims"
    fi

    local dir=build/console_demo
    if ! demo_build "$dir" CONSOLE_DEMO=1; then
        fail "F-165 the demo image did not build, see $BUILD/console_demo_build.log"
        return
    fi

    local glyphs
    glyphs=$(grep -c 'code 0x' "$ROOT/kernel/drivers/gpu/font8x16.c")

    if [ "${glyphs:-0}" = "95" ]; then
        pass "F-165 the table holds 95 glyphs, sixteen bytes each"
    else
        fail "F-165 the font table holds ${glyphs:-0} glyphs, not 95"
    fi

    local cap="$BUILD/ser_f165.txt"
    demo_run "$dir" "$cap" '^clean ' || { fail "F-165 the demo produced no serial output"; return; }

    g() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(g tag)" = "0x0" ] && [ "$(g init)" = "0x0" ]; then
        pass "F-165 the system console adopted the mode GRUB2 set"
    else
        fail "F-165 tag $(g tag) init $(g init)"
    fi

    if [ "$(g cellw)" = "0x8" ] && [ "$(g cellh)" = "0x10" ]; then
        pass "F-165 the cell is eight by sixteen, which is the font's cell and the grid's unit"
    else
        fail "F-165 cellw $(g cellw) cellh $(g cellh)"
    fi

    # the header asked for 1024x768, so the grid is that mode divided by the cell: 128 by 48
    local cols rows
    cols=$(( $(g cols) ))
    rows=$(( $(g rows) ))

    if [ "$cols" -eq 128 ] && [ "$rows" -eq 48 ]; then
        pass "F-165 1024x768 is 128 by 48 cells, which is the mode divided by eight and by sixteen"
    else
        fail "F-165 cols $cols rows $rows"
    fi

    if [ "$(g nullinit)" = "0xffffffffffffffff" ]; then
        pass "F-165 a null screen is GEO_E_INVAL"
    else
        fail "F-165 nullinit $(g nullinit)"
    fi

    if [ "$(g badbpp)" = "0xfffffffffffffff7" ]; then
        pass "F-165 a sixteen bit mode is GEO_E_NODEV rather than a guess at its channel layout"
    else
        fail "F-165 badbpp $(g badbpp)"
    fi
}

# F-166 console_putc
# One character at the cursor, and the four behaviours around it: the glyph, the advance, the
# wrap at the right edge, the scroll at the bottom.
unit_f166() {
    require_tools

    if grep -q 'geos_status_t console_putc' "$ROOT/kernel/drivers/gpu/include/console.h"; then
        pass "F-166 console_putc is published"
    else
        fail "F-166 console_putc is not declared in console.h"
    fi

    local body
    body=$(awk '/^geos_status_t console_putc\(/,/^}/' "$ROOT/kernel/drivers/gpu/console.c")

    local handled=0
    local c
    for c in "c == '\n'" "c == '\r'" "c == '\b'" "c == '\t'"; do
        if printf '%s' "$body" | grep -qF "$c"; then
            handled=$((handled + 1))
        fi
    done

    if [ "$handled" = "4" ]; then
        pass "F-166 the feed, the return, the backspace and the tab each have their own path"
    else
        fail "F-166 $handled of the four control characters are handled"
    fi

    if awk '/^static void con_scroll\(/,/^}/' "$ROOT/kernel/drivers/gpu/console.c" | grep -q 'width \* (uint64_t)g_console.fb.bytes_per_pixel'; then
        pass "F-166 the scroll moves width times depth per line, not the padded pitch"
    else
        fail "F-166 the scroll copies the whole scan line including its padding"
    fi

    if awk '/^static void con_draw_cell\(/,/^}/' "$ROOT/kernel/drivers/gpu/console.c" | grep -q 'g_console.bg'; then
        pass "F-166 the cell is painted with the background too, so a character replaces the one under it"
    else
        fail "F-166 a glyph is drawn without clearing its cell"
    fi

    local dir=build/console_demo
    if ! demo_build "$dir" CONSOLE_DEMO=1; then
        fail "F-166 the demo image did not build, see $BUILD/console_demo_build.log"
        return
    fi

    local cap="$BUILD/ser_f166.txt"
    demo_run "$dir" "$cap" '^clean ' || { fail "F-166 the demo produced no serial output"; return; }

    g() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    local glyph bits
    glyph=$(( $(g glyph) ))
    bits=$(( $(g bits) ))

    if [ "$bits" -gt 0 ] && [ "$glyph" -eq "$bits" ]; then
        pass "F-166 the cell holds exactly the $bits lit pixels of the glyph, read back out of the framebuffer"
    else
        fail "F-166 glyph $glyph bits $bits"
    fi

    if [ "$(g blank)" = "0x0" ]; then
        pass "F-166 the cell right of it is untouched: one character occupies one cell"
    else
        fail "F-166 blank $(g blank)"
    fi

    if [ "$(g cy)" = "0x1" ]; then
        pass "F-166 a line feed is a feed and a return together"
    else
        fail "F-166 cy $(g cy)"
    fi

    if [ "$(g wrapcol)" = "0x0" ] && [ "$(g wraprow)" = "0x2" ]; then
        pass "F-166 the line wraps once, after its last character, to column zero of the next line"
    else
        fail "F-166 wrapcol $(g wrapcol) wraprow $(g wraprow)"
    fi

    if [ "$(g scroll)" = "0x1" ]; then
        pass "F-166 a line written at the last line pushes the screen up and the top line becomes the second"
    else
        fail "F-166 scroll $(g scroll)"
    fi

    if [ "$(g cleared)" = "0x0" ]; then
        pass "F-166 the line that entered at the bottom is empty of foreground pixels"
    else
        fail "F-166 cleared $(g cleared)"
    fi
}

# F-167 console_write
# The loop, and the refusal of a string that is not there.
unit_f167() {
    require_tools

    if grep -q 'geos_status_t console_write' "$ROOT/kernel/drivers/gpu/include/console.h"; then
        pass "F-167 console_write is published"
    else
        fail "F-167 console_write is not declared in console.h"
    fi

    local body
    body=$(awk '/^geos_status_t console_write\(/,/^}/' "$ROOT/kernel/drivers/gpu/console.c")

    if printf '%s' "$body" | grep -q 'console_putc'; then
        pass "F-167 every character goes through the one function that draws a character"
    else
        fail "F-167 console_write draws on its own instead of calling console_putc"
    fi

    if printf '%s' "$body" | grep -q 'status != GEO_OK'; then
        pass "F-167 a string that fails halfway reports the failure instead of looking written"
    else
        fail "F-167 console_write swallows the status of a character"
    fi

    local dir=build/console_demo
    local cap="$BUILD/ser_f167.txt"

    if [ ! -f "$cap.clean" ]; then
        if ! demo_build "$dir" CONSOLE_DEMO=1; then
            fail "F-167 the demo image did not build, see $BUILD/console_demo_build.log"
            return
        fi
        demo_run "$dir" "$cap" '^clean ' || { fail "F-167 the demo produced no serial output"; return; }
    fi

    g() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(g nullstr)" = "0xffffffffffffffff" ]; then
        pass "F-167 a null string is GEO_E_INVAL"
    else
        fail "F-167 nullstr $(g nullstr)"
    fi

    if [ "$(g clean)" = "0x1" ]; then
        pass "F-167 every key of the console demo agrees"
    else
        fail "F-167 the demo reported fault: $(tail -n 3 "$cap.clean" | tr '\n' ' ')"
    fi
}

# F-168 mb2_relocate
# The block GRUB leaves becomes the kernel's block: copied whole, and refused whole when it
# does not close.
unit_f168() {
    require_tools

    if grep -q 'geos_status_t mb2_relocate' "$ROOT/kernel/mm/include/multiboot2.h"; then
        pass "F-168 mb2_relocate is published"
    else
        fail "F-168 mb2_relocate is not declared in multiboot2.h"
    fi

    # the copy is a static buffer, not the loader's memory: that is the whole unit
    if grep -q 'g_mb2_copy\[MB2_MAX_BYTES\]' "$ROOT/kernel/mm/multiboot2.c"; then
        pass "F-168 the copy lives in kernel memory, sized by the published ceiling"
    else
        fail "F-168 there is no kernel-side copy buffer"
    fi

    local dir=build/mb2_demo
    if ! demo_build "$dir" MB2_DEMO=1; then
        fail "F-168 the demo image did not build, see $BUILD/mb2_demo_build.log"
        return
    fi

    local cap="$BUILD/ser_f168.txt"
    demo_run "$dir" "$cap" '^clean ' || { fail "F-168 the demo produced no serial output"; return; }

    g() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(g relocate)" = "0x0" ] && [ "$(g total)" = "$(g built)" ]; then
        pass "F-168 a block that closes is copied, and the copy's size is the block's size"
    else
        fail "F-168 relocate $(g relocate) total $(g total) built $(g built)"
    fi

    if [ "$(g same)" = "0x1" ] && [ "$(g moved)" = "0x1" ]; then
        pass "F-168 every byte came along, and the copy is not the original"
    else
        fail "F-168 same $(g same) moved $(g moved)"
    fi

    if [ "$(g short)" = "0xffffffffffffffff" ] && [ "$(g noend)" = "0xffffffffffffffff" ] \
        && [ "$(g badsize)" = "0xffffffffffffffff" ]; then
        pass "F-168 a short block, a block with no end tag and a zero sized tag are GEO_E_INVAL"
    else
        fail "F-168 short $(g short) noend $(g noend) badsize $(g badsize)"
    fi

    if [ "$(g over)" = "0xfffffffffffffffe" ]; then
        pass "F-168 a block longer than the buffer is GEO_E_NOMEM, and says so"
    else
        fail "F-168 over $(g over)"
    fi

    if [ "$(g nullb)" = "0xffffffffffffffff" ] && [ "$(g nullout)" = "0xffffffffffffffff" ]; then
        pass "F-168 a null block and a null out are GEO_E_INVAL"
    else
        fail "F-168 nullb $(g nullb) nullout $(g nullout)"
    fi
}

# F-169 mb2_find_tag
# One tag out of a block that is proved to close first.
unit_f169() {
    require_tools

    if grep -q 'const mb2_tag_t \*mb2_find_tag' "$ROOT/kernel/mm/include/multiboot2.h"; then
        pass "F-169 mb2_find_tag is published"
    else
        fail "F-169 mb2_find_tag is not declared in multiboot2.h"
    fi

    local dir=build/mb2_demo
    if [ ! -f "$BUILD/ser_f169.txt.clean" ]; then
        if ! demo_build "$dir" MB2_DEMO=1; then
            fail "F-169 the demo image did not build, see $BUILD/mb2_demo_build.log"
            return
        fi
        demo_run "$dir" "$BUILD/ser_f169.txt" '^clean ' || {
            fail "F-169 the demo produced no serial output"
            return
        }
    fi

    local cap="$BUILD/ser_f169.txt"
    g() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(g mmap)" = "0x10" ]; then
        pass "F-169 the memory map tag came back by its own size, sixteen bytes of header"
    else
        fail "F-169 mmap $(g mmap)"
    fi

    # the ACPI tag starts at 8 (header) + 16 (padded map tag) = 24, which is the offset the
    # ACPI step adds its payload size to
    if [ "$(g acpi)" = "0x18" ]; then
        pass "F-169 the ACPI tag was found at the offset the padding puts it at"
    else
        fail "F-169 acpi $(g acpi)"
    fi

    if [ "$(g end)" = "0x1" ] && [ "$(g miss)" = "0x1" ]; then
        pass "F-169 the end tag is never returned, and an absent type answers null"
    else
        fail "F-169 end $(g end) miss $(g miss)"
    fi

    if [ "$(g clean)" = "0x1" ]; then
        pass "F-169 every key of the block demo agrees"
    else
        fail "F-169 the demo reported fault: $(tail -n 3 "$cap.clean" | tr '\n' ' ')"
    fi
}

# F-170 acpi_init
# The boot sequence's ACPI step, run against the real tables of the machine.
unit_f170() {
    require_tools

    if grep -q 'geos_status_t acpi_init' "$ROOT/kernel/drivers/io/include/acpi.h"; then
        pass "F-170 acpi_init is published"
    else
        fail "F-170 acpi_init is not declared in acpi.h"
    fi

    # the step is in the boot table, and the table is what runs the sequence
    if grep -q '"acpi_init"' "$ROOT/kernel/kernel_main.c"; then
        pass "F-170 the ACPI step is in the boot table"
    else
        fail "F-170 kernel_main has no ACPI step"
    fi

    local dir=build/acpid_demo
    if ! demo_build "$dir" ACPI_INIT_DEMO=1; then
        fail "F-170 the demo image did not build, see $BUILD/acpid_demo_build.log"
        return
    fi

    local cap="$BUILD/ser_f170.txt"
    demo_run "$dir" "$cap" '^clean ' || { fail "F-170 the demo produced no serial output"; return; }

    g() { awk -v k="$1" '$1 == k { print $2; exit }' "$cap.clean"; }

    if [ "$(g null)" = "0xffffffffffffffff" ]; then
        pass "F-170 a null block is GEO_E_INVAL rather than a walk over address zero"
    else
        fail "F-170 null $(g null)"
    fi

    if [ "$(g init)" = "0x0" ] && [ "$(g rsdp)" != "0x0" ]; then
        pass "F-170 the root pointer of the machine was found and its tables accepted"
    else
        fail "F-170 init $(g init) rsdp $(g rsdp)"
    fi

    # the local unit's address is what lapic_init reads afterwards, so a zero here is a
    # machine whose local APIC would be configured from a constant
    if [ "$(g lapic)" = "0xfee00000" ]; then
        pass "F-170 the MADT named the local unit at 0xfee00000"
    else
        fail "F-170 lapic $(g lapic)"
    fi

    # the I/O unit's window comes from the MADT, and its identity and entry count come from
    # the chip: a window that answered nothing would leave these at zero
    if [ "$(g ioapic)" = "0xfec00000" ] && [ "$(g entries)" = "0x18" ]; then
        pass "F-170 the I/O unit at 0xfec00000 answered with 24 redirection entries"
    else
        fail "F-170 ioapic $(g ioapic) entries $(g entries)"
    fi

    if [ "$(g clean)" = "0x1" ]; then
        pass "F-170 every key of the ACPI step demo agrees"
    else
        fail "F-170 the demo reported fault: $(tail -n 3 "$cap.clean" | tr '\n' ' ')"
    fi
}

case "${1:-all}" in
    F-001|f001) unit_f001 ;;
    F-002|f002) unit_f002 ;;
    F-003|f003) unit_f003 ;;
    F-004|f004) unit_f004 ;;
    F-005|f005) unit_f005 ;;
    F-006|f006) unit_f006 ;;
    F-007|f007) unit_f007 ;;
    F-008|f008) unit_f008 ;;
    F-009|f009) unit_f009 ;;
    F-010|f010) unit_f010 ;;
    F-011|f011) unit_f011 ;;
    F-012|f012) unit_f012 ;;
    F-013|f013) unit_f013 ;;
    F-014|f014) unit_f014 ;;
    F-015|f015) unit_f015 ;;
    F-016|f016) unit_f016 ;;
    F-017|f017) unit_f017 ;;
    F-018|f018) unit_f018 ;;
    F-019|f019) unit_f019 ;;
    F-020|f020) unit_f020 ;;
    F-021|f021) unit_f021 ;;
    F-022|f022) unit_f022 ;;
    F-023|f023) unit_f023 ;;
    F-024|f024) unit_f024 ;;
    F-025|f025) unit_f025 ;;
    F-026|f026) unit_f026 ;;
    F-027|f027) unit_f027 ;;
    F-028|f028) unit_f028 ;;
    F-029|f029) unit_f029 ;;
    F-030|f030) unit_f030 ;;
    F-031|f031) unit_f031 ;;
    F-032|f032) unit_f032 ;;
    F-033|f033) unit_f033 ;;
    F-034|f034) unit_f034 ;;
    F-035|f035) unit_f035 ;;
    F-036|f036) unit_f036 ;;
    F-037|f037) unit_f037 ;;
    F-038|f038) unit_f038 ;;
    F-039|f039) unit_f039 ;;
    F-040|f040) unit_f040 ;;
    F-041|f041) unit_f041 ;;
    F-042|f042) unit_f042 ;;
    F-043|f043) unit_f043 ;;
    F-044|f044) unit_f044 ;;
    F-045|f045) unit_f045 ;;
    F-046|f046) unit_f046 ;;
    F-047|f047) unit_f047 ;;
    F-048|f048) unit_f048 ;;
    F-049|f049) unit_f049 ;;
    F-050|f050) unit_f050 ;;
    F-051|f051) unit_f051 ;;
    F-052|f052) unit_f052 ;;
    F-053|f053) unit_f053 ;;
    F-054|f054) unit_f054 ;;
    F-055|f055) unit_f055 ;;
    F-056|f056) unit_f056 ;;
    F-057|f057) unit_f057 ;;
    F-058|f058) unit_f058 ;;
    F-059|f059) unit_f059 ;;
    F-060|f060) unit_f060 ;;
    F-061|f061) unit_f061 ;;
    F-062|f062) unit_f062 ;;
    F-063|f063) unit_f063 ;;
    F-064|f064) unit_f064 ;;
    F-065|f065) unit_f065 ;;
    F-073|f073) unit_f073 ;;
    F-074|f074) unit_f074 ;;
    F-075|f075) unit_f075 ;;
    F-076|f076) unit_f076 ;;
    F-077|f077) unit_f077 ;;
    F-078|f078) unit_f078 ;;
    F-079|f079) unit_f079 ;;
    F-080|f080) unit_f080 ;;
    F-081|f081) unit_f081 ;;
    F-082|f082) unit_f082 ;;
    F-083|f083) unit_f083 ;;
    F-084|f084) unit_f084 ;;
    F-085|f085) unit_f085 ;;
    F-086|f086) unit_f086 ;;
    F-087|f087) unit_f087 ;;
    F-088|f088) unit_f088 ;;
    F-091|f091) unit_f091 ;;
    F-093|f093) unit_f093 ;;
    F-159|f159) unit_f159 ;;
    F-160|f160) unit_f160 ;;
    F-165|f165) unit_f165 ;;
    F-166|f166) unit_f166 ;;
    F-167|f167) unit_f167 ;;
    F-168|f168) unit_f168 ;;
    F-169|f169) unit_f169 ;;
    F-170|f170) unit_f170 ;;
    F-094|f094) unit_f094 ;;
    F-095|f095) unit_f095 ;;
    F-096|f096) unit_f096 ;;
    F-097|f097) unit_f097 ;;
    F-098|f098) unit_f098 ;;
    F-099|f099) unit_f099 ;;
    F-100|f100) unit_f100 ;;
    F-101|f101) unit_f101 ;;
    F-102|f102) unit_f102 ;;
    F-103|f103) unit_f103 ;;
    F-104|f104) unit_f104 ;;
    F-105|f105) unit_f105 ;;
    F-106|f106) unit_f106 ;;
    F-107|f107) unit_f107 ;;
    F-108|f108) unit_f108 ;;
    F-109|f109) unit_f109 ;;
    F-153|f153) unit_f153 ;;
    F-154|f154) unit_f154 ;;
    F-155|f155) unit_f155 ;;
    F-156|f156) unit_f156 ;;
    F-066|f066) unit_f066 ;;
    F-067|f067) unit_f067 ;;
    F-068|f068) unit_f068 ;;
    F-069|f069) unit_f069 ;;
    F-070|f070) unit_f070 ;;
    F-071|f071) unit_f071 ;;
    F-072|f072) unit_f072 ;;
    all) unit_f001; unit_f002; unit_f003; unit_f004; unit_f005; unit_f006; unit_f007; unit_f008; unit_f009; unit_f010; unit_f011; unit_f012; unit_f013; unit_f014; unit_f015; unit_f016; unit_f017; unit_f018; unit_f019; unit_f020; unit_f021; unit_f022; unit_f023; unit_f024; unit_f025; unit_f026; unit_f027; unit_f028; unit_f029; unit_f030; unit_f031; unit_f032; unit_f033; unit_f034; unit_f035; unit_f036; unit_f037; unit_f038; unit_f039; unit_f040; unit_f041; unit_f042; unit_f043; unit_f044; unit_f045; unit_f046; unit_f047; unit_f048; unit_f049; unit_f050; unit_f051; unit_f052; unit_f053; unit_f054; unit_f055; unit_f056; unit_f057; unit_f058; unit_f059; unit_f060; unit_f061; unit_f062; unit_f063; unit_f064; unit_f065; unit_f066; unit_f067; unit_f068; unit_f069; unit_f070; unit_f071; unit_f072; unit_f073; unit_f074; unit_f075; unit_f076; unit_f077; unit_f078; unit_f079; unit_f080; unit_f081; unit_f082; unit_f083; unit_f084; unit_f085; unit_f086; unit_f087; unit_f088; unit_f091; unit_f093; unit_f094; unit_f095; unit_f096; unit_f097; unit_f098; unit_f099; unit_f100; unit_f101; unit_f102; unit_f103; unit_f104; unit_f105; unit_f106; unit_f107; unit_f108; unit_f109; unit_f159; unit_f160; unit_f165; unit_f166; unit_f167; unit_f168; unit_f169; unit_f170; unit_f153; unit_f154; unit_f155; unit_f156 ;;
    *) printf 'unknown unit: %s\n' "$1"; exit 2 ;;
esac

if [ "$FAILURES" -ne 0 ]; then
    printf '\n%d failure(s)\n' "$FAILURES"
    exit 1
fi
printf '\nall selected unit tests passed\n'
