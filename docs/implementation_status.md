# Implementation status

State of the repository, updated at the end of every unit (AR-10, PD-09).

## M0 - boot, image, serial

| Unit | Function | File | Test | State |
| :--- | :--- | :--- | :--- | :--- |
| F-001 | `_start` | `boot/asm/boot.asm` | `tests/unit_test.sh F-001` | green |
| F-002 | `enable_sse` | `boot/asm/boot.asm` | `tests/unit_test.sh F-002` | green |
| F-003 | `build_page_tables` | `boot/asm/paging.asm` | `tests/unit_test.sh F-003` | green |
| F-004 | `enable_long_mode` | `boot/asm/paging.asm` | `tests/unit_test.sh F-004` | green |
| F-005 | `load_gdt` | `boot/asm/gdt.asm` | `tests/unit_test.sh F-005` | green |
| F-006 | `kernel_entry_asm` | `boot/asm/kernel_entry.asm` | `tests/unit_test.sh F-006` | green |
| F-007 | `load_idt` | `boot/asm/isr_stubs.asm` | `tests/unit_test.sh F-007` | green |
| F-008 | `load_tr` | `boot/asm/gdt.asm` | `tests/unit_test.sh F-008` | green |
| F-009 | `enter_ring3_iretq` | `boot/asm/transition.asm` | `tests/unit_test.sh F-009` | green |
| F-010 | `syscall_entry_asm` | `boot/asm/transition.asm` | `tests/unit_test.sh F-010` | green |
| F-011 | `switch_to` | `boot/asm/switch.asm` | `tests/unit_test.sh F-011` | green |
| F-012 | `read_cr3` / `write_cr3` | `boot/asm/cpu.asm` | `tests/unit_test.sh F-012` | green |
| F-013 | `flush_tlb` | `boot/asm/cpu.asm` | `tests/unit_test.sh F-013` | green |

## M1 - kernel core

| Unit | Function | File | Test | State |
| :--- | :--- | :--- | :--- | :--- |
| F-014 | `kernel_main` | `kernel/kernel_main.c` | `tests/unit_test.sh F-014` | green |
| F-015 | `serial_init` | `drivers/io/serial.c` | `tests/unit_test.sh F-015` | green |
| F-016 | `serial_write` | `drivers/io/serial.c` | `tests/unit_test.sh F-016` | green |
| F-017 | `serial_write_hex` / `serial_write_dec` | `drivers/io/serial.c` | `tests/unit_test.sh F-017` | green |
| F-018 | `serial_panic_dump` | `drivers/io/serial.c` | `tests/unit_test.sh F-018` | green |
| F-019 | `cpu_local_init` | `arch/x86_64/cpu_local.c` | `tests/unit_test.sh F-019` | green |
| F-020 | `cpu_current` | `arch/x86_64/cpu_local.c` | `tests/unit_test.sh F-020` | green |
| F-021 | `gdt_init` | `arch/x86_64/gdt_tss.c` | `tests/unit_test.sh F-021` | green |
| F-022 | `tss_init` | `arch/x86_64/gdt_tss.c` | `tests/unit_test.sh F-022` | green |
| F-023 | `tss_set_rsp0` | `arch/x86_64/gdt_tss.c` | `tests/unit_test.sh F-023` | green |
| F-024 | `tss_set_ist` | `arch/x86_64/gdt_tss.c` | `tests/unit_test.sh F-024` | green |
| F-025 | `idt_init` | `arch/x86_64/interrupts/idt.c` | `tests/unit_test.sh F-025` | green |
| F-026 | `idt_set_gate` | `arch/x86_64/interrupts/idt.c` | `tests/unit_test.sh F-026` | green |
| F-027 | `isr_register` | `arch/x86_64/interrupts/isr_dispatch.c` | `tests/unit_test.sh F-027` | green |
| F-028 | `isr_dispatch` | `arch/x86_64/interrupts/isr_dispatch.c` | `tests/unit_test.sh F-028` | green |
| F-029 | `isr_panic` | `arch/x86_64/interrupts/isr_dispatch.c` | `tests/unit_test.sh F-029` | green |
| F-030 | `lapic_init` | `arch/x86_64/interrupts/lapic.c` | `tests/unit_test.sh F-030` | green |
| F-031 | `lapic_eoi` | `arch/x86_64/interrupts/lapic.c` | `tests/unit_test.sh F-031` | green |
| F-032 | `lapic_arm_deadline` | done |
| F-033 | `lapic_send_ipi` | done |
| F-034 | `ioapic_init` | done |
| F-035 | `ioapic_route` | done |
| F-036 | `acpi_parse_rsdp` | done |
| F-037 | `acpi_madt_foreach` | done |
| F-038 | `panic` | done, on both channels: serial and the framebuffer console |
| F-039 | `log_push` | done |
| F-040 | `pmm_init` | `kernel/mm/pmm.c` | `tests/unit_test.sh F-040` | green |
| F-041 | `pmm_alloc_frame` | `kernel/mm/pmm.c` | `tests/unit_test.sh F-041` | green |
| F-042 | `pmm_alloc_contiguous` | `kernel/mm/pmm.c` | `tests/unit_test.sh F-042` | green |
| F-043 | `pmm_free_frame` | `kernel/mm/pmm.c` | `tests/unit_test.sh F-043` | green |
| F-044 | `pmm_reserve` | `kernel/mm/pmm.c` | `tests/unit_test.sh F-044` | green |
| F-045 | `vmm_init` | `kernel/mm/vmm.c` | `tests/unit_test.sh F-045` | green |
| F-046 | `vmm_new_space` | `kernel/mm/vmm.c` | `tests/unit_test.sh F-046` | green |
| F-047 | `vmm_destroy_space` | `kernel/mm/vmm.c` | `tests/unit_test.sh F-047` | green |
| F-048 | `vmm_alloc_asid` | `kernel/mm/vmm.c` | `tests/unit_test.sh F-048` | green |
| F-049 | `vmm_map` | `kernel/mm/vmm.c` | `tests/unit_test.sh F-049` | green |
| F-050 | `vmm_map_huge` | `kernel/mm/vmm.c` | `tests/unit_test.sh F-050` | green |
| F-051 | `vmm_map_mmio` | `kernel/mm/vmm.c` | `tests/unit_test.sh F-051` | green |
| F-052 | `vmm_map_range` | `kernel/mm/vmm.c` | `tests/unit_test.sh F-052` | green |
| F-053 | `vmm_unmap` | `kernel/mm/vmm.c` | `tests/unit_test.sh F-053` | green |
| F-054 | `vmm_switch` | `kernel/mm/vmm.c` | `tests/unit_test.sh F-054` | green |
| F-055 | `vmm_invalidate` | `kernel/mm/vmm.c` | `tests/unit_test.sh F-055` | green |
| F-056 | `uaccess_copy_from` | `kernel/mm/uaccess.c` | `tests/unit_test.sh F-056` | green |
| F-057 | `uaccess_copy_to` | `kernel/mm/uaccess.c` | `tests/unit_test.sh F-057` | green |
| F-058 | `kmalloc` | `kernel/mm/heap.c` | `tests/unit_test.sh F-058` | green |
| F-059 | `kfree` | `kernel/mm/heap.c` | `tests/unit_test.sh F-059` | green |
| F-060 | `runqueue_init` | `kernel/sched/runqueue.c` | `tests/unit_test.sh F-060` | green |
| F-061 | `runqueue_push` | `kernel/sched/runqueue.c` | `tests/unit_test.sh F-061` | green |
| F-062 | `runqueue_pop_highest` | `kernel/sched/runqueue.c` | `tests/unit_test.sh F-062` | green |
| F-063 | `scheduler_init` | `kernel/sched/scheduler.c` | `tests/unit_test.sh F-063` | green, and wired in as the tenth boot stage |
| F-064 | `scheduler_enqueue` | `kernel/sched/scheduler.c` | `tests/unit_test.sh F-064` | green |
| F-065 | `scheduler_pick_next` | `kernel/sched/scheduler.c` | `tests/unit_test.sh F-065` | green |
| F-066 | `scheduler_tick` | `kernel/sched/scheduler.c` | `tests/unit_test.sh F-066` | green |
| F-067 | `scheduler_yield` | `kernel/sched/scheduler.c` | `tests/unit_test.sh F-067` | green |
| F-068 | `scheduler_switch` | `kernel/sched/scheduler.c` | `tests/unit_test.sh F-068` | green |
| F-069 | `preempt_disable`, `preempt_enable` | `kernel/sched/scheduler.c` | `tests/unit_test.sh F-069` | green |
| F-070 | `ring_queue_init` | `kernel/sched/ring_queue.c` | `tests/unit_test.sh F-070` | green |
| F-071 | `ring_queue_push` | `kernel/sched/ring_queue.c` | `tests/unit_test.sh F-071` | green |
| F-072 | `ring_queue_pop` | `kernel/sched/ring_queue.c` | `tests/unit_test.sh F-072` | green |
| F-073 | `elf_validate` | `kernel/exec/elf_loader.c` | `tests/unit_test.sh F-073` | green |
| F-074 | `elf_read_abi_note` | `kernel/exec/elf_loader.c` | `tests/unit_test.sh F-074` | green |
| F-075 | `elf_load` | `kernel/exec/elf_loader.c` | `tests/unit_test.sh F-075` | green |
| F-076 | `process_create` | `kernel/exec/process.c` | `tests/unit_test.sh F-076` | green |
| F-077 | `process_exit` | `kernel/exec/process.c` | `tests/unit_test.sh F-077` | green |
| F-078 | `thread_create` | `kernel/exec/thread.c` | `tests/unit_test.sh F-078` | green |
| F-079 | `thread_exit` | `kernel/exec/thread.c` | `tests/unit_test.sh F-079` | green |
| F-080 | `thread_block` | `kernel/exec/thread.c` | `tests/unit_test.sh F-080` | green |
| F-081 | `thread_wake` | `kernel/exec/thread.c` | `tests/unit_test.sh F-081` | green |
| F-082 | `syscall_init` | `kernel/arch/x86_64/syscall/syscall_gateway.c` | `tests/unit_test.sh F-082` | green |
| F-083 | `syscall_register` | `kernel/arch/x86_64/syscall/syscall_table.c` | `tests/unit_test.sh F-083` | green |
| F-084 | `syscall_dispatch` | `kernel/arch/x86_64/syscall/syscall_gateway.c` | `tests/unit_test.sh F-084` | green |
| F-085 | `sys_null` | `kernel/arch/x86_64/syscall/syscall_gateway.c` | `tests/unit_test.sh F-085` | green |
| F-086 | `sys_yield` | `kernel/arch/x86_64/syscall/syscall_gateway.c` | `tests/unit_test.sh F-086` | green |
| F-087 | `sys_exit` | `kernel/arch/x86_64/syscall/syscall_gateway.c` | `tests/unit_test.sh F-087` | green |
| F-088 | `sys_read_async` | `kernel/arch/x86_64/syscall/syscall_gateway.c` | `tests/unit_test.sh F-088` | green |
| F-091 | `sys_thread_create` | `kernel/arch/x86_64/syscall/syscall_gateway.c` | `tests/unit_test.sh F-091` (15 checks) | green |
| F-093 | `sys_clock` | `kernel/arch/x86_64/syscall/syscall_gateway.c` | `tests/unit_test.sh F-093` (13 checks) | green |
| F-094 | `pci_init` | `kernel/drivers/io/pci.c` | `tests/unit_test.sh F-094` | green |
| F-095 | `pci_enumerate` | `kernel/drivers/io/pci.c` | `tests/unit_test.sh F-095` | green |
| F-096 | `pci_find_class` | `kernel/drivers/io/pci.c` | `tests/unit_test.sh F-096` | green |
| F-097 | `pci_bar_read` | `kernel/drivers/io/pci.c` | `tests/unit_test.sh F-097` | green |
| F-098 | `pci_enable_device` | `kernel/drivers/io/pci.c` | `tests/unit_test.sh F-098` | green |
| F-099 | `pci_msi_enable` | `kernel/drivers/io/pci.c` | `tests/unit_test.sh F-099` | green |
| F-100 | `ps2_init` | `kernel/drivers/io/ps2.c` | `tests/unit_test.sh F-100` | green |
| F-101 | `ps2_poll` | `kernel/drivers/io/ps2.c` | `tests/unit_test.sh F-101` | green |
| F-102 | `nvme_init` | `kernel/drivers/io/nvme.c` | `tests/unit_test.sh F-102` | green |
| F-103 | `nvme_reset` | `kernel/drivers/io/nvme.c` | `tests/unit_test.sh F-103` | green |
| F-104 | `nvme_enable` | `kernel/drivers/io/nvme.c` | `tests/unit_test.sh F-104` | green |
| F-105 | `nvme_queue_init` | `kernel/drivers/io/nvme.c` | `tests/unit_test.sh F-105` | green |
| F-106 | `nvme_submit` | `kernel/drivers/io/nvme.c` | `tests/unit_test.sh F-106` | green |
| F-107 | `nvme_poll_completion` | `kernel/drivers/io/nvme.c` | `tests/unit_test.sh F-107` | green |
| F-108 | `nvme_irq` | `kernel/drivers/io/nvme.c` | `tests/unit_test.sh F-108` | green |
| F-109 | `nvme_read_async` | `kernel/drivers/io/nvme.c` | `tests/unit_test.sh F-109` | green |
| F-110 | `hda_init` | `kernel/drivers/audio/hda/hda_controller.c` | `tests/unit_test.sh F-110` | written, awaiting the real Arch HDA |
| F-111 | `hda_reset` | `kernel/drivers/audio/hda/hda_controller.c` | `tests/unit_test.sh F-111` | written, awaiting the real Arch HDA |
| F-112 | `hda_corb_init` | `kernel/drivers/audio/hda/hda_controller.c` | `tests/unit_test.sh F-112` | written, awaiting the real Arch HDA |
| F-113 | `hda_codec_cmd` | `kernel/drivers/audio/hda/hda_controller.c` | `tests/unit_test.sh F-113` | written, awaiting the real Arch HDA (the emulator never answers) |
| F-114 | `hda_stream_config` | `kernel/drivers/audio/hda/hda_stream.c` | `tests/unit_test.sh F-114` | written, awaiting the real Arch HDA |
| F-115 | `hda_stream_write` | `kernel/drivers/audio/hda/hda_stream.c` | `tests/unit_test.sh F-115` | written, awaiting the real Arch HDA |
| F-116 | `hda_stream_start` | `kernel/drivers/audio/hda/hda_stream.c` | `tests/unit_test.sh F-116` | written, awaiting the real Arch HDA |
| F-117 | `hda_irq` | `kernel/drivers/audio/hda/hda_stream.c` | `tests/unit_test.sh F-117` | written, awaiting the real Arch HDA (no completion without a codec) |
| F-153 † | `thread_enter_ring3` | `boot/asm/transition.asm` | `tests/unit_test.sh F-153` (8 checks) | green (added during development, not in v1.0) |
| F-154 † | `scheduler_activate` | `kernel/sched/scheduler.c` | `tests/unit_test.sh F-154` (11 checks) | green (added during development, not in v1.0) |
| F-155 † | `process_destroy` | `kernel/exec/process.c` | `tests/unit_test.sh F-155` (10 checks) | green (added during development, not in v1.0) |
| F-156 † | `scheduler_start_first` | `kernel/sched/scheduler.c` | `tests/unit_test.sh F-156` (9 checks) | green (added during development, not in v1.0) |
| F-159 † | `fb_probe` | `kernel/drivers/gpu/framebuffer.c` | `tests/unit_test.sh F-159` (14 checks) | green (added during development, not in v1.0) |
| F-160 † | `fb_present_rect` | `kernel/drivers/gpu/framebuffer.c` | `tests/unit_test.sh F-160` (9 checks) | green (added during development, not in v1.0) |
| F-165 † | `console_init` | `kernel/drivers/gpu/console.c` | `tests/unit_test.sh F-165` (10 checks) | green (added during development, not in v1.0) |
| F-166 † | `console_putc` | `kernel/drivers/gpu/console.c` | `tests/unit_test.sh F-166` (10 checks) | green (added during development, not in v1.0) |
| F-167 † | `console_write` | `kernel/drivers/gpu/console.c` | `tests/unit_test.sh F-167` (4 checks) | green (added during development, not in v1.0) |
| F-168 † | `mb2_relocate` | `kernel/mm/multiboot2.c` | `tests/unit_test.sh F-168` (7 checks) | green (added during development, not in v1.0) |
| F-169 † | `mb2_find_tag` | `kernel/mm/multiboot2.c` | `tests/unit_test.sh F-169` (4 checks) | green (added during development, not in v1.0) |
| F-170 † | `acpi_init` | `kernel/drivers/io/acpi.c` | `tests/unit_test.sh F-170` (7 checks) | green (added during development, not in v1.0) |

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
  `CR0` keeps EM clear with MP and NE set, `CR4` reports OSFXSR and OSXMMEXCPT;
  F-003 green, the PML4, the three PDPTs and the three page directories are read
  back from physical memory: entries 0, 256 and 511 point at three distinct
  PDPTs, the kernel PDPT is taken at entry 510, each PDPT entry carries a
  present, writable, non huge pointer to its own directory, and entry 511 of a
  directory maps physical `0x3fe00000` with the huge bit; F-004 green, `CR0`
  reports paging and write protect, `CR4` reports PAE, `CS` is `0008` with the
  long mode bit and `RIP` sits at `0xffffffff8010118d` in the higher half;
  F-005 green, descriptor 1 reads `00a09a000000ffff` and descriptor 4
  `00a0fa000000ffff` straight out of physical memory, `GDTR` holds base
  `0xffffffff80102000` with limit `0x27`, and `CS`/`DS`/`ES`/`SS` read
  `0008`/`0010`/`0010`/`0010` after the reload.

F-002 numbers moved with F-004 on purpose: the register dump is taken after the
deliberate halt, so `CR0` and `CR4` now also show paging, write protect and PAE.
The test only asserts the bits the unit owns.

## Notes on the test harness

The harness builds 46 demo variants, one per unit, and it used to pay three costs that
had nothing to do with the unit under test: a full compile per variant because each tree
was wiped first, that compile happening on a 9p share at 10 s per variant instead of 2 s
on ext4, and two demos pushing 64 KiB through the emulated 16550 at roughly 45 s each
before the test waited out the rest of a 120 s timeout.

- `tools/sync_tree.sh` mirrors the tree into a local directory and `tools/test_fast.sh`
  builds and tests there. `build/` is not copied: it belongs to the machine that compiles.
- Each variant tree is now kept. One tree belongs to one variant, so make only rebuilds
  what changed -- 0.2 s when nothing did, 0.5 s for one touched source or header, against
  2.1 s for a cold build. `-MMD -MP` in the `Makefile` is what makes that safe: a header
  change still rebuilds every object that included it. `GEOS_REBUILD_ALL=1` restores the
  wipe when a build is suspected of being stale.
- `qemu_until()` stops a run as soon as the demo's last known line lands on the serial
  file, so the budget bounds a hang rather than pricing every run at the timeout.
- The 64 KiB dumps in F-018 and F-039 are folded into FNV-1a 64 in the guest through a
  test-only tap in `serial.c`. The dump runs unchanged and the checksum covers every byte
  it would have sent; the short dump in both demos still goes out through the port, and
  F-016/F-017 keep the port itself under test.

Per unit, wall clock: F-018 60 s to 3 s, F-039 250 s to 2 s, F-049 122 s to 2 s. The
`python3` dependency is optional: without it the two checksum tests compare against
recorded constants instead of recomputing them from the generator.

## Notes on the naming alignment

Everything in the paging path now carries the name the reference sheet gives it, and
the sheet was re-read in full (§0 to §8) before this pass rather than consulted line
by line: the point of the pass was to find the names no unit had needed yet, which a
targeted read does not show.

Renamed, `kernel/mm/include/vmm.h`, `kernel/mm/vmm.c`, `boot/asm/demo_asid.asm` and
one `readelf` in the harness:

| was | is | where the sheet says it |
| :--- | :--- | :--- |
| `VMM_PTE_PRESENT/WRITE/USER/PWT/PCD/ACCESSED/DIRTY/HUGE/GLOBAL` | `PG_PRESENT/RW/USER/PWT/PCD/ACCESSED/DIRTY/HUGE/GLOBAL` | §3.3 |
| `VMM_PTE_ADDR` | `PG_ADDR_MASK` | §3.3 |
| `VMM_PTE_PAT` | `PG_PAT` | §3.3 |
| `VMM_PTE_NX` | `PG_NX` | §3.3 |
| `VMM_ENTRIES` | `PML4E_COUNT` | §3.3 |
| `VMM_DIRECT_BASE` | `DIRECT_MAP_BASE` | §3.3 |
| `VMM_KERNEL_BASE` | `KERNEL_BASE` | §3.3 |
| `table_at` | `phys_to_virt` | §4 |
| `g_asid_next` | `g_next_asid` | §7 |

Added because the sheet names them and the code was writing the value out instead:
`HUGE_2M` and `HUGE_1G` (§3.3), now what `vmm_map_huge` uses for its size and its
alignment mask instead of two shifts, with a static assertion tying each to the bit
the walk shifts by; and `PG_PAT_PDE`, the same selector at bit 12 in a huge leaf,
declared so the file says both halves of the rule.

`g_kernel_space` (§7) now exists: `vmm_init` fills one static `address_space_t` with
the tables it adopted, tag zero, reference one, and publishes the pointer. Nothing
about the kernel's space was a lie before — every check compared `root_phys` — but a
caller had to reconstruct which space it was holding. `is_own_space` tests the
descriptor first now, and the two root comparisons stay behind it for a null space
and for one whose root was never set.

Deliberately not touched, and why:

- `MSR_EFER`, `MSR_STAR`, `MSR_LSTAR`, `MSR_FMASK`, `MSR_FS_BASE`, `MSR_TSC_AUX`
  (§3.4) and the `PAT_WB/WT/UC_MINUS/UC` values: `cpu.h` holds only the registers a
  unit actually reads or writes, and `syscall_init` (F-082) is what brings the first
  four. Adding them now would be a definition nothing calls, which that header
  argues against in its own first comment.
- `VEC_*` (§3.5): the vectors in use are literals inside demos, and the naming
  belongs to `lapic.h`/`isr_dispatch.h` when the first driver allocates a vector.
- `PAGE_SIZE`, already `4096ULL` in `pmm.h` and already the sheet's value.
- `lapic.c`, `ioapic.c` and `acpi.c` each `#define DIRECT_MAP_BASE` locally. They were
  spelling it the sheet's way before this pass; the three copies are what the day a
  shared memory-map header appears will remove, not this rename.
- `geo_bool_t` (`abi/types.h`) against the sheet's `geos_bool_t`: an ABI name, decided
  with `abi/` and not with the memory unit.

F-045 to F-051 were rebuilt and re-run after the rename: 7 sections, every check
green, and no leftover of any old name remains under `kernel/`, `boot/` or `tests/`.

## Notes on F-052

`vmm_map_range` is the loop every loader writes by hand, with the leaf size decided per
chunk instead of per caller. `pages` counts 4 KiB pages, so the count is the same unit
whether the run ends up huge or not, and `pages == 0` is refused before anything else:
a loop over nothing that returns `GEO_OK` is how a caller with an unset length starts
mapping at address zero.

The hint is `VMM_HUGE` in `flags`, and it is stripped before the callees see it. 2 MiB
at a time when `left >= HUGE_2M / PAGE_SIZE` and both addresses sit on a 2 MiB
boundary; the head and the tail that do not fit fall back to `vmm_map`, one page each.
A `VMM_USER` request ignores the hint entirely, because F-050 refuses a user leaf in
v1 and a run that is uniform 4 KiB is predictable where a mixed one is not.

Errors come from the callees unchanged. A failure part way leaves the pages already
mapped: undoing a range is F-053's, and the alternative -- a caller-side undo loop with
no `vmm_unmap` to call -- would be a second unmap implementation written in a hurry.

The demo maps three pages and reads the fourth leaf to prove the loop stopped where it
was told, then 512 pages to get one 2 MiB leaf, then 514 to get a leaf, a page table
and two tail pages, and checks the region list those runs left: two regions, the
second ending on the last page requested. Four refusals (empty run, missing request,
unaligned base, the kernel space) and the frame accounting close it: six frames total,
four of them the runs' own tables, and zero net after the space is destroyed.

## Notes on F-053

`vmm_unmap` is F-052's inverse with the same unit of count, and it is written as two
passes on purpose. The first walks every page: a page that is not there stops the call
with `GEO_E_FAULT` and nothing is written, because a range half unmapped leaves the
caller holding a region it can no longer name. A page sitting under a 2 MiB leaf stops
it too: clearing the leaf would unmap 511 pages nobody asked about, splitting it is a
walk this unit does not have, and v1 only builds large leaves for the kernel's own
mappings, which are not a process's to unmap.

The second pass clears the entries and, if the space is the one in CR3, drops each
translation as it goes. Tables stay with the space even when they end up empty -- a
later mapping reuses them and F-047 collects them, which is why the demo's frame count
does not move when eight pages are unmapped and returns to zero only at destruction.

The region list is cut by `vma_trim`, which handles the four shapes a run can have
against a sorted list: whole regions removed, a head trimmed, a tail trimmed, and a run
that sits inside one region -- the only case that needs a node, taken from the pool
*before* the first entry is cleared so that a full pool cannot leave the tables and the
list disagreeing.

`entry_to_flags` (§4) arrived with it, as the sheet's ordering rule asks: the inverse of
`vmm_flags_to_entry`, present means `VMM_READ`, and the no execute bit absent means
`VMM_EXEC`. It deliberately does not recover `VMM_MMIO` or `VMM_WC`: a write combining
leaf names entry four of the pattern table, and a leaf with neither cache bit may be
either, so a caller that needs to know kept the request it mapped with.

The demo maps eight pages as one run, cuts two out of the middle (two regions), one off
the head (the first region starts at `0x11000`), four off the tail (one region left) and
finally the last one (no regions), reading the leaf and the list after each cut. Then
the refusals, where the sheet's `GEO_E_FAULT` (-3) has to be distinguishable from the
argument errors (-1) of the rest of the file.

## Notes on F-049

`vmm_map` is where the page tables stop being boot tables and start being a service. It
maps one page and it says no a lot: unaligned, non canonical, above the user limit,
inside the kernel space, write without read, huge, already mapped. Each of those is a
call that would otherwise produce a mapping the rest of the kernel assumes cannot exist.

- The entry bits have a single source. `vmm_flags_to_entry` is the only place a
  `page_flags_t` becomes a `page_entry_t`, and it returns zero for a combination it will
  not encode. `vmm_map` treats that zero as a refusal rather than as a present-and-nothing
  entry, so `WRITE` without `READ` cannot slip through the table builder.
- Execution is opt in. The no execute bit is set unless `VMM_EXEC` was asked for, which
  means the default for every page in the system is non executable. The demo reads a
  writable user entry back as `0x8000000000200007` -- present, write, user, no execute --
  and a read-only one as `0x201005`, present and user with the no execute bit clear.
- The region list is what makes the space destructible and what F-053 will unmap from. It
  is sorted and non overlapping, and the insert merges a neighbour with identical rights,
  so the third page of the demo joins the second: the demo asks for three pages with two
  different rights and gets two regions, `0x1000-0x2000` and `0x2000-0x4000`.
- A refusal is not allowed to half happen. The region node is taken before the first
  table is allocated, the overlap is probed before anything is written, and the page table
  entry is written last, immediately before the region is recorded. The demo maps a page,
  then asks for the same page again, and reads the entry back unchanged.
- The kernel space is not a target. `vmm_map` takes the space to map into; mapping into
  the kernel's own tables would let a caller add user mappings to the tables every space
  shares, so the address of the boot root is refused.
- Frames are accounted for, because a leak here is invisible until the machine is out of
  memory. The demo starts from a fresh space, maps three pages, and finds exactly three
  table frames spent -- the pointer table, the directory and the page table -- with the
  pointer and directory levels shared between pages that fall in the same table. After
  the space is destroyed the free count is back where it started.
- The first full run of this unit also exposed a fault that had nothing to do with
  mapping: F-036's demo died with `#GP` on a `movaps` inside `acpi_find_rsdp`. The call
  came from a demo routine whose prologue had popped a multiple of sixteen bytes, so the
  callee entered with `rsp` eight bytes off and gcc's aligned store to a local hit an
  unaligned address. The ABI number is easy to state -- at the `call`, `rsp` must be a
  multiple of sixteen -- and easy to get wrong in hand written asm, and it fails by
  decoder choice rather than by logic, so a demo can sit broken until the compiler
  starts using SSE in a callee. Twenty seven routines were off; each now adjusts `rsp`
  by eight around its body, and the audit that found them is `tools/check_stack_align.py`.
- Forty bytes for `vma_t` with four named fields is nine words against five. The sheet
  fixes the size, so the layout is filled out explicitly with `pad` and `reserved` and
  asserted, rather than left to the compiler to pad silently.

## Notes on F-050

`vmm_map_huge` is `vmm_map` with the walk stopped one level short: the entry lands in the
table the last step would have pointed at, and the physical address is stored with
twenty one or thirty low bits gone. Everything that makes that safe is a refusal.

- The level is a gate, not a hint. Two and three are the only large pages the CPU can
  name, and a caller asking for one or four gets `GEO_E_INVAL` rather than a rounded
  mapping. The demo reads both refusals back.
- Both addresses are checked against the size, not against 4 KiB. An unaligned physical
  frame is the quiet one: the entry stores the frame with its low bits cleared, so the
  page would map memory next to the one that was asked for and every later check would
  agree with it.
- `VMM_USER` is refused. A 2 MiB user page would have to answer what F-053 does when it
  unmaps half of it, and that answer is a table split this unit does not have.
- The tables the walk builds carry present and write only, never the huge bit: a huge
  entry in the path is a mapping that covers more than the request does, so it is
  refused instead of replaced. The demo reads the pointer table entry back as `0x3`.
- What a large page is worth is the frames it does not spend. The demo maps a 2 MiB page
  and a 1 GiB page into one space: the first costs a pointer table and a directory, the
  second shares that pointer table and costs nothing, so two pages cost two table frames
  against the three that a single 4 KiB page costs. Destroying the space gives all four
  frames back, root and descriptor included.
- The region list is the same list, at the same granularity: a 2 MiB region and a 1 GiB
  region, and a 4 KiB request inside the first is refused by the overlap probe before the
  walk starts. That is what makes the eventual unmap of a large page a region operation
  rather than a table scan.

Not yet verified: F-089, F-090 and F-092, blocked on the drivers they call (the GPU submit path, the HDA stream, and the .gap pack loader), and F-118 and beyond, nothing written. F-159 and F-160 are green: the framebuffer the firmware leaves behind is adopted and drawn into, and the two units are the floor F-118 to F-123 will fall back on. F-091 and F-093 are green and were done before their neighbours for that reason: a worker thread and the frame clock call no device at all. F-110 to F-117 are written and verified against the controller registers; F-113 and F-117 also need a codec that answers, and the HDA model of QEMU 8.2.2 does not consume a command at all; the whole block waits for the real Arch HDA to be run by hand, and no test is written for it yet. Two wiring points are closed and green: F-063 is the tenth stage of the boot sequence (the sequence is ten steps, F-014 reads the idle thread g_cpu_locals.current back off the machine), and F-038 writes its banner and message to the framebuffer console as well as the serial port, which is what makes a failure visible on a machine with no cable. The boot ends announcing GEOS idle; it cannot yet hand the CPU to a thread of a process, because the first such thread is a Ring 3 thread and needs an image (F-075, F-134).

## Notes on F-051

A device page is the one mapping whose failure is silent: the register access works and
reads a value the cache kept from a previous life. So the cache policy is not a hint the
caller passes, it is bits this unit writes and reads back.

- Two policies, and no third. Without `wc` the leaf carries PCD and PWT, which is UC by
  the pattern table's PA3. With it, PA4 of MSR_PAT is programmed to `0x01` (write
  combining) and the leaf carries the pattern bit with PCD and PWT clear. The demo reads
  the MSR before and after: `0x0007040600070406` becomes `0x0007040601070406`, one byte
  changed and the three entries the processor reset left as they were.
- The leaves are read back the same way F-049 reads its own: `0x80000000fee0001b` for the
  uncached BAR page, `0x80000000e0000083` for the write combining one. Present, writable,
  no execute, and exactly one cache selector.
- Measurement of success is not "the call returned". `MSR_PAT` is the state that makes
  the second policy mean anything, and programming it lazily on every call is cheaper
  than remembering whether it was done, so `pat_set_pa4_wc` writes it unconditionally.
- A page that already has a leaf is refused rather than re-attributed. The direct map
  covers RAM, F-045 settled the cache bits of the two device windows through
  `set_uncached`, and a mapping that quietly changed either would alter what every other
  unit sees through an address it already holds. The demo proves the rule twice: once on
  its own BAR page, once on the kernel image.
- The refusal happens before the first write. The range is walked page by page and every
  page must be free before any table is allocated or any leaf written, so a refused call
  leaves the tables as they were -- and an accepted one costs one pointer table, one
  directory and one page table for the whole range, three frames for four pages.
- The address must be in the kernel half. A supervisor leaf below `USER_ADDR_MAX` would
  not be reachable from Ring 3 today, but it would occupy the range the heap and the
  stack grow into, and the first unit that hands out user addresses would inherit it.
- `g_mmio_pages` counts what this unit mapped, next to `g_vma_live` and `g_asid_live`,
  because `vmm_state_t` is fixed at sixteen bytes by the sheet and the count does not
  belong in a structure whose layout is promised.

## Notes on F-048

`vmm_alloc_asid` turns the tag into a real allocator. The counter alone already made a
tag unique in time, which is what protects a new space from the dead translations of the
previous holder; the bit map makes it unique among *live* spaces once tags come back;
and the second map -- the worn one -- is what tells a virgin tag from a recycled one.

- A tag used for the first time is handed out with no purge at all: nothing in the TLB
  can carry it. A recycled tag is purged first, and only then does it leave the
  allocator: `INVPCID` type one with the tag in the descriptor when the processor has
  both the instruction and `CR4.PCIDE` set, and a `CR3` reload otherwise. The second
  form is not a fallback nobody took: with `PCIDE` clear every entry is in the untagged
  context, so reloading `CR3` is what actually drops the old owner's translations, while
  `INVPCID` on a numbered tag would flush nothing and look like it worked.
- The purge happens inside the lock. A tag must not reach a second space while its
  previous owner's entries are still there, and the purge is one instruction.
- The counter is published as `g_asid_next` because the wrap cannot be observed by
  allocating from below: 4095 spaces would be needed. The demo starts it at the top
  instead, which is a white box reading of the same contract.
- `g_asid_flush` counts purges, so "virgin tags cost nothing" and "recycled ones cost
  exactly one" are two readings of one number rather than two flags.
- The scan is under the same locked exchange the rest of the kernel uses, because two
  CPUs may create spaces at once; with all `MAX_ASID-1` tags live the allocator asserts,
  since a silent zero would be a second kernel space.

## Notes on F-047

`vmm_destroy_space` is the unit that has to be right about what it does *not* free. It
decrements the count first and returns if the space is still referenced, so a mapping
shared with a second holder survives the first one letting go. At zero it sweeps the
top level table, skipping slots 256 and 511 by index, frees every subtree it finds,
then the root, then the tag, then the descriptor.

- The skip is by index, not by comparing frame addresses: the two kernel slots hold
  tables the kernel built once and every space shares. Freeing one would take the direct
  map or the image away from the next space created, and the failure would appear as a
  page fault in an unrelated process.
- A huge entry is not descended into and not freed. It maps a data frame, and this unit
  owns tables. The only huge entries in the system today are under the kernel slots,
  which are skipped anyway, but the rule is stated where the sweep is.
- The descriptor lives inside one of the frames being freed, so `root`, `asid` and its
  own physical address are read out before anything goes back to the allocator.
- `asid` and the live count: F-046's counter now consults a 4096 bit map, so a tag that
  was given back is skipped by the counter until it is free again, and a tag is never
  handed out twice while its space lives. `g_asid_live` is published for the demo; F-048
  still owns the real allocator with reuse ordered by `invpcid`.
- A null space is a no-op, and the refcount gate is checked before the sweep, both
  visible in the first instructions of the disassembly.

Verified: `make DESTROY_DEMO=1 BUILD=build/destroy iso` under QEMU. `status 0x0`,
`before 0x1ff19`, `after_created 0x1ff13`, `live_created 0x3`, `after_destroyed 0x1ff19`,
`live_destroyed 0x0`, `frames_back 0x1`, `shared_free 0x1ff17`, `shared_ref 0x1`,
`after_second 0x1ff19`, `live_after 0x0`, `direct_slot 0x1`, `kernel_slot 0x1`,
`null_free 0x1ff19`, `clean 0x1`.

## Notes on F-046

`vmm_new_space` builds a space out of two frames: one for the top level table, one for
the descriptor. The table is zeroed first and then exactly two entries are copied from
the kernel -- the direct map at slot 256 and the kernel window at slot 511. Everything
else, including the identity map of F-003, stays absent.

- The identity map is not inherited on purpose. A process that reached the low gibibyte
  through it would read the kernel image at its load address while the kernel window
  also maps it, which is the hole SMEP and SMAP exist to close. The demo asserts the
  user half of the new table is zero, entries 0 and 255 both.
- Two frames per space, measured: three spaces move `free_count` by six. A space that
  cost a subtree at birth would have lost the point of a shared kernel.
- The tag comes from a counter under a small spin lock, wrapping at `MAX_ASID`, and zero
  is never handed out: it is the kernel's own untagged space. F-048 replaces this with
  the counter plus reuse after a targeted `invpcid`; the postcondition here is only that
  a live space is born with a tag no other live space holds.
- The descriptor is allocated after the table, and if it fails the table goes straight
  back to the allocator. A table nobody will ever free is worse than a failed call.
- `_Static_assert` fixes the layout the sheet gives: 32 bytes, `root_phys` at 0, `asid`
  at 8, `refcount` at 12, `vma_list` at 16, `lock` at 24. The demo reads fields at those
  offsets, so a compiler that reorders them fails the build rather than the test.
- `CR3` is untouched: a space is created, not installed. That is F-054.

Verified: `make SPACE_DEMO=1 BUILD=build/space iso` under QEMU. `status 0x0`,
`root1 0x1000`, `asid1 0x1`, `ref1 0x1`, `asid_others 0x2 0x3`, `asid_distinct 0x1`,
`root_distinct 0x1`, `aligned 0x1`, `kernel_copy 0x1`, `direct_copy 0x1`,
`user_zero 0x1`, `frames 0x6`, `ref_one 0x1`.

## Notes on F-045

`vmm_init` adopts the tables that are already in `CR3` instead of building new ones.
It has no choice worth weighing: the code doing the adopting runs through those tables,
and a rebuild would first have to find a place to run from. So the unit reads the root,
checks the two windows that every later unit depends on, settles the cache policy of
the device pages, and only then turns on the protections.

- The direct map slot (PML4 index 256) and the kernel window slot (511, pointer table
  entry 510) must both be present, and the direct map must start at physical frame
  zero. A direct map offset by one frame passes every later translation test and
  corrupts memory quietly, so it is checked here rather than assumed.
- Both device pages known to be mapped, the local APIC at `0xFEE00000` and the I/O
  APIC at `0xFEC00000`, have `PCD` and `PWT` forced on their leaf entry. The check is
  made by walking back down from the root and reading the entry, not by trusting the
  count the unit just wrote.
- `CR0.WP` is set here, and set again in the boot path; the second write is not
  redundant, it is where the policy belongs from now on.
- `CR4.SMEP`, `SMAP` and `UMIP` are gated on CPUID leaf 7. The mask is published in
  `g_vmm.cpu_features`, so a caller can tell "the processor does not have it" from
  "enabling it failed" -- a machine without SMAP is not a failure of this kernel.
- The identity map built by F-003 is kept. Removing it means moving the image to a
  high virtual address with a low load address and a trampoline, which belongs to a
  later unit; nothing in this one depends on it either way, since every access goes
  through `VMM_DIRECT_BASE`.
- `GEO_E_NOMEM` is the only error, and it means "the tables in `CR3` are not a shape
  this kernel can run on". There is no recovery at that point, only a name for the
  boot sequence to stop with.

Verified: `make VMM_DEMO=1 BUILD=build/vmm iso` under QEMU, twice. Default processor
model: `status 0x0`, `pml4 0x126000`, `uc 0x2`, `cpu 0x0`, `cr0_wp 0x1`,
`cr4_smep 0x0`, `cr4_smap 0x0`, `smep_ok 0x1`, `smap_ok 0x1`, `direct_zero 0x1`,
`kernel_slot 0x1`, `lapic_uc 0x1`, `same_byte 0x1`, `direct_write 0x1`. With
`-cpu max`: `cpu 0x3`, `cr4_smep 0x1`, `cr4_smap 0x1`, all three `*_ok` at `0x1`.

## Notes on F-044

`pmm_reserve` takes a range away from the allocator and charges `free_count` exactly.
On this machine the count starts at 131098; three frames at 2 MiB cost three
(131095), the same range again costs nothing, an unaligned window at `0x300123` of
8 KiB costs three more (131092) because it touches frames `0x300`, `0x301` and `0x302`
and not the fourth, an empty range and a range based past 4 GiB cost nothing, and a
1 MiB range placed just below `last_usable` is clamped to the map: it takes the two
frames that remain below it, and the count stays below `frame_count` instead of
wrapping.

The end of the range is computed by subtraction from the map ceiling. Adding `base` and
`len` would wrap for a large length and reserve the frames just above `base`, which is
exactly the failure that leaves a device writing into allocator memory.

No lock is taken, deliberately: row F-044 of the reference table is context B, and a
reservation cannot race anything because it happens during boot, before a second CPU or
an interrupt can allocate.

## Notes on F-043

`pmm_free_frame` clears the bit, increments `free_count` and pulls the scan hint back
when the freed frame sits below it, all under the state lock. On this machine three
frames come out at `0x1000`, `0x2000` and `0x3000`; freeing the middle one clears its
bit and costs exactly one frame in the count (131096 to 131095), and the very next
allocation answers `0x2000` again. Returning all three restores the count to 131098 and
the lowest free frame to `0x1000`. Returning the same frame twice stops the machine
after printing the marker before the second call and never prints the one after it.

Four refusals, each an `assert` site in the disassembly: a null address, an address with
the low twelve bits set, an address past `frame_count`, and a frame whose bit says it is
already free. The first two are checked before the lock -- they are properties of the
argument -- and the last two inside it, where the bit cannot change between the test and
the clear.

The hint is pulled back rather than left where the allocation put it: a driver that
frees the frame it just took would otherwise move the hint forward once per free and
turn a take-and-free loop into a full scan per iteration.

## Notes on F-042

`pmm_alloc_contiguous` returns the first run of `count` free frames, starting at frame
1, marks all of them taken in the same critical section and returns the physical
address of the first. On this machine the four frame ring lands at `0x1000`, the five
hundred and twelve frame list at `0x161000` — the first free frame after the image grew
by this unit's demo — both are page aligned, they do not overlap, the first and last
frame of each is taken afterwards, and `free_count` falls by exactly 516. A request for
zero frames and a request for one million frames both answer `0` and leave the count
untouched.

The search is a lowest fit over the bitmap with one compare per whole free word: the
run advances by the lesser of the word's remaining room and the frames still needed, so
a two megabyte request steps over free words instead of testing their bits. There is no
free list of runs on purpose — a run list has to be kept in step with the bitmap at
every allocation and every free, and a desynchronised run list hands a device a range
that is not free. Lowest fit is also what makes the answer reproducible: same map, same
sequence of requests, same addresses, every boot.

`find_run` is a `static` helper and is inlined into the caller, so the tests assert on
`pmm_alloc_contiguous` only: the zero request returns before the lock, the oversized
request is refused by one compare against the free count, and the free words are
stepped over whole.

## Notes on F-041

`pmm_alloc_frame` finds the lowest free frame with one bit scan on the inverted word,
marks it taken and decrements `free_count`, all under the state lock. On this machine
the first answer is `0x1000` — frame 1, which is the first free frame F-040 left — the
next two are `0x2000` and `0x3000`, and draining the bitmap returns 131033 frames,
exactly the free count before the drain minus the three taken. The last frame handed
out is `0x1ffde000`, one page below `last_usable`, and the machine then answers `0`
twice, without a fault.

The scan is `bsf` on the inverted word; the compiler emits it as `tzcnt` (BMI1), whose
`F3` prefix is ignored by a CPU without BMI1, leaving exactly `bsf` — and the operand
is never zero, because a full word is skipped by the compare before it.

A word cursor (`g_scan_word`, private to `pmm.c`) starts the search where the last
allocation stopped. Without it every call would begin at word zero over words already
full, which makes filling the machine quadratic; with it the drain above is a walk over
the bitmap, not over its square. The cursor is a hint: wrong only costs a scan.

## Notes on F-040

`pmm_init` builds the frame bitmap from the memory map in the only order that fails
closed: every frame taken, then the `type 1` ranges released. On this machine the map
describes 131039 frames of 512 MiB, 130844 of them free after the image, the block that
describes memory, frame zero and the memory hole under 1 MiB are reserved. `free_count`
is checked against a recount of every bit of the bitmap, and four frames are looked up
by number: frame zero, the first and last frame of the image, and the frame holding the
information block.

This unit also found and fixed a defect that had been in the boot path since F-003:
GRUB2 places the information block inside this image's own `.bss`, so the page tables
overwrote it before any kernel code could read it — and `build_page_tables` uses `EDI`
as its cursor, which is exactly the register `kernel_entry` takes its argument in, so
the pointer arriving in the kernel was `boot_pd_kernel`. `_start` now copies the block
to `0x70000` before anything writes, and restores `EDI` from that copy after the tables
are built. The demo confirms the kernel reads `info 0x70000` and that this frame is
reserved.

## Notes on F-039

`log_push` appends a message byte by byte, indexed by the head masked to 64 KiB, and
publishes the head once after the bytes so a reader can only see what is already there.
Two lines come back in order (head 25, same as the return value); one full ring of 65536
bytes overwrites everything older, keeps the head counting to 65541, and the dump is
then exactly 65536 bytes of the newest data. This is the first test of
`serial_panic_dump` with a non-empty ring.

## Notes on F-038

`panic` masks interrupts, prints the message (or `(none)`), the caller address, `rsp`
and `cr3`, dumps the trace ring and parks the CPU in a `hlt` loop, declared `noreturn`
on both the header and the definition. The demo puts a line behind the call that only a
returning panic could print: it never appears, and QEMU keeps running until the timeout
kills it. `boot_stop` and `geos_assert_fail` stay as they were — every demo build
reaches the first, and routing it into the panic would print the banner everywhere.

## Notes on F-037

`acpi_madt_foreach` locates the MADT by signature in the root table, checks its
checksum, and walks entries from offset 44, keeping types 0, 1 and 2 and stepping over
the rest by their own lengths. Seven callbacks on this machine (1 local, 1 I/O, 5
overrides), against a control walk in assembly that counts 8 entries including one of
type 4. The first override is IRQ 0 to GSI 2.

## Notes on F-036

`acpi_parse_rsdp` validates the signature, the 1.0 checksum, and — only for
revision 2 and later — the length and the extended checksum, then resolves the root
table, choosing the XSDT when the revision allows it and its address is set. The
root table's own length and checksum are checked as well, so a valid pointer naming
an invalid table is refused. `acpi_find_rsdp` scans the two reserved windows. On this
machine: pointer `0xF59F0`, revision 0, root `0xFFE22BA`, 5 entries of 4 bytes. The
XSDT path is covered by a pointer the demo builds with both sums computed at run
time, and each sum is broken alone to prove it runs.

The accessors are what F-037 walks the root table with: root address, entry count,
entry width, revision.

## Notes on F-035

`ioapic_route` resolves the IRQ through the override table (identity plus the unit's
base when there is none), writes the entry masked, then the destination, then the
same low half unmasked. Verified end to end with a real external pin: the UART's
transmit-empty condition on IRQ 4 reaches vector `0x42` exactly once. An override
declared for IRQ 3 moves the route to entry 11 and leaves entry 3 masked.

## Notes on F-034

`ioapic_init` reads the id and the entry count from the unit (24 entries here) and
writes every redirection entry masked with a zero destination, so no pin can deliver
before F-035 gives it a route. The window at `0xFEC00000` is a new 4 KiB page in the
boot tables, cache off, next to the local unit's page.

## Notes on F-033

`lapic_send_ipi` writes the destination half before the half that sends, builds the
low half as `vector | assert` with fixed delivery and physical destination, and
returns only when the delivery status bit is clear. Verified with a self IPI: the
register reads back `0x4041`, the frame carries `0x41`, the handler runs once, and
the delivery took the normal path rather than a shortcut.

## Notes on F-032

`lapic_arm_deadline` writes `IA32_TSC_DEADLINE` and nothing else; zero is the
cancel. `read_tsc` exposes the counter. QEMU's TCG does not implement deadline
mode (the MSR reads back zero, no interrupt arrives) and this machine has no KVM,
so delivery is not verifiable here; the unit test covers the counter, the
non-disturbance of the timer entry and SVR, the absence of a fault, and the read
back value as a diagnostic.

## Notes on F-031

One write of zero to `0xB0`, and the interesting decisions are about *when*.

The dispatcher calls it, not the handler: after the handler returns and only for
vectors `0x20` and above, with `0xFF` excluded. Below `0x20` are the processor
exceptions, which never set an in service bit, and `0xFF` is the spurious vector,
defined to arrive without one -- acknowledging it would free a slot belonging to
another interrupt. The two conditions fold into a single compare in the generated
code (`v <= 0xde`), which the test accepts; the source keeps both halves written
out because that is where the reason lives.

After the handler and never before: the acknowledgement frees the in service slot,
so an EOI first would let the same vector be delivered again while the handler is
still running. For a device that interrupts until acknowledged, that is an
unbounded recursion.

Testing: this unit could only be tested with a real interrupt, so the demo arms the
local APIC timer in periodic mode -- the one source that exists before F-032 and
F-034 -- registers a handler for vector `0x40`, and waits for three deliveries. The
count is the proof: a unit that never acknowledges delivers one interrupt and then
blocks, because the vector stays in service forever.

The in service register is read twice, once inside the handler and once after the
return. Inside it holds bit 0 of the word for vectors 64..95, so the interrupt was
really being serviced; after the return it is zero, so the acknowledgement freed the
slot. Both numbers come from the device, not from a flag the kernel keeps.

Result: nine `[ PASS ]` for F-031, two hundred and twenty-two for the suite.
Global green, F-001 to F-031.
## Notes on F-030

The unit is four writes and one MSR, and the interesting part is the address space.

`0xFEE00000` is just under four gibibytes: outside the one gibibyte the boot tables
identity map, and outside the one gibibyte the direct map covered. So F-030 also
extends the boot tables -- direct map PDPT entry 3, a page directory entry 503, a
page table entry 0 -- mapping exactly one 4 KiB page, not the 2 MiB frame around it,
and mapping it with PCD and PWT set. Two claims, both checked: only the register
page is exposed, and the page is not cacheable. A cacheable mapping of a device
register is a register whose writes can sit in a line and never arrive.

The three indices are arithmetic, not constants chosen by hand, and getting them
wrong is how this unit failed the first time: `503` was written as `511` and the
first write to TPR raised a page fault at `0xFFFF8000FEE00080`. The demo image had
no IDT loaded at that point, so the fault became a triple fault and the serial port
stayed silent -- a useful reminder that a demo that cannot report a fault reports
nothing at all. The demo now brings up the CPU block, the GDT, the TSS and the gates
before it touches the unit, exactly in the order the boot path uses, so any fault
lands in the F-029 dump.

The base is read from `IA32_APIC_BASE`, not written as a constant. `lapic_base`
returns what the MSR said, and the accessors take it from there. A machine that moved
the window would then fault on the first access instead of quietly driving a page
that is not the APIC.

Order inside `lapic_init`: TPR and the six LVT entries first, SVR last. SVR bit 8 is
what makes the unit deliver anything, so every entry that could deliver a vector is
masked before the unit can deliver one. The six LVT entries are masked with vector
zero, which is why the whole constant is written rather than ORed -- an unmasked
thermal entry delivers interrupt 0, a divide error, the first time it fires.

Testing: the demo switches the unit off before calling the init, so the 0x1ff that
is read back afterwards is the init's doing and not the firmware's. Then TPR, the six
LVT entries, the version register (proof that the window is the device and not empty
memory), the MSR, `lapic_base`, and a second `lapic_init` that must leave the same
state. The mapping itself is read back from physical memory through the monitor: the
PDPT entry points at the new directory, that directory's entry 503 at the page table,
and the leaf at `0xFEE00000` with both cache bits.

Result: fourteen `[ PASS ]` for F-030, two hundred and thirteen for the suite.
Global green, F-001 to F-030.
## Notes on F-029

`isr_panic` prints the frame, not the live registers. `SAVE_ALL` has already copied
them and the frame is what the faulting code left behind; reading `rax` here would
print the handler's own value and the dump would be a lie that looks like evidence.

The output is one field per line, `name 0xhex`, twenty-four lines, plus a banner.
One field per line because this text travels down a serial cable to a terminal of
unknown width: a line that wraps in the middle of a value is a value a human reads
wrong at the worst moment.

`CR2` is printed only when the vector is 14. The register holds the address of the
last page fault and nothing clears it, so for any other vector it is stale -- and a
stale number printed under the heading `cr2` would be taken as the cause. A second
image raises an unclaimed software interrupt and the test asserts the absence of
that line as well as the presence of the banner.

`read_cr2` is new in `boot/asm/cpu.asm`, next to the `cr3` accessors: three
instructions, `mov rax, cr2; ret`. Reading it in the panic path is cheaper and more
reliable than decoding the faulting instruction to recover the address.

Nothing in the panic allocates, locks, formats or calls anything that could fault
again. `serial_write` polls `LSR` and is safe from an interrupt handler, so the dump
cannot be lost to a vector that will never be acknowledged.

Two obligations of the sheet are deferred, not dropped. The log ring is F-039
(`log_push`), so `serial_panic_dump` writes a ring that is still empty; the call is
made now so that the day the ring fills, the panic already flushes it. Stopping the
other CPUs needs `lapic_send_ipi` (F-033) and the window of F-030, so the panic stops
the CPU it runs on -- which, on the single CPU this kernel boots, is all of them.

The dispatcher's unclaimed branch now calls `isr_panic` instead of parking, so the
line `GEOS: unclaimed vector 0xNN` is gone and the trace of an unclaimed vector is
the panic banner. `unit_f028` was updated for that, and its comment says why.

Testing: a real page fault. The demo reads `0x0000100000000000` -- canonical, and
outside the one gibibyte the boot tables identity map -- with no handler registered
for vector 14. The dump must show `vector 0xe`, `error 0x0` (not present, read,
supervisor), `cr2 0x100000000000`, `rax 0x100000000000`, the eighteen `r`-named
lines plus `cs` and `ss`, and the witness after the faulting load must still be zero.

Result: fourteen `[ PASS ]` for F-029, one hundred and ninety-nine for the suite.
Global green, F-001 to F-029.
## Notes on F-028

`isr_common` is now the real path: `SAVE_ALL`, `mov rdi, rsp`, `call isr_dispatch`,
`RESTORE_ALL`, `add rsp, 16`, `iretq`. The order of the pushes is the order of
`interrupt_frame_t` read backwards, because the stack grows down and the structure
puts `r15` at offset 0.

The `add rsp, 16` pops the vector and the error code the stub pushed. It is part of
the frame's shape, not a detail: the CPU pushed five words on the transition and the
stub pushed two, so the seven must be accounted for in exactly that order before
`iretq` sees `rip`.

The existing counters moved from `isr_stubs.asm` into `isr_dispatch.c`. Two owners
of `g_isr_count` is a link error, which is how this was caught; one definition, in
the file that increments it, is where they belong now that C owns the frame.

The unclaimed branch traces and parks instead of returning. It cannot do the EOI the
sheet asks for yet: `lapic_eoi` is F-031 and the window is not mapped before F-030.
Parking is the honest interim -- a resume would either loop on the same vector or
leave a controller waiting, and both hide the fault.

Also for later: the demo handlers return with `ret`, not `iretq`, because they are
ordinary C-ABI functions called from `isr_dispatch`; only `isr_common` builds and
tears down the frame.

Testing: a software interrupt and a real #GP. The first proves the frame is written
and read back -- the handler overwrites the saved `rax` and the interrupted code
continues with the overwritten value. The second proves the error-code variant of
the stub: `mov ds, 0x99` pushes `0x98` before our code runs, and the handler rewrites
`frame->rip` to resume past the fault. The unclaimed vector is checked by witness,
by the recorded number, and by the bytes on the serial port.

Result: seventeen `[ PASS ]` for F-028, one hundred and eighty-five for the suite.
Global green, F-001 to F-028.
## Notes on F-027

`isr_register` takes no lock and masks nothing. The table is written while a driver
initialises, before its vector is unmasked, so the slot is written once and read by
the dispatcher afterwards; a lock here would be taken on a path an interrupt can
itself interrupt.

The null-handler check comes before the busy check on purpose: null is a caller bug
whatever the vector's state, and answering BUSY for it would misdirect the caller.
It also protects the invariant the whole design rests on -- a non-null slot means
claimed, a null slot means free -- which is what makes `GEO_E_BUSY` mean anything.

`interrupt_frame_t` is declared here because the handler signature names it. It is
not filled by anything yet: F-028 writes `SAVE_ALL` to produce exactly this layout,
and the static assertions on 176 bytes and the `vector`, `error_code`, `ss` offsets
are the contract between that assembly and this header.

Testing: the demo claims two vectors, is refused a third time on one of them and
twice for a null handler, then walks all 256 slots and counts the claimed ones. The
count is the point: the return codes cannot see a table that was written at the
wrong index.

Both demo bugs were arithmetic on addresses, not on the registry: `mov` where `lea`
was meant (loading slot 0 instead of the table's address, so the loop compared a low
address with a high one and never ended), and `cmp rbx, 0` where `cmp qword [rbx], 0`
was meant (counting every slot). The first showed up as a demo that never wrote its
markers, the second as a count of 256.

Result: ten `[ PASS ]` for F-027, one hundred and sixty-eight for the suite.
Global green, F-001 to F-027.
## Notes on F-026

`idt_set_gate` is the only writer of a gate. `idt_init` fills the table by calling
it 256 times, and anything that claims a vector later calls the same function, so
the layout of section 3.4 lives in one place.

The DPL rule is the contract, and it is the reason the function is not a plain
store: PC-06 fixes hardware vectors at DPL 0, and a DPL 3 gate is an `int n` away
from Ring 3. The two further checks, the IST range and the null target, are not in
the sheet but each stands where a silent failure would otherwise be: a masked IST
index sends a handler to a stack nobody filled, and a gate aimed at zero faults
inside the fault handler.

At -O2 the writer is inlined into the `idt_init` loop, so a test that looked for a
`call idt_set_gate` would have been asserting an optimiser decision rather than the
code. The test reads the gate the boot pass builds instead, and the same reader
handles the demo's own gate.

Both aliases of a symbol turn up in these reads -- the physical address in the stub
table, the kernel-window address from a RIP-relative `lea` -- so the test reduces
both to the low form before comparing. That is the same image seen twice, not a
difference in behaviour.

Testing: a handler installed at run time is entered once and returns through
`iretq`, and the interrupted code continues; gates 0x40 and 0x43 keep their stubs;
`ist = 2` is stored and read back without being fired; a DPL 3 request parks the
machine inside the assertion.

Result: twelve `[ PASS ]` for F-026, one hundred and fifty-eight for the suite.
Global green, F-001 to F-026.
## Notes on F-025

`idt_init` runs after the GDT and the TSS: the gates name selector `0x08` and the
IST slots by index, both of which must already be what the CPU is using.
`load_idt` is the F-007 assembly routine and was already in the tree, waiting for
the table to be filled.

The stubs are generated, not written out: `%rep 256` with a macro that picks the
with-error-code variant for the ten vectors the CPU pushes a code for. Getting this
wrong is silent -- a dummy pushed on top of a real code shifts every field the
handler later reads -- so the split is made where the vector number is known, at
assembly time.

`isr_common` stops the machine on purpose. It records `g_isr_last_vector` and
increments `g_isr_count` so a test can see which vector arrived and how many times,
then `cli; hlt`. F-028 rewrites this entry with `SAVE_ALL` and the frame of section
2.1, and will decide then whether the two counters stay.

Testing: five gates are read back out of memory and reassembled field by field,
`sidt` is compared with the symbols, and one interrupt is actually taken on vector
`0x30`. The first run failed on the reassembly in the demo, not on the gate: it
used the GDT ordering, where the middle base is at byte 2, while a gate puts its
middle offset at byte 6.

Result: sixteen `[ PASS ]` for F-025, one hundred and forty-six for the suite.
Global green, F-001 to F-025.
## Notes on F-024

`tss_set_ist` takes no `cpu_id`: it works on the segment that `tss_init` recorded
in the per-CPU block, so it must not be called before that.

Index 0 is not IST1. Zero in a gate's IST field means "no stack switch", the array
starts at IST1, and slot 0 would be `rsp0`'s neighbour -- hence `GEOS_ASSERT`, per
the sheet, rather than a silent return.

`GEOS_ASSERT` and `geos_assert_fail` arrive with this unit: file and line in two
globals, then `cli; hlt`. F-038 replaces the body with panic and keeps the globals.

Result: thirteen `[ PASS ]` for F-024, one hundred and thirty for the suite.
Global green, F-001 to F-024.
## Notes on F-023

`tss_set_rsp0` is a single store, `tss64[cpu].rsp0 = value`, and that is all it
should ever be: the field is read by iretq, not by the kernel.

The store is unaligned by construction (offset 4) and still atomic in practice:
16-byte aligned segments put the eight bytes inside the first half of a cache
line, so no store can be split there.

Out of range, nothing is written. A write past the array would corrupt whatever
follows it, which is a worse outcome than a stack that was never updated.

The test checks the displacement against `tss64` rather than against `0x4`,
because `-mcmodel=kernel` folds the base into the displacement.

Result: ten `[ PASS ]` for F-023, one hundred and seventeen for the suite. Global
green, F-001 to F-023.
## Notes on F-022

The TSS is now C storage, `tss64[MAX_CPUS]`, one segment per CPU, and the
assembly keeps only an `extern` for the boot path.

`iopb_offset` is initialised in the image, not in `tss_init`. A zeroed TSS claims
an I/O bitmap at offset 0 -- the bitmap would be the TSS itself, every port
granted to Ring 3. The boot path loads the task register before C runs, so the
offset cannot wait for `tss_init`; the initialiser sets it and `tss_init` restates
it after clearing.

The descriptor is written field by field through `tss_descriptor_t`: 0x89 while
`ltr` runs, 0x8b after the processor marks it busy. The test accepts both.

`unit_f008` was reading the value from the assembly segment; it now reads the same
value from the image, so both units are correct without either one deferring.

Result: twelve `[ PASS ]` for F-022, one hundred and seven for the suite. Global
green, F-001 to F-022.

## Notes on F-021

`gdt_init` rewrites the same `gdt64` the boot path built (seven entries, limit
0x37) and reloads through `load_gdt`, so the kernel keeps one table and one
reload sequence.

Data descriptors now carry granularity 0 as ET-02 says, where the assembly had
G=1. Ignored in 64-bit mode, but the sheet wins.

`load_gdt` no longer reloads FS and GS. Loading those selectors in 64-bit mode
zeroes the hidden base, which silently destroyed the per-CPU block of F-019 --
found by the demo, not by reading. The test greps the disassembly of `load_gdt`
for `%gs` as a regression guard.

The TSS descriptor is left to `tss_init` (F-022), as the sheet assigns it.

Result: fifteen `[ PASS ]` for F-021, ninety-five for the suite. Global green,
F-001 to F-021.
## Notes on F-020

`cpu_current` is one load: `mov %gs:0x10, %rax`. The block address is at offset
16, so GS plus that offset is the answer, and no stored pointer is chased.

It reads GS rather than the `g_cpu_locals` symbol because the symbol is the base
of the array, correct for CPU 0 only.

Testing found a real property of the image: `lea %rip` and absolute symbol
references reach the same block through two different aliases, the kernel window
and the identity map. The demo now compares against the alias C uses and checks
that the other one reads the same `self_ptr`.

Result: seven `[ PASS ]` for F-020, eighty for the suite. Global green,
F-001 to F-020.
## Notes on F-019

`abi/types.h` is new: `phys_addr_t`, `virt_addr_t`, `asid_t`, `cpu_id_t`,
`pid_t`, `tid_t`. Fixed width, and the first types in the tree that say what an
integer means at a boundary rather than how wide it is.

`cpu_local_t` is ten fields in 64 bytes, one cache line, `aligned(64)`. `sizeof`
and eight `offsetof` assertions keep it in step with `boot/asm/cpu_offsets.inc`.

`lapic_id` is read from CPUID leaf 1, `EBX[31:24]`, because the LAPIC page is not
mapped until F-030. F-030 must confirm the two answers agree.

`msr_read` and `msr_write` are new assembly. Nothing before F-019 needed an MSR.

`MAX_CPUS` is 32, per §2 of the reference document, which also sizes TSS and
runqueues with it. The F-019 line in §5 says `cpu_local[0..63]`; 32 wins as the
value the rest of the document uses, and `g_cpu_locals` is 2048 bytes.

`cpu_local_init(0)` is called from `kernel_main` after `serial_init` and before
the eight steps: the CPU's identity is not a stage, it is what the stages run on.

Result: nine `[ PASS ]` for F-019, seventy-three for the suite. Global green,
F-001 to F-019.
## Notes on F-018

`void serial_panic_dump(void)`. Writes the last 64 KiB of trace straight to the
port, oldest byte first, and returns — the caller (`panic`, F-038) never comes
back.

The ring had to be introduced here, before its writer. A dump with nothing to
dump cannot be tested, and the storage is small enough to state once: 64 KiB of
bytes in `kernel_main.c`, and a `head` that counts every byte ever written and is
never reset. `log_push` (F-039) will be the only writer; this unit is the only
reader, and it reads once.

Byte ring, not record ring. A record ring would need the dump to parse, which is
the one thing that must not be able to fail on a dying kernel. Bytes go in, bytes
come out, and the reader sees the last few log lines in the order they were
written because the writers put their line ends in the ring themselves.

The shape is `(start + i) & (LOG_RING_SIZE - 1)` with `start = head - min(head,
SIZE)`. Two consequences worth stating: the size must be a power of two, which is
asserted in the header, and `head` may be any value at all, so the whole thing
works whether the ring has wrapped once or a thousand times.

Why `head` is read once. On one CPU nothing can move it during the dump. On many,
a CPU that is still alive may append while we print, and then the honest promise
is a snapshot of the window as it was when the dump began, not a mixture of two
windows. Reading it once also removes the only loop invariant that could change
under our feet.

`serial_put_byte` was extracted from `serial_write` for this. The dump cannot
build a 64 KiB temporary on the stack, and it cannot allocate; the byte helper is
the single place in the kernel that writes a port, which is what makes the trace
serialised by construction rather than by a lock.

Contract notes:

- The port is opened if it is not already, because a panic before the boot
  sequence reached `serial_init` still has its ring.
- Nothing is appended after the ring, not even a newline. A dump reports what the
  writers wrote; inventing a byte would break the byte-for-byte comparison that
  is the whole test.

Testing: two dumps in one boot. A twelve byte trace dumps as those twelve bytes,
which proves the short case reads from position zero and in order. Then 70000
bytes go through the buffer, so the first 4464 are gone, and the dump must be the
last 65536 bytes exactly. The content is a Knuth generator modulo 65537: the
modulus is prime and larger than the ring, so no shift of the window can
reproduce another shift, and a dump starting at the wrong byte cannot pass.

Result: four `[ PASS ]` for F-018, sixty-four for the suite. Global green,
F-001 to F-018.
## Notes on F-017

`void serial_write_hex(uint64_t)` and `void serial_write_dec(uint64_t)`. Digits
go into a buffer on the stack from the end backwards, then one `serial_write`
for the whole number.

One exit through `serial_write` is the point of the shape. It means exactly one
place in the kernel knows how to talk to the port, and it means a number can
never be printed half way when an interrupt handler formats another one: the
handler runs between two calls or not at all, and in neither case does the trace
line interleave with itself.

No padding. Hex is `0x` and the significant digits, so zero prints `0x0`; dec
prints the digits, so zero prints `0`. A dump is read next to a register in the
monitor and leading zeros cost attention without adding information. A caller
that wants columns writes the columns; `serial_write_hex_pad` is not invented
here for a use that does not exist yet.

Contract notes:

- Division by ten on a `uint64_t` becomes a multiply by a constant, so neither
  function pulls in a helper from a library the kernel does not have.
- The buffers are 19 and 21 bytes; both are the exact worst case, `0x` plus
  sixteen digits, and twenty digits, each plus the terminator. A smaller buffer
  would be a stack smash on `0xffffffffffffffff`.
- The cast to `unsigned` before indexing `digits` is what keeps gcc from
  complaining about a `uint64_t` subscript and is also correct on the top digit.

Testing: the capture. Ten decimal values and seven hexadecimal ones, each chosen
at a boundary a formatter loses — 9 to 10, 99 to 100, `0xffffffff` to
`0x100000000`, the 64-bit sign bit, the top of the unsigned range — and the
whole stream compared byte for byte with a `printf` of the expected text. Zero
has to be one digit rather than nothing, and nothing may be padded.

Two mistakes, both mine, both in the harness. The demo's macros emitted no
separator, so the capture read `dec:071099100...` and the comparison failed for a
reason that had nothing to do with the formatters. And the expected text was
collected with a command substitution, which strips trailing newlines, so a
capture that was *correct* failed on its last byte. Both are the same lesson:
when a byte comparison fails, look at the bytes before blaming the code
(`cat -A` settled it in one look).
## Notes on F-016

`void serial_write(const char *s)` — one byte at a time, waiting on `LSR.5`
before each. No lock, no buffering, no drop path.

The design statement is short: a trace line that is late is an annoyance, a
trace line that vanished is a bug you will spend an evening on. So there is no
"skip the byte if the transmitter is busy" branch anywhere — the only way out of
the loop is the transmitter becoming empty.

Why no lock. v1 has one CPU, so a writer cannot be preempted *by another writer*;
and the section it occupies is a single port write, which cannot be split by an
interrupt on that same CPU. That is precisely what makes the function legal in
the two contexts that matter — from `panic` (F-038) and from an interrupt
handler (F-025 onward). A lock there would be a deadlock waiting for the first
handler that logs while the interrupted code holds the same lock.

The unprogrammed case is handled by opening the port, not by writing to it. A
panic before the boot sequence reaches `serial_init` still has to be readable,
and `inb` on register 0 of a port nobody configured would spin until the machine
is reset — the worst possible way to report a failure.

Bytes go out exactly as given, including `\n`. The caller emits `\r\n`. A driver
that quietly rewrote newlines would make byte-for-byte comparison of a capture
impossible, which is the only test that really proves the bytes left the part.

Contract notes:

- `s == 0` returns. A trace call in a destructor-ish path is not worth a fault.
- `base` is read once per call, not once per byte; the port cannot move between
  bytes of one line.
- `char` is cast to `uint8_t`; on x86 `char` is signed and a bare cast would be
  implementation-defined for bytes above 0x7F.

Testing: two halves again, and the second half is the one that counts. The
disassembly of `serial_write` must contain the read of the status port, the test
of bit 5 and the write to the data port — a compiler that folded the spin away
would still pass a source-level reading. Then a `WRITE_DEMO=1` image writes
`"GEOS F-016 serial_write\r\n"` and then `""` before the boot path runs, with the
serial backend set to a file, and the captured file must be exactly those 26
bytes: `cmp` against a `printf` of the same literal. An empty string that wrote
one stray byte would fail that comparison, and so would a missing trailing
carriage return.

One new trap, small: the demo file needs `extern demo_write_run` in
`kernel_entry.asm` or NASM refuses the call, and it needs the
`.note.GNU-stack` section or the linker marks the stack executable. Both were
absent on the first build; the linker warning is the only hint for the second.
## Notes on F-015

`void serial_init(uint16_t base)` programs a 16550 as 115200 8N1 with the FIFO
on and interrupts off, and does nothing at all on a second call for the same
base. The order of the writes is the part that matters: interrupts off, DLAB on,
divisor, DLAB off with the frame format, FIFO, modem control. Leaving DLAB set
is the classic failure, and it is silent: every later write to the data register
lands in the divisor latch, so the trace disappears while the code looks fine.

Why the guard is not decoration: `kernel_main` opens the port before the boot
sequence, because a failure in step 0 has to be printable, and a driver may open
it again defensively later. Without the guard, the second call would clear the
FIFO and re-enter the transient DLAB window while the first trace line is being
written.

The port is opened *outside* the eight steps of F-014. The eight steps are the
boot stages; the trace channel is the instrument that reports on them, and an
instrument cannot be one of the things it measures.

`serial_port_t` is 32 bytes because the contract froze it at 32, while the
fields that exist in v1 come to sixteen. The tail is a documented reserved area
for the v2 per-port lock, kept inside the structure rather than left implicit so
that `sizeof` stays a checked constant.

Contract notes:

- `ier` is written twice on purpose: once before DLAB, so no pending interrupt
  survives a reconfiguration, once as `DLM` of the divisor.
- `MCR` sets OUT2 as well as DTR and RTS. Interrupts stay off through `IER`, so
  nothing is raised, but the interrupt line is wired up for the unit that will
  arm it.
- `SCR` is untouched. It holds no meaning until someone defines one.
- The writer (F-016) is not written yet; `serial.h` only declares the LSR bits
  it will poll.

Testing: two halves. The image itself must carry `serial_init` and a 32-byte
`g_serial`, and `kernel_main` must call `serial_init` before the walk. Then a
`SERIAL_DEMO=1` build opens the port twice in the assembly entry, the boot path
opens it a third time, and the monitor reads the part back: `LCR=0x03` proves
8N1 survived all three calls and that DLAB is clear, `MCR=0x0b` proves DTR, RTS
and OUT2, `IER=0x00` proves interrupts are off, `LSR` bit 5 proves the
transmitter is idle, and a byte written to THR with `MCR` in loopback mode must
come back on RBR — which says the port behind `0x3F8` is a working 16550 rather
than an address nobody answers.

Two traps worth recording. QEMU with `-serial none` removes the 16550 entirely:
reads answer `0xff` and every register assertion passes vacuously or fails for
the wrong reason, so the test boots with `-serial null`, which keeps the device
and discards only the backend. And `dash` refuses `0xffffffff8010dfe0` inside
arithmetic — a 64-bit hex literal is out of its range and the whole expansion
fails — so pointer checks in the test read the low byte instead.
## Notes on F-014

`kernel_main(mb2_info_t*)` walks a table of eight steps in the order of the boot
sequence of the reference document, propagates the status of each one, and stops
the CPU on the first failure with the step recorded. The order is the contract:
multiboot2 is relocated first because everything after it reads it, the
descriptor tables come before the first interrupt, the memory managers before
anything that allocates, ACPI before the LAPIC because the LAPIC base comes from
the MADT, and the syscall MSRs last because they are the gate to Ring 3.

A step whose unit does not exist yet is a null pointer, and the sequence stops
on it with `GEO_E_NOSYS`. That is the honest state of the tree rather than a
formality: the boot never continues silently past a step that was never written,
and the frontier is visible from outside. `kernel_boot_stopped_at`,
`kernel_boot_stopped_name` and `kernel_boot_stopped_status` publish it, which is
the only way a unit test can observe the sequence before the serial port exists
(F-015). Each unit that lands fills its slot and moves the index by one; the
unit test asserts the index and the name, so the frontier cannot drift unnoticed.

Recording before halting is deliberate: F-038 replaces this with the real
`panic()` (serial trace, log ring, NMI shootdown on SMP), and until then `hlt` in
a loop is all the kernel can do. The three globals survive that replacement, they
are the part the test depends on.

The table is marked `used` because of a code generation trap found by the test.
With every slot null, gcc proves the content of the table at compile time, folds
the walk into a single stop on step 0, and drops the eight name literals from
`.rodata`: the image was correct and the order of EF-01 had vanished from it.
Keeping the table emitted preserves the only artefact that can be checked
statically.

Contract notes:

- `mb2_info_t` stays opaque. Its layout belongs to F-040
  (`kernel/mm/include/multiboot2.h`); F-014 hands the pointer along, it never
  dereferences it.
- The eight steps are the eight named stages of the boot sequence, not the eight
  EF-01 clauses verbatim: `cli`/`cld`, the 8259 mask, paging, Long Mode and the
  first GDT are already behind us when C runs (F-001 to F-005), so they are not
  repeated. `gdt_tss_init` covers F-021 and F-022 because the TSS descriptor and
  `RSP0` are one indivisible state for the CPU.
- Nothing is loaded into an IDT yet (F-025), so the sequence is interrupt-free by
  construction; the steps after `idt_init` may not assume that any more.
- The call to `enter_ring3_iretq` is not one of the eight: it belongs to phase 3
  of the sequence diagram, after the engine ELF is loaded (F-073 and F-095).

Testing: `readelf -p .rodata` must show the eight names with strictly increasing
offsets, which is the order of EF-01 read off the emitted image; QEMU must show
`boot_steps[0]` with a null function pointer, the published index at 0, the
published status at `-10`, the published name identical to `boot_steps[0].name`,
and the string behind that pointer reading `mb2_relocate`; finally `HLT=1` with
`CS=0008`, so the CPU is parked in Ring 0 and the sequence did not fall through.
## Notes on F-013

`flush_tlb(uint16_t asid)` has two paths and they are not symmetrical. With
`CR4.PCIDE` set, CR3 carries a twelve-bit tag, so a single-context `INVPCID`
(type 1) invalidates one address space and leaves every other one intact, which
is the whole reason the tag exists. Without PCIDE there is nothing to name the
space with, and reloading CR3 becomes both the correct and the only answer.

- PCIDE is read from CR4 on every call, because `vmm_switch` (F-054) is allowed to
  turn it on later and a cached decision would be stale. One `bt` on a register is
  cheap enough for the hot path.
- The INVPCID capability bit (`CPUID.07H:EBX[10]`) costs two `CPUID` leaves, so it
  is resolved once and cached in a byte: 0 unknown, 1 supported, 2 absent. PCIDE
  without INVPCID is a real combination and must fall back to the CR3 reload.
- The descriptor INVPCID reads is 16 bytes, built on the stack. No global scratch:
  a shared one would need per-CPU storage the moment a second CPU exists.
- Both paths keep global entries. For the CR3 reload that is architectural, for
  INVPCID it follows from the type: 1 does not clear globals, 3 would.

The test is the interesting part. A flush is invisible through any API, so the demo
plants a translation in the TLB, rewrites the PDE underneath it, and reads the same
virtual address three times: before the rewrite, after the rewrite without a flush,
and after `flush_tlb`. The middle read must still return the old value, the last one
must return the new frame. A stale read followed by a correct one is the only
evidence that the flush is what moved the mapping and not the table write, which is
exactly the failure mode a broken flush produces in a real kernel: a page that
"did not change" for no visible reason.

The first run of that demo triple faulted, and the reason is worth keeping: the
shadow frame was `0x10100000`, which sets bit 20. On a 2 MiB PDE bits 12:20 are
part of the reserved field, not of the address, so the write to the PDE was accepted
and the very next access raised `#PF` with `e=0009` at CPL 0, RSVD set. The frame is
now `0x10200000`. Any 2 MiB mapping this project builds must be aligned to 2 MiB;
it is not a stylistic rule, it is the same field.
## Notes on F-012

`read_cr3` and `write_cr3` are deliberately dumb: `mov rax, cr3` and `mov cr3, rdi`,
no masking, no fixing up. Every rule about the content of the register belongs to
`kernel/arch/x86_64/include/cpu.h` (`CR3_ADDR_MASK` bits 51:12, `CR3_PCID_MASK`
bits 11:0, `CR3_PCD`, `CR3_PWT`) and to `vmm_switch` (F-054), which is the only
unit allowed to build a value. An accessor that silently masked would hide the
one mistake that matters: a non zero tag with `CR4.PCIDE` clear is a `#GP` at the
`mov` itself, and it must stay visible where it happens.

That is also why the test does not trust a round trip through the API alone. The
demo reads CR3, sets PCD through `write_cr3`, reads the value back, restores the
original, and the test compares the three stored words with the `CR3=` field of
`info registers`. A function that faked the value would agree with itself and
disagree with the monitor.

CR3 is `0x000000000010e000` in this image: the PML4 built by F-003, page aligned,
tag zero because PCIDE is not enabled yet. F-013 will have to detect the feature
before it can use the tag, and F-054 will enable it.

While F-012 was being verified the build machine had been reset again: `nasm`,
`qemu-system-x86_64` and `grub-file` were gone, `~/cross` was intact. Recovery was
the documented one, aliyun mirror plus an explicit proxy on `apt-get update`, then
reinstalling `nasm qemu-system-x86 grub-pc-bin grub-common xorriso mtools`. Worth
noting because it will happen again and the toolchain is the expensive part, not
the packages.
## Notes on F-011

`switch_to` is the mirror image of `syscall_entry_asm`: one writes a frame the CPU
can resume from, the other only has to preserve what a C function promises. So the
saved set is exactly the callee-saved registers plus RSP and RIP, 64 bytes, and
`context_t` carries assertions on the size and on the two last offsets.

- RSP is saved as it stands, pointing at the return address the `call` pushed, and
  RIP is that same word read from the stack. The two fields overlap by design: it
  costs one load on the save path and it is what makes a hand built context
  possible, since a builder only has to supply a stack top and an entry point.
- The restore writes the target RIP back at the target RSP before the `ret`. For a
  suspended thread that rewrites a word with its own value; for a fresh context it
  is what puts the entry point where `ret` will pop it from. No separate branch,
  no special case for the first activation.
- Order matters on the restore: the six registers first, then RIP into RAX, and
  RSP last. After RSP is loaded the old stack is gone, so every load that comes
  after it would have to be RIP relative to be safe.

Testing: the encoding check disassembles the function and counts the stores into
`prev` and the loads from `next` at `(%rdi)` and `(%rsi)`. The behavioural check
uses `SWITCH_DEMO=1`: two contexts are built by hand, the CPU goes to thread A,
A yields to B, B clobbers r14 and r15 on purpose and yields back to A. A then
finds its own r14 intact and its own r15 unchanged, which can only happen if the
save and the restore are symmetric, and writes `0x600D5117` as proof it is
running again on its own stack.

The first version of that harness failed, and the failure was worth keeping: the
stack tops had been placed at the end of each `resb`, and the marker words came
right after the last stack, so the write of the entry point landed on
`sw_mark_a1`. The markers now sit before the contexts and the stacks, and each
hand built context starts at `stack_top - 8`, the slot `switch_to` fills with RIP.
`thread_create` will have to do the same, and this is the reason.

## Notes on F-010

The gate is the only place where the two privilege levels meet, so its frame is
frozen by a static assertion: nine 64-bit fields, `number` from RAX first, then
`arg0..arg5` from RDI/RSI/RDX/R10/R8/R9, then the two registers SYSCALL saves
itself, RCX and R11. 72 bytes. The user RSP is deliberately not a field: it is
not a SYSCALL register, it is parked in `cpu_local.user_rsp_scratch` (offset 8)
before the stack is switched.

Three details decide whether the round trip survives:

- The nine pushes go out in reverse field order, so `number` lands at offset 0
  and the memory layout is the struct layout. Reading the frame from C costs
  nothing, no copy, no repacking.
- One word is reserved below the stack pointer before the frame is pushed. The
  kernel stack carries no ABI guarantee and `syscall_dispatch` is C, so the frame
  handed over must be 16-byte aligned; the out value lives in that word, right
  above the frame, and the epilogue drops 72 + 8 in a single `add`.
- SYSRET cannot return to Ring 0. Its CS is `STAR[63:48] + 16` and its SS is
  `+ 8`, so the classic `0xFFF8` trick yields SS = 0 and a `#GP`. The test
  therefore cannot call the gate from the kernel; it has to leave for CPL 3
  first, which is why `SYSCALL_DEMO=1` exists.

The demo harness opens exactly one 2 MiB frame, `0x10000000`, and sets U/S on the
PML4 entry, the PDPT entry and that single PDE. Only that frame becomes
reachable from Ring 3; the rest of the identity window stays supervisor only.
The CPL 3 stub, eleven bytes, is copied there at run time, issues a SYSCALL with
RAX = 0, and after the return writes `0x600DCAFE` at `0x10000F00`. The test reads
that word back with `xp`, plus `cpu_local.user_rsp_scratch` which must hold
`0x10080000`. The magic is the proof: it can only appear if SYSRET really
returned to CPL 3, at the RIP and with the RFLAGS the frame carried.

`syscall_dispatch` is a stub on purpose. It answers `GEO_E_NOSYS` and zeros the
out slot; the handler table, the bounds check and the per-number dispatch are
F-084, and `syscall_init` writing STAR/LSTAR/FMASK is F-082. The demo writes
those MSRs itself for now, in `boot/asm/demo_syscall.asm`, which is the only file
that knows the gate needs them.

## Notes on F-003

The three windows on the first gibibyte (identity, direct map at
`0xFFFF800000000000`, kernel at `0xFFFFFFFF80000000`) each own a page directory
instead of sharing one. The content is identical today, but the identity map is
meant to disappear after the jump to Long Mode while the two others stay, so
sharing would have to be undone later.

The tables are read with `xp` (physical dump) through the QEMU monitor, so the
test observes what the CPU would walk and not what the source claims.

Correction, found by F-004: the kernel window sits in entry 510 of its PDPT, not
entry 0. `0xFFFFFFFF80000000 >> 30` keeps 510, so pointing entry 0 at the
directory mapped `0xFFFFFF8000000000` instead, and the first instruction fetch
in the higher half triple faulted. The F-003 test had only checked the structure
of entry 0 and could not see it. It now dumps entry 510, and `info mem` after
F-004 lists the three ranges exactly where they belong:

```
0000000000000000-0000000040000000 -rw
ffff800000000000-ffff800040000000 -rw
ffffffff80000000-ffffffffc0000000 -rw
```

## Notes on F-004

`enable_long_mode` never returns: it sets PAE, loads `CR3`, sets `EFER.LME` and
`EFER.NXE`, sets `CR0.PG` and `CR0.WP`, loads the GDT, then makes a far jump
into a 64-bit code segment.

The far jump carries a 32-bit offset, so its target is the low address of
`long_mode_entry`, still reachable through the identity map. The move to the
higher half happens afterwards, in 64-bit code, where a register can hold the
whole address: stack pointer first, then `jmp` to the alias of `kernel_entry`.
Jumping straight to a `0xFFFFFFFF…` address from 32-bit code would zero the
upper half of `RIP` and land outside any mapping.

The image is still linked and loaded at 1 MiB, so symbol values remain physical
addresses and an alias is `symbol + 0xFFFFFFFF80000000`. The VMA/LMA split in
`boot/linker.ld` comes with the first unit that needs the kernel linked high,
before the identity map is dropped.

F-006 closes the boot path: the kernel stack comes from the image, `kernel_main`
runs in C and receives the multiboot2 block. `RSP` sits at `0xffffffff8010b000`,
the block read back from physical memory carries `total_size` 227 and a zero
`reserved`, and the machine is parked in the halt loop with `CS=0008` after the
call. `kernel_main` is a stub here: the orchestration of EF-01 is F-014.

Known architectural debt, stated so it is not lost: the image is still linked at
1 MiB with `VMA = LMA`, and the C code reaches its globals through the identity
map. Before the identity map is dropped, `boot/linker.ld` must split VMA (high)
from LMA (1 MiB) and a low trampoline must become the ELF entry point, because
GRUB jumps to `e_entry` in 32-bit mode with paging off.

F-007 loads the IDTR on `0xffffffff80107000` with limit `0x0fff`, the alias of
`idt64`, a page aligned 4 KiB reserve in `.bss`. The entries stay empty on
purpose: `idt_init` (F-025) installs the stubs, this unit proves the register is
set and the storage is exactly where the descriptor says.

F-008 loads the task register with `0028` on the alias of `tss64`, limit `0x67`
(104 bytes), and sets `iopb_offset` to the limit so Ring 3 inherits no I/O port.
The 16 byte descriptor is written into slots 5 and 6 of the GDT at boot, because
its base is a link time value NASM cannot shift. `tss_init` (F-022) will own the
per CPU version in C.

F-009 is verified by a dedicated build variant (`make RING3_DEMO=1 BUILD=build/demo
iso`): the machine reaches CPL 3 with `CS=0023` and `SS=001b`, then takes a page
fault on `0x400000` with error code `0x15`, present but not user accessible. No
`#GP` appears, which is what a wrong selector or DPL would have produced. Without
IDT stubs (F-025) that fault escalates to a triple fault, which is the expected
state and is what the test asserts.