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

## F-003 correction - kernel window index

- `boot/asm/paging.asm` - `boot_pdpt_kernel` is filled at entry 510, not entry 0.
  `0xFFFFFFFF80000000 >> 30 & 0x1ff` is 510: the window opens in the 510th
  gibibyte of the last PML4 slot. Entry 0 mapped `0xFFFFFF8000000000` instead,
  which no unit was reading yet, so F-003 stayed green while the mapping was
  wrong. F-004 failed on the first instruction fetch and exposed it.
- `tests/unit_test.sh` - `unit_f003` dumps entry 510 of the kernel PDPT. The
  previous check on entry 0 could not distinguish the two addresses, which is
  exactly why the defect went through.

## F-004 - `enable_long_mode`

- `boot/asm/paging.asm` - new unit, `enable_long_mode` and the 64-bit entry it
  jumps to. GDT in `.rodata` with a null, a ring 0 code and a ring 0 data
  descriptor. Sequence: `CR4.PAE`, `CR3` = PML4 physical, `EFER.LME | EFER.NXE`,
  `CR0.PG | CR0.WP`, `lgdt`, far jump to the 64-bit code selector.
- `boot/asm/paging.asm` - `long_mode_entry` reloads the data segments, takes the
  boot stack through its higher half alias, then jumps to the alias of
  `kernel_entry`, which halts for now. `_start` passes the multiboot2 block
  address in `EDI`, `kernel_entry` keeps it in `RDI`.
- `boot/asm/boot.asm` - `boot_stack_top` exported, `enable_long_mode` declared
  and called after `build_page_tables`.
- `tests/unit_test.sh` - `unit_f004`. Reads the register dump from the monitor:
  `CR0` paging and write protect, `CR4` PAE, `CS=0008`, and a 16-digit `RIP`
  starting with `ffffffff`. A 32-bit code segment cannot produce that `RIP`, so
  one assertion covers both the mode and the higher half. The `-d int,cpu_reset`
  log is checked for a triple fault.

Contract notes:

- The far jump made in 32-bit mode carries a 32-bit offset, so it targets the low
  address of `long_mode_entry`, still reachable through the identity map. The
  move to the higher half happens in 64-bit code, where a register holds the full
  address. A direct far jump to `0xFFFFFFFF80101158` from 32-bit code would have
  loaded `RIP` as `0x0000000080101158` and faulted.
- `EFER.NXE` is set now so the tables can carry a no execute bit later; every
  entry still has it clear, so nothing is non executable yet.
- The identity map is still alive. Dropping it, and linking the image high with a
  VMA/LMA split, belong to a later unit.

## F-005 - `load_gdt`

- `boot/asm/gdt_selectors.inc` - new file, the only place the selectors exist:
  `KERNEL_CS` 0x08, `KERNEL_DS` 0x10, `USER_DS` 0x18, `USER_CS` 0x20, `TSS_SEL`
  0x28, `RPL_USER` 3. `USER_DS` stays before `USER_CS`, sysret and iretq depend
  on that order.
- `boot/asm/mem.inc` - new file, `KERNEL_VIRT_BASE`, the base of the kernel
  window, shared by `paging.asm` and `gdt.asm` instead of being repeated.
- `boot/asm/gdt.asm` - new unit. The table itself in `.rodata`, five descriptors:
  null, kernel code (access 0x9a, granularity 0x20, L=1), kernel data (0x92),
  user data (0xf2), user code (0xfa, L=1). Indices 5 and 6 stay empty until F-008.
  Two pointers: a 6 byte one for the 32-bit `lgdt` of `enable_long_mode`, a 10
  byte `gdtr_t` one whose base is the higher half alias, used from 64-bit code.
  `load_gdt(gdtr_t*)` takes `RDI`, does `lgdt`, reloads `CS` with `retfq` and the
  four data segments with explicit moves.
- `boot/asm/paging.asm` - the bootstrap descriptor table moves to `gdt.asm` and
  is now shared, `lgdt [boot_gdt_pointer32]` and `jmp KERNEL_CS:…` replace the
  local copies. `kernel_entry` calls `load_gdt` with the higher half descriptor
  before halting, keeping the multiboot2 block address in `RBX` across the call.
- `tests/unit_test.sh` - `unit_f005`. Reads descriptors 1 and 4 back from
  physical memory, checks `GDTR` base is in the higher half with limit `0x27`,
  and checks `CS`/`DS`/`ES`/`SS` after the reload.

Contract notes:

- `load_gdt` touches only `RAX` and the segment registers, so the caller keeps
  its argument registers. The far return is what revalidates the descriptor just
  loaded: a malformed table faults at the reload, not later on a random access.
- Reloading through the higher half alias, and not the physical address, is the
  observable difference from the bootstrap load, and the test asserts exactly
  that.
- The GDT lives in `.rodata`, which now has content: the read only segment is no
  longer a zero sized placeholder.
- One test bug, in the test only: the selector was extracted by splitting on
  "=", which also matched the `DPL=0` token at the end of the same line and
  returned `0` for every register. The second field is now read directly.

## F-006 - kernel_entry_asm

Scope: the last assembly step of the boot path. `kernel_entry` leaves the boot
loader stack, installs the kernel stack, calls `kernel_main` with the multiboot2
block and never comes back with a valid continuation.

- `boot/asm/kernel_entry.asm` - new. `kernel_entry` keeps the block address in
  `RBX`, sets `RSP` to `kernel_stack_top + KERNEL_VIRT_BASE` and aligns it to 16,
  clears `RBP`, reloads the descriptor table through `load_gdt` with its higher
  half descriptor, restores `RDI` and calls `kernel_main`. If the call returns,
  the path lands in a `cli` / `hlt` loop: the final version never returns.
  `kernel_stack_bottom` / `kernel_stack_top` bracket a 16 KiB stack in `.bss`.
- `boot/asm/paging.asm` - `kernel_entry` moved out, `long_mode_entry` now jumps to
  the external symbol. F-003 and F-004 own nothing that happens after the jump.
- `abi/status.h` - new. `geos_status_t` as `int32_t` plus the status table of
  section 3.2, written once so nothing redefines a code locally.
- `kernel/include/kernel/kernel_main.h` - new. `mb2_info_t` is opaque here, the
  layout is owned by `kernel/mm/include/multiboot2.h` and arrives with the PMM.
  `kernel_boot_info` exposes the block handed over by GRUB.
- `kernel/kernel_main.c` - new, first C unit of the tree. F-006 scope only: store
  the block, return `GEO_OK`. The eight steps of EF-01 are F-014 and are absent
  on purpose.
- `Makefile` - `-Wa,--noexecstack` on the C and C++ flags. The C objects had no
  `.note.GNU-stack`, so `ld` warned that it would assume an executable stack:
  against EP-11 that assumption is not acceptable even when the linker is right
  by accident.
- `tests/unit_test.sh` - `unit_f006`. Three checks: `RSP` at the top of the
  kernel stack with the `ffffffff` prefix of the higher half; `kernel_boot_info`
  non zero and the block behind it starting with a plausible `total_size` and a
  zero reserved word; `HLT=1` with `CS=0008`, so the call returned to the entry
  and the machine is parked, not lost.

Contract notes:

- The stack is taken from the image and not from the boot loader: the address is
  the symbol plus the kernel window base, so `RSP` is canonical before the first
  `push`. GRUB leaves its own stack low, and the first C frame would otherwise
  live in memory the PMM will hand out at F-040.
- `RDI` is preserved across `load_gdt` by keeping it in `RBX`; `load_gdt` takes
  its argument in `RDI`, so the block address cannot simply stay there.
- Reading the block back from physical memory, instead of comparing the pointer
  with itself, is what proves the handover: `total_size` 227 and `reserved` 0
  come from GRUB, not from a constant in the image.
- The image is still linked at 1 MiB with `VMA = LMA`, so `-mcmodel=kernel` code
  reaches its globals through the identity map. This works because the identity
  map is still on; before it is dropped, `boot/linker.ld` needs the high VMA /
  1 MiB LMA split and a low trampoline as the ELF entry point.
- One test bug, in the test only: `RSP` was read from the `RIP=` line, which does
  not carry it, so the value came out as `RIP=ffffffff801010a7`. The register
  line holding `RSP=` is now the one matched.

## F-007 - load_idt

Scope: get the interrupt descriptor register out of its reset state and make the
table it points at observable. No entry is installed here: the 256 stubs are
F-025, and an entry pointing nowhere would just replace one fault with another.

- `boot/asm/isr_stubs.asm` - new. `load_idt` is `lidt [rdi]` and `ret`, nothing
  else in System V. `idt64` reserves 256 entries of 16 bytes in `.bss`, page
  aligned; `boot_idt_descriptor` is the 10 byte `idtr_t` of the sheet, limit
  computed from the two labels, base the higher half alias.
- `boot/asm/kernel_entry.asm` - `load_idt` is called right after `load_gdt`, so
  every later instruction runs with a valid IDTR instead of limit 0.
- `tests/unit_test.sh` - `unit_f007`. `idt64` present and page aligned, `IDTR`
  base in the higher half on the alias of that symbol with limit `0x0fff`, and
  entry 0 still zero.

Contract notes:

- Loading an empty table weakens nothing: with limit 0 any exception is already a
  triple fault, and 256 entries at present=0 give exactly the same. What changes
  is that the register now holds a known base, so F-025 only writes entries and
  re-issues `lidt`.
- The limit comes from the two labels and not from a hardcoded `0x0fff`: if the
  entry count ever moves, the descriptor follows, and the test then fails on the
  limit instead of hiding the drift.
- `idt64` lands at `0x107000`, which pushes the kernel stack to `0x10c000`. Both
  stay inside the 1 GiB huge page mapped by the boot tables.

## F-008 - load_tr

Scope: put the task register on a real TSS so RSP0 and the IST slots exist before
any Ring 3 transition, and give the CPU a TSS whose I/O bitmap refuses every port.

- `boot/asm/gdt.asm` - `load_tr` is `mov ax, TSS_SEL; ltr ax; ret`. New `tss64`,
  104 bytes in `.data`, zeroed except `iopb_offset = 104`. The GDT itself moves
  from `.rodata` to `.data`: F-008 writes the TSS descriptor at boot and F-021
  rebuilds the table in C, and with `CR0.WP` set a read only page faults on that
  first store. Slots 5 and 6 stay sixteen zero bytes in the file.
- `boot/asm/kernel_entry.asm` - builds the 16 byte descriptor of slots 5 and 6 in
  place (limit `0x67`, access `0x89`, granularity `0`, base the alias of `tss64`,
  four base fields written byte by byte), then calls `load_tr`.
- `tests/unit_test.sh` - `unit_f008`. `TR=0028`, base on the alias of `tss64`,
  limit `0x67`, and `iopb_offset` equal to the limit. `unit_f005` now expects GDT
  limit `0x37` instead of `0x27`: seven slots, since the TSS descriptor occupies
  two of them.

Contract notes:

- NASM cannot shift or mask a relocatable symbol, so the descriptor cannot be
  emitted statically with a symbolic base: `&` and `>>` on a symbol are rejected
  at assembly time. The base is therefore written at runtime, which is also what
  F-022 does per CPU in C.
- `iopb_offset = 104` is not cosmetic. A zeroed TSS leaves that field at 0, the
  bitmap then starts at offset 0 inside the structure, and a 104 byte limit makes
  every bit of it readable and zero: Ring 3 would be granted every I/O port. With
  the offset at the limit the CPU treats the bitmap as absent and refuses all of
  them. The field is set here rather than in F-022 because F-022 is a different
  milestone and the gap would otherwise be invisible.
- Moving the GDT to `.data` costs nothing at boot: the segment is R+W, already
  loaded, and the descriptors themselves are unchanged. `.rodata` keeps content
  through the two pointer structures, so the read only segment is still real.
- `ltr` validates the descriptor and the privilege level, so a wrong selector
  faults at `kernel_entry` and not on the first `iretq` into Ring 3.
- One test bug, in the test only: the tail of the TSS was read as two qwords and
  the last field of the dump line was taken, which is the second qword, always
  zero. The first field is read now, and since the dump prints most significant
  byte first the bitmap offset sits in the leading four hex digits.

## F-009 - enter_ring3_iretq

Scope: the only legal way down to Ring 3. `iretq` is the sole instruction that
lowers the privilege level and reloads `CS` at once, so every later entry to user
space ends here.

- `boot/asm/transition.asm` - new. Pushes the frame in the order `iretq` pops it:
  `SS = USER_DS | RPL_USER`, `RSP`, `RFLAGS = 0x202`, `CS = USER_CS | RPL_USER`,
  `RIP`; then `swapgs` and `iretq`. Never returns.
- `boot/asm/kernel_entry.asm` - the demo call lives behind `%ifdef RING3_DEMO`.
  The transition does not return, so exercising it in the default image would make
  every earlier unit's test unreachable.
- `Makefile` - `RING3_DEMO=1` adds `-DRING3_DEMO` to the assembler flags, and the
  `iso` rule now forwards the build directory to the script.
- `tools/build_iso.sh` - `BUILD` becomes an environment override, so a variant can
  be staged in `build/demo` without touching the default `build/geos.iso`.
- `tests/unit_test.sh` - `unit_f009`. Two checks: the disassembled frame is the
  five `push` of the sheet with RPL 3 on both selectors and `swapgs` right before
  `iretq`; and a demo image booted with `-d int` produces `v=0e ... cpl=3` with no
  `v=0d`.

Contract notes:

- The measured fault is the proof, and it is a strong one: the log reads
  `v=0e e=0015 cpl=3 IP=0023:0000000000400000 SP=001b:00007ffffffffff0`. `e=0015`
  is present, user mode, instruction fetch. `CS=0023` and `SS=001b` are the Ring 3
  selectors with RPL 3, so the CPU validated them; a wrong selector or DPL would
  have produced `v=0d` at CPL 0 instead. The fetch then faults on `0x400000`,
  which is mapped in the identity window but not user accessible, so the fault is
  an authorisation failure and not a missing page.
- That #PF escalates: entry 14 of the IDT is still zero, so it becomes a `#DF`
  (`v=08` at cpl=3) and then a triple fault. This is the expected state until
  F-025 installs the stubs; the test deliberately asserts the fault and not a
  return, because there is nothing to return to yet.
- `swapgs` is executed with both GS bases still zero, so it is a no-op today. It is
  placed before the `iretq` so the convention lives in one file: Ring 3 must never
  inherit the kernel GS base, and F-019 gives that base a meaning.
- The demo build is a separate tree on purpose. A test variant that replaced the
  default image would leave F-001 to F-008 asserting against a kernel that never
  reaches `kernel_main`.
## F-010 - syscall_entry_asm

Files: `boot/asm/transition.asm`, `boot/asm/cpu_offsets.inc`,
`boot/asm/demo_syscall.asm`, `kernel/arch/x86_64/syscall/syscall_gateway.c`,
`kernel/arch/x86_64/syscall/include/syscall_gateway.h`, `boot/asm/kernel_entry.asm`,
`Makefile`, `tests/unit_test.sh`.

What it does: LSTAR entry. `swapgs` first, because cpu_local is only reachable
through the kernel GS base and the CPU has just come in on the user one. The user
RSP is written to `[gs:CPU_USER_RSP]` and RSP takes `[gs:CPU_KERNEL_RSP]`, so the
dispatch runs on the kernel stack. Then the nine frame words are pushed in
reverse field order, `syscall_dispatch` is called with the frame and a slot for
the out value, RCX and R11 are reloaded from the frame, the user RSP and the user
GS base are restored and `o64 sysret` returns.

Contract notes:

- The frame is `syscall_frame_t`, 72 bytes, and the header carries
  `_Static_assert(sizeof(syscall_frame_t) == 72)`. The assembly defines
  `FRAME_USER_RIP 56`, `FRAME_USER_RFLAGS 64`, `FRAME_SIZE 72` next to it, so a
  future field reorder breaks one of the two loudly instead of silently.
- The push order is the whole point: rax last, so `number` sits at offset 0 and
  the memory image of the pushed words is byte for byte the struct. No copy is
  needed between the gate and C.
- One extra word is reserved under the stack pointer before the frame. Nine
  pushes leave RSP at 8 mod 16; the word restores the alignment the C ABI
  requires and holds the out value at `rsp + 72`. The epilogue drops 80.
- `and rsp, -16` comes right after loading the kernel RSP. The kernel stack is
  built from `resb` blocks and nothing guarantees its alignment at the moment a
  syscall lands.
- `swapgs` appears twice and both are needed: the first turns the user GS base
  into the kernel one on entry, the second restores it on the way out. The order
  in the epilogue matters, the kernel RSP has to come out of `[gs:...]` before
  the swap.
- `syscall_dispatch` is a stub that answers `GEO_E_NOSYS` and zeroes the out
  slot. Its final signature is already the sheet's, so F-084 fills the body
  without touching the gate. `syscall_init` (F-082) is declared here and does not
  exist yet.

Testing: two checks. The encoding one disassembles the gate and asserts the push
sequence `r11 rcx r9 r8 r10 rdx rsi rdi rax`, two `swapgs`, one `call`, one
`sysret` and the `add $0x50,%rsp`. The behavioural one builds a separate tree
with `SYSCALL_DEMO=1`, which is the only way to test a SYSRET return: the gate
cannot be entered from Ring 0, since SYSRET builds CS as `STAR[63:48] + 16` and
SS as `+ 8`, and the classic `0xFFF8` value gives SS = 0, a `#GP`.

The harness opens one 2 MiB frame at `0x10000000` with U/S set on the PML4 entry,
the PDPT entry and that one PDE, builds a `cpu_local` and a kernel stack, writes
KERNEL_GS_BASE / GS_BASE in the mirrored order the double swap needs, STAR as
`0x0010000008000000`, LSTAR to the gate alias, FMASK `0x600`, sets EFER.SCE,
copies an eleven-byte stub into the user frame and drops to CPL 3 through
`enter_ring3_iretq`. The stub issues SYSCALL with RAX = 0 and, after the return,
writes `0x600DCAFE` at `0x10000F00`. The test reads it back with `xp` and also
reads `cpu_local + 8`, which must hold the user stack top `0x10080000`.

Result: `[ PASS ] F-010 SYSCALL answered and SYSRET returned to the stub, magic
0x600dcafe` and `[ PASS ] F-010 user RSP saved in cpu_local.user_rsp_scratch`.
Global suite green, F-001 to F-010.

Two paths were ruled out before writing this. SYSRET back to Ring 0 is
impossible, so a same-ring test of the gate cannot exist. And `0x40000000` cannot
serve as the user page: it falls outside the 0..1 GiB window the identity
mapping covers, at PDE index 512, so the harness would have to build a new page
directory for nothing.

## F-011 - switch_to

Files: `boot/asm/switch.asm`, `boot/asm/demo_switch.asm`,
`kernel/sched/include/scheduler.h`, `boot/asm/kernel_entry.asm`, `Makefile`,
`tests/unit_test.sh`.

What it does: `void switch_to(context_t *prev, context_t *next)`. Saves r15, r14,
r13, r12, rbp, rbx, RSP and the return address into `prev`, then reloads all eight
from `next`, writes the target RIP back at the target RSP and returns through
`ret`, so the CPU continues in `next` on its own stack.

Contract notes:

- `context_t` is 64 bytes, `aligned(16)`, and the header asserts the size plus the
  offsets of `rsp` (48) and `rip` (56). Those two are the only fields a hand built
  context has to set, and a silent drift there would corrupt a thread much later,
  at a place where it cannot be debugged.
- RSP is saved as it stands, so it points at the return address the `call` pushed;
  RIP is that same word read out. The redundancy is deliberate: a builder supplies
  a stack top and an entry point, nothing else.
- The restore writes RIP back at the restored RSP before the `ret`. Suspended
  thread: the word already holds that value. Fresh context: that is exactly where
  `ret` has to find the entry point. One code path, both cases.
- Load order on the restore is not free: the six registers, then RIP into RAX, then
  RSP last. Once RSP is loaded the previous stack is unreachable, so anything after
  it would have to be RIP relative.
- The unit touches nothing else. No TSS RSP0 update, no FPU area swap, no runqueue:
  `thread_t` and the policy are later units, and the sheet gives `switch_to` the
  register file only.

Testing: the encoding check disassembles the function and requires the stores into
`prev` at `(%rdi)` and the loads from `next` at `(%rsi)`, plus the trailing `ret`.
The behavioural check builds with `SWITCH_DEMO=1`: two hand built contexts, thread
A yields to B, B trashes r14 and r15, B yields back, A verifies its own values are
back and writes `0x600D5117`.

Result: `[ PASS ] F-011 each context resumed with its own r15, handover is not
crossed` and `[ PASS ] F-011 thread A resumed on its own stack with r14 intact,
magic 0x600d5117`. Global suite green, F-001 to F-011.

A real bug came out of this unit, and it is the kind that would have cost a day
later. The first harness put the marker words after the stacks and gave each
context `rsp = stack_top`. The top of stack B was then the address of
`sw_mark_a1`, and the entry point that `switch_to` writes at `[rsp]` overwrote the
marker. Nothing crashed, the run simply recorded the wrong value, which is worse.
Both halves of the fix are now the documented convention: data that must survive
sits below the stacks, and a context starts at `stack_top - 8`.

## F-012 - read_cr3 / write_cr3

Files: `boot/asm/cpu.asm`, `boot/asm/demo_cr3.asm`,
`kernel/arch/x86_64/include/cpu.h`, `boot/asm/kernel_entry.asm`, `Makefile`,
`tests/unit_test.sh`.

What it does: `uint64_t read_cr3(void)` is `mov rax, cr3`,
`void write_cr3(uint64_t)` is `mov cr3, rdi`. Nothing else, on purpose.

Contract notes:

- No masking in the assembly, and this is a decision rather than a shortcut. CR3
  carries the physical root in bits 51:12, the PCID tag in bits 11:0 when
  `CR4.PCIDE` is set, and PCD/PWT in bits 4 and 3. Masking silently inside the
  accessor would hide the one error that has to be visible at the instruction: a
  non zero tag without PCIDE is a `#GP` at the `mov` itself.
- The masks and the helpers live in `cpu.h`: `CR3_ADDR_MASK`, `CR3_PCID_MASK`,
  `CR3_PCD`, `CR3_PWT`, and `CR3_ADDR()` for the physical address. `vmm_switch`
  (F-054) is the only writer that builds a value.
- Any write that changes CR3 flushes the non global TLB entries. That is why
  F-013 will not have to flush twice for the "no PCIDE" path, and why the global
  bit on kernel mappings matters later.

Testing: encoding, `mov %cr3,%rax` and `mov %rdi,%cr3` read out of the
disassembly, plus the presence of the two masks in the header. Behaviour,
`CR3_DEMO=1`: read, set PCD through the accessor, read back, restore, and the test
compares those words with the `CR3=` value from `info registers`.

Result: `[ PASS ] F-012 write_cr3 really loads CR3, PCD read back and original
value restored` and `[ PASS ] F-012 CR3 back to 0x000000000010e000 as the CPU
reports it, magic 0x600dc213`. Global suite green, F-001 to F-012.

Why the monitor check is not redundant: an implementation that masked or cached
the value would satisfy a round trip through its own API and still be wrong. The
`CR3=` field is read by QEMU from the register file, so agreement between the two
is what makes this a hardware test.

Side note: the build machine had been reset a third time, so `nasm`, QEMU and
`grub-file` were reinstalled before this unit could run. `~/cross` survived, as
before.

## F-013 - flush_tlb

Files: `boot/asm/cpu.asm`, `boot/asm/demo_tlb.asm`,
`kernel/arch/x86_64/include/cpu.h`, `boot/asm/kernel_entry.asm`, `Makefile`,
`tests/unit_test.sh`.

What it does: `void flush_tlb(uint16_t asid)`. With `CR4.PCIDE` set, a
single-context `INVPCID` (type 1, descriptor = tag and address 0) drops every
translation of that one address space and leaves the others alone. Without PCIDE
there is no tag to name a space with, so CR3 is reloaded, which is the only
correct answer as well as the cheapest.

Contract notes:

- PCIDE is read per call from CR4. `vmm_switch` (F-054) may enable it after boot,
  and a decision cached at first use would be silently wrong from then on.
- The INVPCID capability bit costs two `CPUID` leaves, so it is resolved once into
  a byte (0 unknown, 1 present, 2 absent). PCIDE without INVPCID exists as a
  combination and has to fall back.
- The 16-byte INVPCID descriptor is built on the stack, not in a global. A shared
  scratch buffer is a per-CPU problem waiting for the second CPU.
- Both paths preserve global entries: the CR3 reload architecturally, INVPCID type
  1 by definition (type 3 is the one that clears globals).
- The `asid` argument is masked to twelve bits, the width of the PCID field in CR3.

Testing: encoding, `bt $0x11,%rax`, `invpcid`, `cpuid` and `mov %rax,%cr3` all
present in the disassembly, which proves both paths exist and that the feature
probe is there. Behaviour, `TLB_DEMO=1`: plant a translation, rewrite the PDE under
it, read the same address before and after the flush. The test asserts the stale
read first and the new frame second.

Result: `[ PASS ] F-013 translation stayed cached after the PDE rewrite, stale read
confirmed` and `[ PASS ] F-013 flush_tlb dropped the cached translation, new frame
visible`. Global suite green, F-001 to F-013.

The stale read is what makes this a test rather than a formality. Flushing has no
return value and no observable side effect through any API; the only thing that can
be checked is whether a translation that had to change did change. A read that
still returns the old frame before the flush proves the TLB was warm, so the read
that returns the new frame afterwards can only be explained by the invalidation.

First attempt failed with a triple fault: the shadow frame was `0x10100000`, whose
bit 20 lies in the reserved field 12:20 of a 2 MiB PDE. The bad entry was accepted
at write time and faulted at the next access (`e=0009`, RSVD, CPL 0). Fixed to
`0x10200000`. Any 2 MiB frame in this project has to be 2 MiB aligned.

## F-014 - kernel_main orchestrates the eight steps of EF-01

Files: `kernel/kernel_main.c` (replaces the F-006 stub),
`kernel/include/kernel/kernel_main.h`, `tests/unit_test.sh` (`unit_f014`).

What it does: `geos_status_t kernel_main(mb2_info_t*)`. It stores the multiboot2
block, then walks a table of eight steps in the order of the boot sequence,
calling each one and propagating its status. The first non-zero status, or the
first step whose unit does not exist yet, stops the sequence: the index, the name
and the status of that step are published in three globals and the CPU is parked
with `cli; hlt`.

The eight steps, in this order and no other: `mb2_relocate` (the block is read by
everything that follows), `gdt_tss_init` (F-021 then F-022, `RSP0` and the ISTs),
`idt_init` (F-025), `pmm_init` (F-040), `vmm_init` (F-045), `acpi_init` (F-036,
the LAPIC base comes from the MADT), `lapic_init` (SVR and TSC against the PIT),
`syscall_init` (F-082, the gate to Ring 3).

A null slot is not a gap to be skipped: it stops the boot. The tree is walked one
unit at a time, so most slots are empty today, and pretending otherwise would
mean the kernel runs past stages that were never written. The index in
`kernel_boot_stopped_at` is therefore the frontier of the project, readable from
QEMU, and it moves by exactly one per unit.

Contract notes:

- `mb2_info_t` stays opaque. The layout is F-040's; F-014 only hands the pointer
  along.
- `kernel_boot_stopped_status` is `GEO_E_NOSYS` (-10) for an empty slot: the step
  exists in the contract and has no implementation, which is the closest thing
  the status set has to that meaning.
- The sequence is interrupt-free by construction until `idt_init` lands.
- `enter_ring3_iretq` is not one of the eight; it belongs to the engine phase,
  after the ELF load (F-073, F-095).

Testing: five assertions. The eight names must be in `.rodata` with strictly
increasing offsets, which is EF-01's order read off the emitted image; `boot_steps[0]`
must hold a null function pointer; the published index must be 0 with status
`-10`; the published name must be the same pointer as `boot_steps[0].name` and the
string behind it must read `mb2_relocate`; and the CPU must be parked with
`HLT=1`, `CS=0008`.

Result: five `[ PASS ]` for F-014. Global suite green, F-001 to F-014.

Two real problems surfaced here, both worth keeping.

The step table was originally not marked `used`. With all eight slots null, gcc
proves the table at compile time, folds the whole walk into `boot_stop(0,
GEO_E_NOSYS)` and deletes the eight name literals. The image booted correctly and
the order of EF-01 — the entire point of the unit — had disappeared from it, so
the static half of the test failed on an image that behaved. `__attribute__((used))`
keeps the table emitted. A contract expressed as data has to survive optimisation.

The test then read the wrong quadwords twice. `xp /2xg` prints both words on one
line, so the dump indices shifted by one and every assertion compared its
neighbour's value; and the second half of `mb2_relocate` was expected as
`cate` followed by four zero bytes, but string literals are packed with no
alignment, so the next name starts one byte after the terminator. One dump per
value and the terminator read as its own byte fixed both.

## F-015 - serial_init, the trace channel

Files: `kernel/arch/x86_64/include/io.h`, `kernel/drivers/io/include/serial.h`,
`kernel/drivers/io/serial.c`, `boot/asm/demo_serial.asm`, `kernel/kernel_main.c`,
`Makefile`, `tests/unit_test.sh` (`unit_f015`).

What it does: `void serial_init(uint16_t base)`. Programs a 16550 as 115200 8N1,
FIFO enabled and cleared, interrupts off, DTR/RTS/OUT2 asserted. Idempotent: a
second call for the same base returns before touching a register.

The write order is the whole unit. Interrupts off, DLAB on, divisor 1 in DLL and
0 in DLM, DLAB off together with 8N1, then FCR, then MCR. A DLAB left set is a
silent failure: the data register becomes the divisor latch and the trace
vanishes while nothing else looks wrong.

`kernel_main` calls it before the eight steps, not inside them. The trace channel
reports on the boot sequence, it is not one of the stages, and a failure in step
0 has to be printable. That is also why the guard exists: the port may be opened
again by a driver that cannot know it was already opened.

Contract notes:

- `serial_port_t` is frozen at 32 bytes by the contract; v1 fills sixteen and the
  tail is a documented reserved area for the v2 lock, so `sizeof` stays asserted.
- `IER` is written twice: once before DLAB to drop any pending interrupt, once as
  `DLM`.
- Only `outb` and `inb` are added to `io.h`, plus `io_wait`. A driver that needs
  more adds what it needs.
- `SCR` is left alone; the LSR bits the polling writer will use are declared in
  the header already.

Testing: `g_serial` must be 32 bytes, `kernel_main` must reference `serial_init`,
and a `SERIAL_DEMO=1` build must survive three openings of the port with
`LCR=0x03`, `MCR=0x0b`, `IER=0x00`, `LSR` bit 5 set, and a loopback byte coming
back from `RBR` unchanged.

Result: seven `[ PASS ]` for F-015. Global suite green, F-001 to F-015.

Three things learned here.

QEMU with `-serial none` removes the 16550 from the machine: `i /1xb 0x3fb`
answered `0xff` and every register read was meaningless. The test now boots with
`-serial null`, which keeps the device and throws away only the backend. A test
that reads a device has to make sure the device is there.

F-006 and F-010 broke the moment a second C function entered the boot path, and
both were test brittleness rather than regressions. F-006 pinned `RSP` to the top
of the kernel stack minus eight, true only while `kernel_main` did nothing; it
now checks that the pointer is inside the stack, near the top and 16-byte
aligned. F-010 disassembled a fixed 0x140-byte window, which began to include the
next function and its pushes; the window now ends at the next symbol label.

And `dash` refuses a 64-bit hex literal in arithmetic, so the alignment check on
`0xffffffff8010dfe0` failed inside an expansion rather than evaluating false. The
pointer checks now take the low byte.

## F-016 - serial_write, the trace becomes readable

Files: `kernel/drivers/io/serial.c`, `kernel/drivers/io/include/serial.h`,
`boot/asm/demo_write.asm`, `boot/asm/kernel_entry.asm`, `Makefile`,
`tests/unit_test.sh` (`unit_f016`).

What it does: `void serial_write(const char *s)`. Polls `LSR.5` before every
byte, hands it to the data register, and has no other exit. A late trace line is
an annoyance; a vanished one is an evening lost.

No lock, and that is a design choice rather than an omission. One CPU in v1
means two writers cannot interleave, and the section is a single port write that
an interrupt on that CPU cannot split. That is what makes the call legal from
`panic` and from an interrupt handler; a lock there would deadlock the first time
a handler logged while the interrupted code held it.

An unprogrammed port is opened rather than written to. A panic before the boot
path reaches `serial_init` still has to be printable, and polling register 0 of a
port nobody configured spins until reset — the worst way to report a failure.

Bytes go out exactly as given; the caller emits `\r\n`. A driver that rewrote
newlines would make byte comparison of a capture meaningless.

Contract notes:

- `s == 0` returns.
- `base` is read once per call, not once per byte.
- `char` is cast to `uint8_t`; on x86 it is signed.

Testing: the disassembly must show the status read, the `0x20` test and the data
write, so a folded spin cannot pass. Then a `WRITE_DEMO=1` image writes one known
line and then an empty string with the backend set to a file, and the capture
must `cmp` equal to the literal — the empty string must add nothing.

Result: three `[ PASS ]` for F-016, fifty-six for the suite. Global green,
F-001 to F-016.

Two mistakes of mine, both in the demo plumbing rather than the unit. The symbol
has to be declared `extern` in `kernel_entry.asm` or NASM refuses the call, and
each assembly file needs its `.note.GNU-stack` section or the linker marks the
stack executable. The first is a hard error, the second only a warning — which is
why it is the one that survives into a commit if nobody reads the build log.

## F-017 - serial_write_hex and serial_write_dec

Files: `kernel/drivers/io/serial.c`, `kernel/drivers/io/include/serial.h`,
`boot/asm/demo_fmt.asm`, `boot/asm/kernel_entry.asm`, `Makefile`,
`tests/unit_test.sh` (`unit_f017`).

What it does: formats a `uint64_t` into a stack buffer from the end backwards,
then hands the whole string to `serial_write`. Hex is `0x` and the significant
digits, zero as `0x0`; dec is the digits, zero as `0`. No padding.

One exit through `serial_write` is deliberate: one place in the kernel talks to
the port, and a number cannot be caught half printed when a handler formats
another one.

Contract notes:

- No library: division by ten on a 64-bit value becomes a multiply by a constant.
- The buffers are 19 and 21 bytes, the exact worst case including the
  terminator. Anything smaller is a stack smash on `0xffffffffffffffff`.

Testing: seventeen values, each at a boundary a formatter loses, captured from
the port as a file and compared byte for byte with the expected text.

Result: four `[ PASS ]` for F-017, sixty for the suite. Global green, F-001 to
F-017.

Two harness faults cost a round each, and neither was in the unit. The demo
printed the numbers back to back because the macros had no separator, and the
expected text was built with a command substitution, which eats the trailing
newline and made a correct capture fail on its final byte. `cat -A` on both sides
answered it immediately; that is the habit worth keeping, not the two fixes.

The machine that holds this tree went offline in the middle of the unit and took
the credentials with it, so the VM could verify but not push. Worth remembering:
verification and delivery are two capabilities and they live on two different
machines.

## F-018 - serial_panic_dump, the ring emptied onto the port

Files: `kernel/include/kernel/log.h`, `kernel/kernel_main.c`,
`kernel/drivers/io/serial.c`, `kernel/drivers/io/include/serial.h`,
`boot/asm/demo_dump.asm`, `boot/asm/kernel_entry.asm`, `Makefile`,
`tests/unit_test.sh` (`unit_f018`).

What it does: writes the last 64 KiB of trace to the port, oldest byte first, and
returns. The caller is `panic` and it does not return; this function does not
care.

The ring comes first. `LOG_RING_SIZE` is 65536, a power of two asserted in the
header, and the storage is 64 KiB of bytes plus a head that counts every byte
ever written and is never reset. The byte at position p lives at
`ring[p & (SIZE - 1)]`, so an old byte is overwritten in place rather than the
ring being shifted: no memmove in a kernel that is already dead.

A byte ring rather than a record ring, again for the same reason: parsing is the
one thing that must not be able to fail during a panic.

`serial_put_byte` is extracted from `serial_write`, so the dump writes one byte at
a time with no 64 KiB temporary and no formatter, and one function in the kernel
still owns the port.

Contract notes:

- The port is opened if it was never opened, because a panic before the first
  step still has a ring.
- `head` is read once: a snapshot of the window, not a mixture of two.
- Nothing is appended after the ring, not even a newline.

Testing: two dumps in one boot. Twelve bytes dump as twelve bytes; then 70000
bytes go through a 65536-byte ring and the dump must be the last 65536 exactly.
The pattern is a Knuth generator modulo 65537, prime and larger than the ring, so
no shift of the window can imitate another shift.

Result: four `[ PASS ]` for F-018, sixty-four for the suite. Global green,
F-001 to F-018.

## F-019 - cpu_local_init, the block GS points at

Files: `abi/types.h`, `kernel/arch/x86_64/include/cpu_local.h`,
`kernel/arch/x86_64/cpu_local.c`, `kernel/arch/x86_64/include/cpu.h`,
`boot/asm/cpu.asm`, `boot/asm/cpu_offsets.inc`, `boot/asm/demo_local.asm`,
`boot/asm/kernel_entry.asm`, `kernel/include/kernel/kernel_main.h`,
`kernel/kernel_main.c`, `Makefile`, `tests/unit_test.sh` (`unit_f019`).

What it does: gives one CPU its 64-byte block, zeroed and then filled, and points
both halves of the GS pair at it.

`abi/types.h` arrives here because this is the first function whose signature
names an address space instead of an integer: `phys_addr_t`, `virt_addr_t`,
`asid_t`, `cpu_id_t`, `pid_t`, `tid_t`, all fixed width, no bare `unsigned long`
in a boundary type.

The block is `64` bytes and `aligned(64)`, one cache line, so a CPU writing its
own fields never shares a line with another CPU. `sizeof` and eight `offsetof`
assertions pin the layout against `cpu_offsets.inc`, the same file the assembly
reads: a field cannot move without one of the two sides failing to build.

Order inside the function: bounds check, manual 64-byte clear, then `self_ptr`,
`cpu_index`, `lapic_id`, `preempt_count = 0`, then the two MSR writes.

The clear is a hand-written loop rather than a `memset` from a library that does
not exist yet, and it is a loop over eight quadwords, not over bytes, because it
is the first thing that touches a cache line we are about to own.

`lapic_id` comes from CPUID leaf 1, `EBX[31:24]`, because the LAPIC page is not
mapped until F-030. F-030 reads the same id from APIC_BASE and the two must
agree; if they ever disagree, the CPUID answer is the one that was guessed and
the register is the one that is true.

`msr_read` and `msr_write` join `boot/asm/cpu.asm` here: nothing before F-019
needed a model specific register, and the caller count is still one.

Contract notes:

- Out of range `cpu_id` returns silently. There is no error path because there
  is no caller that could act on one at this point in the boot.
- `preempt_count` starts at zero, not one: the kernel runs preemptible until
  something says otherwise.
- Both `GS_BASE` and `KERNEL_GS_BASE` get the same value. That is the truth while
  no Ring 3 thread exists; `swapgs` on the way in and out of a syscall then swaps
  two identical values, which is exactly the no-op it should be at boot.
- `cpu_local_init(0)` is called from `kernel_main` after `serial_init` and before
  the eight steps. The identity of the CPU is not one of the stages, it is what
  the stages run on.

Specification question: §2 of the reference document gives `MAX_CPUS = 32` and
says it sizes `cpu_local`, TSS and runqueues; the F-019 line says "fills
`cpu_local[0..63]`". 32 and 64 cannot both be right. 32 is taken, since it is the
constant the rest of the document sizes structures with, and `g_cpu_locals` is
2048 bytes as the test asserts. If 64 CPUs are wanted later, it is one constant.

Testing: the demo reads both MSRs back with `rdmsr`, reads four fields out of the
block, and the test compares them with the address the linker gave
`g_cpu_locals`, with the block's own `self_ptr`, and with zero where zero is
expected. Comparing a pointer with a symbol is the part that matters: a block
with the right contents behind the wrong pointer would pass any check made
through that pointer.

Result: nine `[ PASS ]` for F-019, seventy-three for the suite. Global green,
F-001 to F-019.

## F-020 - cpu_current, one load out of GS

Files: `kernel/arch/x86_64/include/cpu_local.h`,
`kernel/arch/x86_64/cpu_local.c`, `boot/asm/demo_current.asm`,
`boot/asm/kernel_entry.asm`, `Makefile`, `tests/unit_test.sh` (`unit_f020`).

What it does: returns the address of the calling CPU's block, in one instruction.

The block's own address is at offset 16, so GS plus 16 is the answer. No pointer
chase, no stored global, no branch. This is on the path of every syscall entry
and of every per CPU counter; anything more than a load would be visible.

Why GS and not the symbol: `g_cpu_locals` is the base of the array, which is the
answer for CPU 0 and for nobody else. GS_BASE is per CPU, and `swapgs` is what
keeps it correct across the Ring 3 boundary. Reading the symbol here would work
perfectly until the day a second CPU exists, which is the worst kind of bug to
carry.

Why it cannot be null: `cpu_local_init` writes `self_ptr` and both MSRs in the
same function, so there is no interleaving in which GS points at a block whose
`self_ptr` is still zero. After F-019 the answer is the same value the init
stored, by construction.

The header states the contract rather than the implementation: never null once
F-019 has run on this CPU. Nothing here checks for null, because a null here
would mean init never ran, and a branch for a condition that cannot happen is
cost on the hottest path in the kernel.

Contract notes:

- No `volatile`, no barrier: the value changes only when this CPU moves GS, which
  it never does after init.
- The result is a `cpu_local_t *` in the kernel's own address space, valid until
  the block is freed, which it never is.

Testing, and the trap the test fell into. The demo calls the function twice and
reads `%gs:CPU_SELF` by hand; all three must be the address the demo also gets
from the symbol. First run: three failures, because the demo computed that
address with `lea %rip`, which lands in the kernel window
(`0xffffffff80115000`), while every absolute reference in C lands in the identity
map (`0x115000`). Same 64 bytes, two aliases, and the C side is the one the
function returns. The demo now takes the symbol's absolute value for the
comparison and, as a separate check, reads `self_ptr` through the RIP-relative
alias: if the two aliases ever disagree the mapping is broken, not the function.

Result: seven `[ PASS ]` for F-020, eighty for the suite. Global green,
F-001 to F-020.

## F-021 - gdt_init, the table rebuilt in C

Files: `kernel/arch/x86_64/include/gdt_tss.h`,
`kernel/arch/x86_64/gdt_tss.c`, `boot/asm/gdt.asm`, `boot/asm/demo_gdt.asm`,
`boot/asm/kernel_entry.asm`, `Makefile`, `tests/unit_test.sh` (`unit_f021`).

What it does: writes the five static descriptors from ET-02 into the table, loads
it with `lgdt` and reloads CS, DS, ES and SS from it.

One table, rewritten in place. The assembly copy exists because the 32-bit stage
cannot wait for C to exist; `gdt64` is the same storage, so `gdt_init` is the
runtime authority over it and there is no second table to drift out of step.

Descriptors are written as whole 8-byte constants rather than assembled field by
field. A descriptor is a constant of the architecture: 0x00A09A000000FFFF says
what it is at a glance, and a builder clearing five bit fields would hide exactly
the bytes one wants to check against the sheet.

The TSS descriptor in slots 5 and 6 is deliberately left alone. It is 16 bytes,
it belongs to `tss_init` (F-022), and the boot path already wrote a valid one
pointing at `tss64`; rewriting it here with a link time base would be undone one
step later.

Two byte-level corrections against the boot table, both from ET-02: the data
descriptors take granularity 0, where the assembly had G=1. In 64-bit mode the
limit and G of a data segment are not consulted, so nothing changes at run time,
but the sheet is now the only thing the bytes answer to.

The descriptor's base is the identity alias of `gdt64`, the same alias the stores
above went through, so the pointer the hardware holds describes the bytes it
points at.

The defect this unit found. `load_gdt` was reloading FS and GS as well as
DS/ES/SS, which is more than F-005 asks for and looked harmless. It is not: in
64-bit mode the FS and GS bases come from `IA32_FS_BASE` and `IA32_GS_BASE`, but
loading the selector still writes the hidden base from the descriptor, and the
descriptor's base is zero. The demo read `%gs:CPU_SELF` after the reload and got
`0xf000ff54f000ff53`, the contents of low memory. Every syscall entry and every
per-CPU counter would have been reading garbage, silently, from the moment this
step joined the boot sequence. FS and GS are removed from the reload, and the
test now disassembles `load_gdt` and fails if a `%gs` appears there again.

Two expectations were wrong for the right reason. The processor sets the accessed
bit in KERNEL_DS the moment the descriptor is used (0x92 becomes 0x93) and the
busy bit in the TSS descriptor when `ltr` runs (0x89 becomes 0x8b). Both are
evidence that the reload happened at all, so the test accepts either value.

Testing: `sgdt` reports limit 0x37 and base `gdt64`; CS is 0x08 and DS/ES/SS are
0x10 after the reload; the five qwords are compared byte for byte against ET-02;
TR still names 0x28; the TSS descriptor is still valid; the GS base survives.

Result: fifteen `[ PASS ]` for F-021, ninety-five for the suite. Global green,
F-001 to F-021.

## F-022 - tss_init, the segment owned by C

Files: `kernel/arch/x86_64/include/gdt_tss.h`,
`kernel/arch/x86_64/gdt_tss.c`, `boot/asm/gdt.asm`, `boot/asm/demo_tss.asm`,
`boot/asm/kernel_entry.asm`, `Makefile`, `tests/unit_test.sh` (`unit_f022`).

What it does: builds one 104-byte TSS per CPU, writes its 16-byte descriptor into
slots 5 and 6 of `gdt64`, loads the task register with selector 0x28 and records
the segment in `cpu_local.tss`.

The TSS moves from assembly to C. It was a static label in `gdt.asm` because the
32-bit stage needed a valid segment before C existed; from here on it is
`tss64_t tss64[MAX_CPUS]` and the assembly keeps only an `extern` for the boot
path. One owner, no second copy to drift.

The field that must be right before any C runs is `iopb_offset`. A zeroed TSS says
its I/O bitmap starts at offset 0, which means the bitmap is the TSS itself: every
port open, Ring 3 free to touch the hardware. The boot path loads the task register
long before `tss_init` is reached, so the offset belongs to the image, not to the
initialisation: the array is statically initialised with
`[0 ... MAX_CPUS - 1] = { .iopb_offset = sizeof(tss64_t) }`, and `tss_init` clears
the segment and then writes the same value again.

The descriptor is written field by field through a `tss_descriptor_t` pointer, not
by shifting a constant: limit 0x67, base split over the six fields of section 2.1,
access 0x89, granularity 0. The busy bit is zero when it is written, because `ltr`
refuses a descriptor that is already busy; the processor sets 0x8b afterwards, and
the test accepts either value as proof that the load happened.

Every field is placed by a named offset and every size is a static assertion:
`gdt_entry_t` 8, `tss_descriptor_t` 16, `tss64_t` 104, `iopb_offset` at 102,
`ist[7]` at 36. A hardware structure whose layout is only checked at run time is a
structure that is wrong somewhere unnoticed.

The defect this unit found was in its own paperwork. `unit_f008` asserted
`iopb_offset == 0x0068` because the assembly TSS carried `dw 104` in the image.
Once the array moved to `.bss` the field was zero until `tss_init` ran, and
`tss_init` is not yet part of the boot sequence -- so the assertion turned red for
a reason that was real, not cosmetic: at boot the loaded TSS described an I/O
bitmap inside itself. Both readings are now correct at once: the value is in the
image, so `F-008` sees 0x68 without any initialisation having run, and `F-022`
still checks that `tss_init` writes it.

Testing: `tss64` is 3328 bytes and 16-byte aligned; `str` returns 0x28; the
descriptor limit is 0x67; the descriptor is present, 64-bit, type 0x89 or busy
0x8b; its base, reassembled from the six fields, is the address of the segment;
`cpu_local.tss` holds the same value; `rsp0` and the seven IST slots are zero; the
GS base still points at the per-CPU block after both initialisations.

Result: twelve `[ PASS ]` for F-022, one hundred and seven for the suite. Global
green, F-001 to F-022.

## F-023 - tss_set_rsp0, the stack the next entry finds

Files: `kernel/arch/x86_64/include/gdt_tss.h`,
`kernel/arch/x86_64/gdt_tss.c`, `boot/asm/demo_rsp0.asm`,
`boot/asm/kernel_entry.asm`, `Makefile`, `tests/unit_test.sh` (`unit_f023`).

What it does: writes `rsp0` of one CPU's TSS, and nothing else.

One store, and the function is over. The iretq that returns from an interrupt or a
syscall takes RSP from this field, so its value is the ring 0 stack of the thread
that is about to run; `switch_to` rewrites it on every change of thread and no
other code touches it, which is the whole contract of PC-13.

The store is unaligned, and that is worth stating rather than hiding. The hardware
layout puts `rsp0` at offset 4 of a packed structure, so the eight bytes start on a
four-byte boundary. Every TSS is 16-byte aligned and the field ends at offset 11,
so the write never straddles a cache line and the processor performs it as one
store it cannot split. No lock, no barrier, no assembly: the caller is not
preemptible.

An index past the table writes nothing. A store into whatever follows the array
would be a worse failure than a missing one, and the guard costs one compare on a
path that runs once per thread switch.

Testing: the disassembly holds exactly one store of the argument and its address
is `tss64 + 4`. The offset is computed against the symbol, not against a literal,
because `-mcmodel=kernel` folds the array base into the displacement -- the first
version of this test looked for `0x4(` and failed on a function that was perfectly
correct, which is a reminder that a test may be wrong about the code generator
without being wrong about the code. The demo then gives CPU 0 and CPU 1 different
stacks, reads both back, follows `cpu_local.tss` to the same field, checks that
`iopb_offset` is still 104 and the IST slots still zero, and finally aims an index
of 64 at the table: neither CPU 0 nor the last segment moves.

Result: ten `[ PASS ]` for F-023, one hundred and seventeen for the suite. Global
green, F-001 to F-023.
## F-024 - tss_set_ist, the seven emergency stacks

Files: `kernel/include/kernel/assert.h`, `kernel/kernel_main.c`,
`kernel/include/kernel/kernel_main.h`, `kernel/arch/x86_64/gdt_tss.c`,
`kernel/arch/x86_64/include/gdt_tss.h`, `boot/asm/demo_ist.asm`,
`boot/asm/demo_ist_bad.asm`, `boot/asm/kernel_entry.asm`, `Makefile`,
`tests/unit_test.sh` (`unit_f024`).

What it does: installs a stack top in one of the seven IST slots of the running
CPU. IST1 carries #DF, IST2 the NMI, IST3 #MC, and the index is 1..7 because zero
in a gate's IST field means "do not switch stacks" -- slot 0 of the array is IST1,
and an index of 0 would silently write into `rsp0`.

`GEOS_ASSERT` comes with this unit because the sheet's contract needs it here:
report the file and the line, then stop. The macro is one conditional expression --
nothing is called on the passing path -- and it compiles to `((void)0)` under
`GEOS_RING3`, so an engine never pays for a check a driver's bug cannot trigger.
The reporting half, `geos_assert_fail`, records the file and the line in two
published globals and parks the CPU with `cli; hlt`; F-038 replaces that body with
panic, keeping the two globals, because they are what a test can read after the
machine has stopped.

The second assertion, `tss != 0`, is not decoration: `tss_set_ist` takes no
`cpu_id`, it works on the segment recorded in the per-CPU block by `tss_init`, and
a null block means the boot order broke. Saying so out loud costs one compare in a
function that runs three times per CPU, ever.

Testing: the disassembly of `tss_set_ist` reaches `geos_assert_fail`, and the
reporting function contains the stop and the store of the line. Then the demo
installs 0x15DF0000, 0x15E00000 and 0x15E10000 in slots 1, 2 and 3, reads them
back out of the segment and through `cpu_local.tss`, and checks that slot 4,
`rsp0` and `iopb_offset` are untouched -- a write with an off-by-one index lands
in one of those and is caught there.

The refusal is measured, not read: a second image calls the function with index 0
and tries to store a witness afterwards. The witness stays zero and
`kernel_assert_line` is non-zero, so the machine really did park inside the
assertion rather than return from it.

Result: thirteen `[ PASS ]` for F-024, one hundred and thirty for the suite.
Global green, F-001 to F-024.


## F-025 - `idt_init`

`idt_init` builds all 256 gates once, then loads the register. Nothing is left
empty and nothing is lazily filled: an interrupt on a vector nobody installed a
handler for must still arrive in kernel code with a known frame rather than be a
trip to the double fault handler.

The gate is the 16-byte packed `idt_gate_t` of section 2.1, with five compile-time
checks on its offsets and size, because a gate's middle field sits at byte 6 -- a
GDT descriptor keeps its middle base at byte 2, and the two are easy to confuse.

The per-vector entry point is a stub, not the C handler: `isr_stubs.asm` expands
`ISR_STUB` 256 times, choosing the variant with or without the CPU's own error code
for the ten vectors that push one (8, 10, 11, 12, 13, 14, 17, 21, 29, 30). A stub
that pushed a dummy after a real code would shift the frame, so the distinction is
made at assembly time. The table of 256 addresses is what `idt_init` reads; each
gate gets the value of an entry, never the address of the entry, which is why the
demo checks the gate against `isr_stub_0` and not against `isr_stub_table`.

IST follows the plan: IST1 on vector 8, IST2 on 2, IST3 on 18, zero everywhere
else. Selector is `0x08`, the kernel code segment, and the attribute byte is
`0x8E`, a present DPL 0 interrupt gate -- DPL 0 means `int n` from Ring 3 cannot
reach these gates, only the hardware and the kernel can.

`isr_common` deliberately does almost nothing: it records the vector, counts the
arrival, and parks the CPU. The full save, the frame layout and the EOI belong to
F-028, and writing them now would fix an order before the structure that depends on
it exists.

Testing: the demo calls `idt_init`, reads five gates back out of memory (0, 2, 8,
18, 255) and reassembles offset, selector, attribute and IST from the raw bytes,
then `sidt` to compare limit and base with the symbol the linker named. The last
gate is checked as carefully as the first, because an off-by-one in the loop leaves
vector 255 empty. Then the demo executes `int 0x30` and stops inside `isr_common`,
where the recorded vector must be 48 and the count must be 1.

Two failures were real and are recorded here. The first was the demo's own
reassembly, which used the GDT field order and produced `0x100008` -- selector and
half an offset glued together; the gate was right, the reader was wrong. The second
is the reason the test reads the gate back at all: an assertion that only checked
the code would have missed it.

Result: sixteen `[ PASS ]` for F-025, one hundred and forty-six for the suite.
Global green, F-001 to F-025.


## F-026 - `idt_set_gate`

The gate writer was a private helper of `idt_init`; this unit publishes it and adds
the rule that makes it safe to publish. `idt_init` now calls it 256 times, so there
is one place in the kernel that knows how a gate is laid out, and a driver claiming
a vector at run time goes through exactly the same code the boot path used.

Three checks, each replacing a failure that would otherwise be silent:

- `dpl == 0` (PC-06). A gate at DPL 3 is reachable from Ring 3 with an ordinary
  `int n`, so a user program would choose its own entry point into kernel code.
  Nothing in this kernel has a reason to ask for it, so the value is a bug
  wherever it appears.
- `ist <= 7`. The field is three bits; masking would drop the upper bits quietly
  and the handler would run on a stack nobody chose. The index is refused instead.
- `handler != 0`. A gate aimed at zero turns its first interrupt into a fault
  inside the fault handler, which is the one place a fault cannot be reported.

They run when a gate is installed: 256 times at boot and otherwise when a driver
claims a vector, never inside a game loop.

Testing: the demo installs two gates of its own, one on vector 0x41 aimed at a
handler that counts and executes `iretq`, one on 0x42 with `ist = 2` that is only
read back -- firing it would switch to a stack this demo never filled. Then it
executes `int 0x41`. The handler returning is the proof: the demo continues past
the interrupt and writes a second marker, which a gate pointing anywhere else
cannot produce, because the resume depends on the frame the CPU itself pushed.

The neighbours are checked as carefully as the gate: a writer that moved a base
pointer instead of computing an index damages vectors 0x40 and 0x43, not 0x41.
Gate 0 is read again to show the 256-gate pass still installs stub 0 unchanged
after the write moved out of `idt_init`.

One refactor detail: GCC inlines `idt_set_gate` into the `idt_init` loop at -O2, so
the disassembly of `idt_init` shows the stores rather than a call. Asserting a call
would have tested the optimiser, so the test asserts what matters instead -- the
gate the boot pass builds still matches its stub.

The refusal is measured: a second image asks for a DPL 3 gate, and the witness
after the call stays zero while `kernel_assert_line` is non-zero.

Result: twelve `[ PASS ]` for F-026, one hundred and fifty-eight for the suite.
Global green, F-001 to F-026.


## F-027 - `isr_register`

The registry is 256 pointers, and one function writes it. A driver claims a vector
while it initialises, before that vector is unmasked, so the slot is written once
and read afterwards -- which is why there is no lock: a lock on a path an interrupt
can interrupt is a deadlock waiting for the first reentrant registration.

Three answers, and the order of the first two is deliberate:

- `GEO_E_INVAL` when the handler is null. Checked before the busy test, because a
  null handler is a caller bug whatever the state of the vector; answering BUSY
  would send the caller hunting for another driver. Storing null would also undo
  the invariant that makes BUSY meaningful: a non-null slot is a claimed vector.
- `GEO_E_BUSY` when the slot is already taken, with the first handler left in
  place. Two drivers on one vector is a design error, and the second one has to
  hear about it at registration rather than by watching its neighbour's interrupts.
- `GEO_OK` otherwise, with the pointer stored.

The frame type arrives with this unit out of necessity: `irq_handler_t` is
`void (*)(interrupt_frame_t*)`, so the type has to exist before a driver can name
it. Declaring it now also pins the layout for F-028 -- the stubs will be written to
produce this structure, not the reverse. Its 176 bytes and the offsets of `vector`,
`error_code` and `ss` are static assertions, so the asm and the C disagree at build
time rather than at the first interrupt.

Testing: two handlers are registered, the second claim on the same vector is
refused, a null handler is refused both on a claimed and on a free vector, and the
registry is still usable after a refusal. Then the whole table is walked and the
non-null slots counted -- two. That count is the assertion the return values cannot
make: a registry that answers correctly and scribbles on a neighbour looks perfect
from the caller's side.

Two bugs in the demo, both caught by the test rather than by reading it. The walk
began with `mov rbx, [rel g_irq_handlers]`, which loads the first slot instead of
the table's address, and the loop then compared a low address against a high one
forever; and the slot test was `cmp rbx, 0`, comparing the pointer to zero, so every
iteration counted. Fixed to `lea` and `cmp qword [rbx], 0`.

Result: ten `[ PASS ]` for F-027, one hundred and sixty-eight for the suite.
Global green, F-001 to F-027.


## F-028 - `isr_dispatch`

The common path finally builds the frame the header has been describing since
F-027. `SAVE_ALL` pushes fifteen registers, `RESTORE_ALL` pops them in the opposite
order, and `isr_common` passes `rsp` to C in between. The order is not free: the
stack grows down, so the register the structure puts at offset 0 must be pushed
last. Get it wrong and every handler silently reads another register's value, and
later every context switch copies the mistake into a thread.

The dispatcher itself is short, and the length is the point: it counts the frame,
records the vector, looks up the handler and calls it. No lock, no allocation, no
`sti`. An interrupt gate has already cleared IF on entry and nothing here sets it
again (EP-08, PC-14) -- a handler that runs with interrupts on can be interrupted
by the very vector it is answering, which for a device that raises interrupts until
acknowledged is an unbounded recursion.

An unclaimed vector cannot be resumed. The sheet asks for a trace and an EOI; the
trace goes out through `serial_write`, which takes no lock and is safe from a
handler, and the EOI cannot be written yet because the local APIC window is not
mapped until F-030 and has no writer until F-031. So this branch records the
vector, writes one line to the serial port, and parks. Returning instead would
either re-enter the same vector forever or leave a controller waiting, and a silent
return would hide exactly the bug the branch exists for. F-029 replaces the park
with the register dump.

Testing: two real frames. The first is `int 0x50` with the handler registered for
it; the handler reads the saved `rax`, `rbx` and `rflags` from the frame, overwrites
the saved `rax`, and returns. The interrupted code continues with `0xaaaa` in `rax`
-- that value can only come from the frame, so it proves both that `SAVE_ALL` wrote
the right slot and that `RESTORE_ALL` read it back rather than the live register.

The second frame is a genuine #GP: loading selector `0x99` into `ds`. The CPU pushes
its error code before any of this code runs, so the frame carries `0x98` -- the
selector index shifted left, which is what the architecture defines -- and a `rip`
that the handler rewrites to a resume label. Returning there rather than repeating
the fault proves the error-code variant of the stub has the same shape as the other
255.

The unclaimed path is measured too: a second image fires vector `0x60` with nothing
registered, and the witness after the interrupt stays zero while the serial port
carries `GEOS: unclaimed vector 0x60`.

Result: seventeen `[ PASS ]` for F-028, one hundred and eighty-five for the suite.
Global green, F-001 to F-028.

## F-029 - `isr_panic`

- `kernel/arch/x86_64/interrupts/isr_dispatch.c` - new `isr_panic`, plus a file
  static `panic_field` that writes one `name 0xhex` line. The unclaimed branch of
  `isr_dispatch` now calls it instead of parking, and the line it used to print is
  gone: the banner is the trace.
- `kernel/arch/x86_64/interrupts/include/isr.h` - `isr_panic` declared next to the
  dispatcher it serves.
- `boot/asm/cpu.asm` - `read_cr2`, three instructions beside the `cr3` accessors.
- `kernel/arch/x86_64/include/cpu.h` - `read_cr2` declared, with the note that `CR2`
  is only meaningful while handling vector 14.
- `boot/asm/demo_panic.asm` - reads `0x0000100000000000`, which the boot tables never
  map, so the processor raises a real #PF with nothing registered for vector 14.
- `Makefile`, `boot/asm/kernel_entry.asm` - `PANIC_DEMO` switch.
- `tests/unit_test.sh` - `unit_f029`, fourteen checks; `unit_f028`'s serial-port
  assertion updated to the banner.

Contract notes:

- The dump is read from the frame. The live registers belong to the handler by the
  time this runs.
- `CR2` is printed for vector 14 only, and a second image asserts the line is
  absent for a software-raised vector.
- Register dump, `CR2` and the log flush are done; the ring is empty until F-039,
  and stopping the other CPUs waits for F-033, so this stops the running CPU.
- The suite went from 185 to 199 `[ PASS ]`.

## F-030 - `lapic_init`

- `kernel/arch/x86_64/interrupts/lapic.c`, `.../include/lapic.h` - new unit:
  `lapic_init`, plus `lapic_read`, `lapic_write` and `lapic_base` and the register
  offsets the unit needs. The volatile lives in one place, and every later LAPIC
  unit reads and writes through the same two functions.
- `kernel/arch/x86_64/include/cpu.h` - `MSR_APIC_BASE`.
- `boot/asm/paging.asm` - the local APIC page is mapped through the direct map:
  PDPT entry 3, page directory entry 503, page table entry 0, one 4 KiB page at
  `0xFEE00000` with PCD and PWT set. Two new tables, zeroed with the others.
- `boot/asm/demo_lapic.asm` - disables the unit, calls `lapic_init`, and prints
  thirteen values read back from the APIC page or the MSR.
- `Makefile`, `boot/asm/kernel_entry.asm` - `LAPIC_DEMO` switch.
- `tests/unit_test.sh` - `unit_f030`, fourteen checks.

Contract notes:

- The window is not in the identity mapped gibibyte; F-030 is the unit that maps it,
  so the boot tables change here rather than in a later memory unit.
- Only the 4 KiB register page is mapped, uncached, and the mapping is read back.
- `SVR` is written last, after TPR and the six LVT entries; a second call is
  idempotent because every CPU runs the same path.
- The suite went from 199 to 213 `[ PASS ]`.

## F-031 - `lapic_eoi`

- `kernel/arch/x86_64/interrupts/lapic.c` - `lapic_eoi`, one write of zero to the
  EOI register, through the same accessor as every other LAPIC write.
- `.../include/lapic.h` - `LAPIC_EOI`, `LAPIC_ISR` (read only, the observable the
  test uses) and the declaration with the ordering rule written down.
- `kernel/arch/x86_64/interrupts/isr_dispatch.c` - after the handler returns, a
  vector at `0x20` or above that is not `0xFF` is acknowledged.
- `boot/asm/demo_eoi.asm` - periodic APIC timer on vector `0x40`, handler records
  the in service register, the interrupted code records it again after the return.
- `Makefile`, `boot/asm/kernel_entry.asm` - `EOI_DEMO` switch.
- `tests/unit_test.sh` - `unit_f031`, nine checks.

Contract notes:

- The EOI is after the handler, and the handler itself does not acknowledge; the
  dispatcher does, which is what makes the "never before" rule enforceable in one
  place.
- Exceptions and the spurious vector are excluded by range and by value.
- The test measures the in service register on both sides of the acknowledgement,
  and counts three deliveries of a periodic timer, which is only possible if each
  one was acknowledged.
- The suite went from 213 to 222 `[ PASS ]`.

## F-032 — `lapic_arm_deadline`

`lapic_arm_deadline(uint64_t tsc)` writes `IA32_TSC_DEADLINE` (`0x6E0`) and nothing
else: a non-zero value arms the one shot to that instant on the time stamp counter,
zero cancels it. The counter is read with `read_tsc()`, which is `rdtsc` and keeps
the whole 64 bits. Which vector it raises is not the function's business; that is
programmed by the caller in the timer entry, where the mode bits decide that the
entry is read as an instant rather than as a count.

One consequence of writing exactly the value it is given: cancelling is a write of
zero, not a branch, so nothing about the function varies with its input.

### What this machine cannot show

Under QEMU's TCG, the MSR reads back as zero immediately after being written and no
interrupt ever arrives. QEMU's userspace local APIC does not implement deadline
mode; the in kernel APIC does, and that requires KVM, which this test machine does
not offer. `-cpu max` makes no difference and `-cpu host` cannot start without
KVM. So the delivery of the interrupt is not observable here and F-032's unit test
asserts only what is: that the counter the deadline is expressed in reads and
advances, that arming and cancelling leave the timer entry and the SVR exactly as
they were, that writing the MSR does not fault, and that the MSR either keeps the
instant or keeps nothing at all. The demo prints `msr_back` so the run on a KVM
host will say which.

Confirmed on real hardware: the same image run under QEMU with KVM and `-cpu host`
reads back `msr_back 0x64116279` for `tsc2 0x28769879`, which is exactly
`tsc2 + 0x3B9ACA00`. So the MSR takes the instant it is given and the write path is
correct; the zero was QEMU's userspace APIC, not the code. Delivery of the
interrupt is still unproven, because the demo cancels before the instant arrives;
that needs a demo that arms a near deadline, enables interrupts and waits.

This matters beyond F-032: `scheduler_tick` (F-066) needs a time source that can be
verified on this machine. The APIC timer in one shot or periodic mode is proven to
work here (F-031 delivers repeatedly), so the tick will be driven by a programmed
count rather than by a deadline, unless deadline mode turns out to be needed and
KVM becomes available.

## F-033 — `lapic_send_ipi`

`lapic_send_ipi(cpu_id_t target, uint8_t vector)` sends one fixed, physical,
asserted interrupt message to the CPU whose per CPU block is `target`. The
destination written is the block's `lapic_id`, not the index: the two are the same
number only on a machine whose ids happen to be dense, and the block has carried the
real id since boot.

The order is the contract. The high half -- the destination -- is written first,
because writing the low half is what issues the message; the reverse order would
send the vector to whatever destination the register still held. The low half is
then the vector with the assert bit, delivery mode fixed and destination physical
both being zero. The function returns only once the delivery status bit is clear,
so a return means the unit accepted the message; it says nothing about the other CPU
having taken it, which nothing in this architecture reports.

A target outside the table is refused by an assertion. A target that exists but has
not been brought up is the caller's mistake: the promise on `target` is that its
block has been filled, which is what "ONLINE" will mean when the second CPU exists
(F-040 and later). Nothing here is used before then.

### What the demo shows

A self IPI is the only delivery this machine can prove, the second CPU not existing
yet, and it is a real test: the sender is the receiver, so the handler running is
direct evidence. With interrupts off the message stays pending until `sti`, which is
why the demo sends first and enables after. Observed: the command register reads
back `0x4041` -- vector `0x41`, assert set, mode and destination fields zero -- the
delivery status is clear on return, the handler sees `0x41` in the frame, and it runs
exactly once.

One observation worth keeping: the command register is **not** zero before the first
send (`0xc4610` on this machine, left over from the firmware's own startup
messages). The function writes the whole low half rather than ORing into it, which
is why that residue cannot leak into a message.

## F-034 — `ioapic_init`

The I/O APIC is the second half of the interrupt controller: the local unit delivers
what the CPU raises, this one turns a pin going high into a vector. Its interface is
two registers -- a selector at `0x00` and a window at `0x10` that answers for
whatever the selector holds -- and that indirection is why every access here takes a
register number rather than an address.

`ioapic_init(uint32_t mmio, uint32_t gsi_base)` learns the unit instead of assuming
it. The id comes from bits 27:24 of register 0; the entry count from bits 23:16 of
register 1, which hold the index of the last entry, plus one. This chip answers 24,
not the 16 an older one had, and a loop bounded by a constant would either stop short
or write past the end into a register the unit discards.

Then every entry is written masked, low half then high half. The low half carries the
mask, which is what silences the pin; the high half is zeroed so that no destination
the firmware installed survives into an entry that gets unmasked later. Level versus
edge and active high versus low are per pin facts from the MADT and belong to F-035's
routing, so nothing here presumes either.

The window is a new page in the boot tables: `0xFEC00000` is page directory entry 502
of the same directory the local unit's window uses, page table entry 0, one 4 KiB
page mapped read write with both cache bits set. Cacheable device registers are
registers whose writes can sit in a line and never arrive.

### What the demo shows

The state left behind, read back from the unit: id `0x0`, `0x18` entries, GSI base
`0x0`, the first and last entries both reading `0x10000` in the low half and `0x0` in
the high, and a count over all 24 entries finding none unmasked. A single unmasked
pin would be a pin that fires a vector nobody answers, and the count is the direct
statement of that rather than a sample.

## F-035 — `ioapic_route`

Routing an external line is the first time an interrupt that the CPU did not raise
itself reaches a handler: the local unit delivers what the CPU generates, this is
what a pin does, and the entry is the only thing connecting the two.

`ioapic_route(uint8_t irq, uint8_t vec, cpu_id_t target)` resolves the IRQ to a GSI,
writes that entry, and arms it last:

- the GSI comes from the override table, or, when there is no override, from the IRQ
  plus the unit's base -- the identity mapping the specification describes;
- polarity and trigger come from the override's flags, where `0` means the ISA
  default: active high, edge triggered;
- the entry is written masked with its vector, then its destination, then the same
  low half without the mask. Three writes, and the last one is the only one that can
  make a pin deliver.

That order is not stylistic. An entry that names a vector while unmasked can deliver
into a handler that does not exist yet, and a pin is asserted by hardware, not by the
kernel's intentions. `ioapic_add_iso` is the door the ACPI parser will use in F-036
and F-037; until then the table is empty and every IRQ is its own GSI, which is the
case on this machine and the reason a missing override goes unnoticed on it.

### What the demo shows

The entry contents are not proof -- a masked entry and a correct unmasked one differ
by a single bit. So the demo takes the one external source this machine has, the
serial port's transmit-register-empty condition on ISA IRQ 4, routes it to vector
`0x42`, enables it in the UART, and waits. Delivered once, vector `0x42`, handler
cleared IER to stop the level condition.

The override is exercised on a line with no device behind it: IRQ 3 is declared GSI
11, so entry 11 becomes `0x43` and entry 3 stays `0x10000`. Observed: `gsi3 0xb`,
`e3 0x10000`, `e11 0x43`, `e4_before 0x10000`, `e4_low 0x42`, `e4_high 0x0`.

## F-036 — `acpi_parse_rsdp`

The first unit that reads memory the kernel did not write. Everything above it was
the kernel configuring hardware it could name; here the firmware hands over a
physical address and the bytes behind it are trusted or the machine configures its
interrupts from garbage.

`acpi_parse_rsdp(uint64_t rsdp_phys)` takes the address, refuses anything that is not
`"RSD PTR "`, checks the 1.0 sum over the first twenty bytes, and then, only when
`revision` is 2 or more, bounds the length to 36..4096 and checks the extended sum
over the whole structure. Revision 1 has no length worth trusting and no extended
sum, so requiring either there would reject a correct table — the two checks are
conditional on the revision, not on hope.

The root table is the XSDT when the revision is 2 or more and its address is set, the
RSDT otherwise. The chosen table's own header is then validated too: its length must
be one a table could have and its checksum must close. A valid pointer naming an
invalid root table would send F-037 walking through memory, so the parser resolves
both or returns `GEO_E_INVAL`.

Nothing is published until every check has passed: the accessors (`acpi_root_table`,
`acpi_root_entries`, `acpi_entry_size`, `acpi_revision`, `acpi_uses_xsdt`) read zero
after a failure, because a half-validated root is worse than none.

`acpi_find_rsdp` is the search, kept separate so that a caller holding the MultiBoot2
tag can skip it: the first kilobyte of the extended BIOS data area and the last
64 KiB below 1 MiB, on 16 byte boundaries, each candidate validated by the same
parser.

### What the demo shows

On this machine the pointer is at `0xF59F0`, revision 0, root table `0xFFE22BA` with
5 entries of 4 bytes — the RSDT path, because SeaBIOS reports ACPI 1.0.

That leaves the XSDT path unexercised, so the demo builds a revision 2 pointer in its
own memory: a 64-bit root address naming an XSDT with one entry, a 32-bit address
pointing at nothing, and both checksums computed at run time. Observed:
`synth_status 0x0`, `synth_revision 0x2`, `synth_xsdt 0x1`, `synth_esize 0x8`,
`synth_entries 0x1`, `synth_root` equal to the address the test wrote — the 32-bit
address ignored, as it must be.

The checks are then broken one at a time: a flipped 1.0 checksum gives
`0xFFFFFFFFFFFFFFFF` (`GEO_E_INVAL`), and so does a flipped extended checksum with
the 1.0 sum left intact, which is the only way to know the second sum runs at all.
Parsing address zero also returns `GEO_E_INVAL`, since the signature is not there.

## F-037 — `acpi_madt_foreach`

F-036 produced a validated root table and the accessors to walk it. This unit is the
walk that matters: the MADT is the only table the kernel reads entry by entry, and it
is where the machine states three things the kernel needs — how many local units it
has, where the I/O unit sits, and which ISA lines are not their own GSI. Until now
F-035 applied an override table that nothing filled.

`acpi_madt_foreach(acpi_entry_cb_t cb, void *user)` finds the table by signature in
the root table (the XSDT carries eight-byte addresses, the RSDT four, and the width is
read from what F-036 resolved rather than assumed), validates its checksum, and then
walks entries from offset 44:

- three types are kept — 0 local unit, 1 I/O unit, 2 override — and everything else is
  stepped over by its own length, never by its contents;
- every entry carries its length, so a zero length or one that would step past the
  table ends the walk. Guessing there would be reading memory the table does not own;
- the callback receives a pointer into the direct map, valid for the call only, and is
  never called for a type the kernel does not keep.

No MADT, no root pointer parsed, no callback: returns silently. A machine with one CPU
and an identity IRQ map is what the kernel already assumes, so the absence is not an
error. `acpi_madt_lapic_addr` exposes the header's local unit address for the same
reason F-030 needs it.

### What the demo shows

Seven callbacks on this machine: one local unit, one I/O unit, five overrides. The
entries carry `apic_id 0` with flags `0x1`, `ioapic_id 0` at `0xFEC00000` with GSI base
`0x0`, and the local unit address is `0xFEE00000`, table length `0x78`.

An iterator that kept every entry would produce the same seven counts only if the
table had nothing else. It does: the demo therefore walks the same table a second time,
here in assembly, with no filter, and counts every entry by type. Observed: 8 entries
total, 1 of type 0, 1 of type 1, 5 of type 2, and one of type 4 — the NMI source —
which the kernel never sees. The control's per-type counts equal the callback counts
exactly, which is what proves the offsets and lengths the iterator used are the
table's, and the difference of one is what proves the filter runs.

The first override reads bus 0, source 0, GSI 2: IRQ 0 is not its own GSI on this
machine. That is the entry F-035 has been waiting for.

## F-038 — `panic`

The end of the line. Every unit so far could report a failure by returning a status;
this one is what happens when returning is not possible or not useful, and its contract
is one word long: it does not come back.

`panic(const char *msg)` in `kernel_main.c`, declared `noreturn` in the header as well
as the definition, does five things in the order the reference sheet fixes:

- `cli` first. A handler taken here would run on a kernel whose invariants are already
  gone, and might never return to the print that explains why;
- the message, printed as given; a null message is not an error and is reported as
  `(none)` rather than being skipped silently;
- three live registers — the return address (the caller, which is the site), the stack
  pointer, and `CR3`. There is no frame: a panic is not an interrupt, so nothing saved
  the caller's registers, and inventing a dump of values that belong to the printing
  code would be worse than three honest ones. `CR2` is deliberately absent: it holds
  the last page fault address and is stale for every other cause;
- the trace ring, through `serial_panic_dump`, oldest byte first. The ring is empty
  until F-039 writes into it, and dumping an empty ring is still the right order: the
  call belongs here, not after the ring exists;
- `hlt` in a loop. Not a jump to itself: the CPU sleeps between iterations, so a
  machine left in this state draws nothing it does not need, and a stray NMI wakes it
  into the loop rather than past it.

Everything it touches is legal in a dying kernel — the polling serial writer, no
allocation, no lock, no formatter, no call that could fault on the same cause twice.

`boot_stop` and `geos_assert_fail` are left as they are: both are called on paths that
every demo build reaches (the boot sequence stops on the first unimplemented step), so
routing them into the panic would print the banner in every test. The wiring belongs to
F-039, when the ring that the panic dumps actually has something in it.

### What the demo shows

`before_panic`, then `panic("demo panic message")`, then a line that would only print
if the call returned. Observed on the wire: the banner once, `message demo panic
message`, `rip 0xffffffff801019ee` (the caller, in the kernel window), `rsp
0xffffffff80112fd0`, `cr3 0x113000`, no `after_panic`, and QEMU still running when the
30 s timeout fires — a parked CPU looks exactly like that from outside.

The second build passes a null pointer: `message (none)`, and the same absence of the
line behind the call.

## F-039 — `log_push`

The ring has existed since the storage was declared and `serial_panic_dump` has been
able to read it since F-018, but nothing had ever written to it: every panic dumped an
empty ring, and that was the honest state of the tree. This unit is the writing half.

`log_push(const char *msg)` appends the bytes of a message and returns how many it
stored:

- a null message writes nothing and the null is tested before the first byte, because
  this is called from paths that are already in trouble;
- one byte at a time, indexed by `head & (LOG_RING_SIZE - 1)`. Not a block copy: a
  message longer than the space left is not one contiguous write, and the mask is the
  reason the size is a power of two, asserted once in the header;
- no lock, by contract: one writer per CPU. On one CPU that is trivially true; on many,
  the head belongs to the writer and the ring is per CPU;
- the head is published **once, after the bytes**. That order is the whole correctness
  argument: a reader that snapshots the head and copies backwards can only see bytes
  that were already written. Publishing first would let a dump promise a message whose
  last bytes are still in flight.

Old bytes are overwritten rather than the ring being shifted, and the head keeps
counting past the ring size rather than restarting.

### What the demo shows

Two lines pushed, dumped: `first line` and `second line` in order, `head1 0x19` (25
bytes) and `wrote1 0x19` — the return value is the count of bytes stored.

Then exactly one ring's worth, 65536 bytes of `W`, in a single call: `wrote2 0x10000`,
`head2 0x10019`. The dump that follows is 65536 bytes long, one single line, all of it
the filler — and the oldest line appears exactly once in the whole capture, at the spot
where it was first printed. That is the overwrite proved from the reader's side: what
the ring no longer holds cannot be dumped, and what it does hold is what was written
last.

## F-040 — `pmm_init`

New files:

- `kernel/mm/include/multiboot2.h` — the block GRUB2 hands over: header, `mb2_tag_t`,
  the memory map tag (type 6) and its 24-byte entries, the module tag (type 9), each
  packed with a static assertion on its size. The opaque `struct mb2_info` of
  `kernel_main.h` is given its shape here, so this is also where `mb2_info_t` comes
  from.
- `kernel/mm/include/pmm.h` — `PAGE_SIZE`, `PMM_MAX_PHYS`/`PMM_MAX_FRAMES`,
  `page_entry_t`, `pmm_state_t` exactly as §2 gives it, `g_pmm`, and `pmm_init`.
- `kernel/mm/pmm.c` — the bitmap, `PMM_MAX_FRAMES / 64` words of it, in `.bss`.
- `boot/asm/demo_pmm.asm` — the demo: builds the bitmap, then reads bits back by frame
  number and recounts the whole table in assembly.

Changed:

- `Makefile` — `-Ikernel/mm/include`, and the `PMM_DEMO` build variant.
- `boot/asm/boot.asm` — the information block is copied to `0x70000` before the page
  tables are built, and `EDI` is set from that copy before `enable_long_mode`.
- `boot/asm/kernel_entry.asm` — `kernel_boot_info` is published unconditionally, from
  the argument it receives.
- `boot/linker.ld` — `kernel_start` and `kernel_end`, so `pmm_init` can reserve the
  image without hardcoding its extent.
- `tests/unit_test.sh` — `unit_f040`, 18 checks.

Contract notes:

- The order is the design: everything taken, then released. Releasing first and then
  reserving fails open — one forgotten structure and the allocator hands the same frame
  out twice. Failing closed costs memory and nothing else.
- Only `type 1` entries are released, and only between their frame-aligned ends: a
  frame with one byte of firmware in it is not a frame the allocator may use.
- Frame zero is taken after the release, because `0` is the error return of every
  allocator in the kernel.
- `first_usable` and `last_usable` are read off the finished bitmap, not off the map:
  after the reservations, "where memory is" and "what is left of it" are different
  answers. Both are frames that can actually be handed out.
- The bitmap is sized from the highest `type 1` address, not the highest address
  mentioned: the firmware window just under 4 GiB would multiply it by eight for
  nothing. More than `PMM_MAX_PHYS` is `GEO_E_INVAL`, not a truncation.
- `pmm_init` refuses rather than faults: no block, a size smaller than the header, no
  map, a tag that runs past the end of the block, an entry stride that does not divide
  the tag, no available memory at all, more memory than the bitmap describes.
- The relocations in `_start` are part of this unit because the block is unreadable
  without them. GRUB2 put it at `0x12a000`, which is `boot_pd_kernel`; the copy at
  `0x70000` is what the kernel reads, and `pmm_init` reserves it like any other
  structure it was handed.

## F-041 — `pmm_alloc_frame`

Changed:

- `kernel/mm/pmm.c` — `pmm_alloc_frame`, the state lock, and the word cursor.
  `pmm_init` now resets the cursor.
- `kernel/mm/include/pmm.h` — the declaration, with the two facts a caller must know:
  the frame comes back taken, and `0` is never a frame.
- `boot/asm/demo_alloc.asm` — new demo: three allocations looked at one by one, then
  the whole bitmap drained.
- `Makefile` — the `ALLOC_DEMO` build variant; `boot/asm/kernel_entry.asm` — its call.
- `tests/unit_test.sh` — `unit_f041`, 13 checks.

Contract notes:

- One bit scan per word on the inverted bitmap: `bsf` gives the lowest set bit, so
  inverting turns "lowest free frame" into the instruction's own definition. A word
  that is full is skipped by a single compare, not by sixty four tests. GCC emits
  `tzcnt`, which is `bsf` with a redundant `F3` prefix on a CPU without BMI1 — the same
  instruction, and the operand here is never zero.
- The search and the mark are one critical section: two CPUs asking at the same time
  must never receive the same frame, so the lock is taken before the first bitmap read
  and released after the bit is set and `free_count` decremented.
- Exhaustion is `0`, the same value every caller reads as failure, and `pmm_init` keeps
  frame zero taken for exactly that reason.
- `g_scan_word` is where the next search starts, in words. It only moves forward (F-043
  will pull it back) and it is deliberately not part of `pmm_state_t`: a wrong hint
  costs a scan, never a frame. Without it, filling the machine is quadratic because
  every call would restart at word zero over words that are already full.
- A frame index past `frame_count` ends the search rather than being returned: the bits
  beyond the map were never released, so this cannot happen, and if it ever did, the
  allocator stops instead of handing out memory no map describes.

## F-042 — `pmm_alloc_contiguous`

Changed:

- `kernel/mm/pmm.c` — `pmm_alloc_contiguous`, and the private `find_run` that looks
  for the run.
- `kernel/mm/include/pmm.h` — the declaration, with the two facts a device driver must
  know: the frames come back taken, and `0` means no run that long exists.
- `boot/asm/demo_contig.asm` — new demo: a four frame ring and a five hundred and
  twelve frame descriptor list, both verified at their ends and against the free count.
- `Makefile` — the `CONTIG_DEMO` build variant; `boot/asm/kernel_entry.asm` — its call.
- `tests/unit_test.sh` — `unit_f042`, 12 checks.

Contract notes:

- Lowest fit, not first fit from a hint: the first run long enough to satisfy the
  request, scanning from frame 1 upward. A device gets one address and a length; the
  only property the caller can check is that nothing inside the range is in use
  elsewhere, so the answer must be the same on every boot and every call order. A
  hint-driven search would be faster and non-deterministic, which is the wrong trade
  here — and the whole-word fast path already keeps large requests cheap.
- A zero sized request is `0` and is answered before the lock: no scan, no state, no
  lock traffic from a caller that asked for nothing.
- A request larger than `free_count` is refused by one compare, before the bitmap is
  read: it cannot be satisfied, and refusing it up front means it never walks the map
  to discover that.
- Whole words: a word with all sixty four frames free advances the run by the lesser
  of the word's remaining room and the frames still needed, in one compare. Without
  it, a two megabyte request would test a thousand and twenty four bits one at a time
  per word instead of stepping over them.
- The frames are marked inside the same critical section as the search. The search and
  the marking cannot be split: another CPU could take a frame in the middle of the run
  between the two, and the caller would be handed a range that is not free.
- A run that reaches `frame_count` before it is long enough is no run at all: the bits
  beyond the map were never released, so there is nothing to hand out there.

## F-043 — `pmm_free_frame`

Changed:

- `kernel/mm/pmm.c` — `pmm_free_frame`, and the pull-back of the scan hint.
- `kernel/mm/include/pmm.h` — the declaration, with the four promises it enforces.
- `boot/asm/demo_free.asm` — new demo: three frames taken, the middle one returned, the
  bit and the count read, and the returned frame asked for again.
- `boot/asm/demo_free_bad.asm` — new demo, the failing half: the same frame returned
  twice.
- `Makefile` — the `FREE_DEMO` and `FREE_BAD_DEMO` build variants; `boot/asm/kernel_entry.asm`
  — their calls.
- `tests/unit_test.sh` — `unit_f043`, 13 checks.

Contract notes:

- The four refusals are assertions, not error returns: zero, an address that is not
  frame aligned, an address past the end of the bitmap, and a frame that is not
  currently taken. Each one is a caller breaking the contract, and a driver that frees
  the wrong address has already lost the right to be believed about the rest of its
  work. Silently ignoring a misaligned address would hand the machine a page it never
  took; that is not a recoverable state.
- The double free is the interesting one, because the bitmap cannot see it: clearing a
  bit that is already clear looks exactly like a first free, and the only visible trace
  would be a `free_count` that is one too high, discovered an hour later as two owners
  of one page. So the check is the taken bit itself, read inside the lock: that is the
  only place it cannot change between the look and the clear.
- Alignment and range are checked before the lock, because they are properties of the
  argument, not of the state shared between CPUs.
- The scan hint is pulled back to the word of the returned frame when that word is
  below it. Freeing the frame that was just taken would otherwise push the hint to the
  end of the map, and a loop of take and free -- a page cache, a ring of buffer
  descriptors -- would pay a full scan per free.
- `free_count < frame_count` is asserted before the increment. Both counts are exact
  throughout `pmm_init`, so a free that would make everything free means the frame was
  not really taken, and the two counters are about to disagree with the map.

## F-044 — `pmm_reserve`

Changed:

- `kernel/mm/pmm.c` — `pmm_reserve`, published on top of the same bitmap primitives
  pmm_init uses.
- `kernel/mm/include/pmm.h` — the declaration and its two clamps.
- `boot/asm/demo_reserve.asm` — new demo: a three frame range, the same range again, an
  unaligned window, an empty range, a range past the map, and a range that would run off
  the end of it.
- `Makefile` — the `RESERVE_DEMO` build variant; `boot/asm/kernel_entry.asm` — its call.
- `tests/unit_test.sh` — `unit_f044`, 11 checks.

Contract notes:

- The count is decremented only for a frame that was free. Reserving an already reserved
  range is normal -- the image sits inside a type 1 hole, an MMIO window overlaps the
  firmware's -- and charging for it would make `free_count` a number that drifts below
  the truth, which shows up much later as an allocator that runs out with free frames
  in the map.
- No lock, and that is the contract, not an omission: `pmm_reserve` is boot only (row
  F-044 of the reference table is context B). pmm_init calls it before there is a second
  CPU to race with, and nothing reserves memory afterwards.
- Two silent clamps: a base past the end of the bitmap takes nothing, and a length that
  would run past the end is clamped to it. Both mean "there is nothing there to
  reserve", and neither is an error a caller can act on.
- The end of the range is computed as a subtraction from the ceiling of the map, not as
  `base + len`. A caller that passes a length large enough to wrap 64 bits would
  otherwise turn a reservation of the whole machine into a reservation of the frames
  just above `base`, and a driver's window would silently overlap the allocator.
- Whole frames, partial frames included: a frame holding one byte of a BAR is not a
  frame anyone may be handed, which is why this rounds outwards rather than inwards.
- `pmm_init` keeps its own private `reserve_range` for the boot path. The two do the same
  marking; they differ in that `pmm_init` recounts `free_count` from the finished bitmap
  at the end, so it has no use for a running count during the walk.

## F-045 - `vmm_init`

New files:

- `kernel/mm/vmm.h` - the two windows (`VMM_DIRECT_BASE`, `VMM_KERNEL_BASE`), their
  slots in the top level table, the page table entry bits this unit reads, the
  `VMM_CPU_*` feature mask, and `vmm_state_t` with the three fields the rest of the
  kernel reads.
- `kernel/mm/vmm.c` - `vmm_init`, with a private four level walk through the direct
  map and a private CPUID leaf 7 reader.
- `boot/asm/demo_vmm.asm` - the demo, `demo_vmm_run`, report at `demo_vmm_report`.
- `Makefile` - `ASFLAGS += $(if $(VMM_DEMO),-DVMM_DEMO)`.
- `boot/asm/kernel_entry.asm` - the `%ifdef VMM_DEMO` extern and call.

Changed:

- `tests/unit_test.sh` - `unit_f045`, 11 checks, including two QEMU runs, the second
  with `-cpu max` to exercise the path where SMEP and SMAP are reported.

Contract notes:

- The unit adopts `CR3` and never writes it: `read_cr3` is called, `write_cr3` is not.
- Both windows must be present and the direct map must start at physical frame zero,
  otherwise `GEO_E_NOMEM`. Nothing else is returned.
- Device pages get `PCD|PWT` on their leaf; the number settled is published in
  `g_vmm.uc_pages`.
- `CR0.WP` is set, `CR4.SMEP`/`SMAP`/`UMIP` set only where CPUID reports them. The
  mask is published so "absent" and "failed" stay distinguishable.
- The identity map of F-003 is kept, and nothing here would notice if it went.

## F-046 - `vmm_new_space`

Changed:

- `kernel/mm/vmm.h` - `MAX_ASID`, `address_space_t` with the sheet's five fields and
  the two byte pad that keeps `refcount` word aligned, and the declaration.
- `kernel/mm/vmm.c` - `vmm_new_space`, a two frame allocation, an asid counter under a
  spin lock, and the `_Static_assert` lines that pin the layout.
- `boot/asm/demo_space.asm` - new, `demo_space_run`, report at `demo_space_report`.
- `Makefile` - `ASFLAGS += $(if $(SPACE_DEMO),-DSPACE_DEMO)`.
- `boot/asm/kernel_entry.asm` - the `%ifdef SPACE_DEMO` extern and call.
- `boot/asm/demo_vmm.asm` - the 64 bit window bases and the frame mask moved into
  registers: `add r64, imm64` and `and r64, imm64` do not exist, and NASM had been
  truncating both to 32 bits with only a warning to show for it.
- `tests/unit_test.sh` - `unit_f046`, 10 checks, one QEMU run.

Contract notes:

- Two frames per space: the top level table and the descriptor. Nothing else is
  allocated, and nothing below the two kernel slots is created.
- The kernel slots are copied, so the direct map and the image are shared, not rebuilt.
- The identity map is deliberately not copied; the user half of a new table is zero.
- `asid` in `1..4095`, `refcount == 1`, `root_phys` four kilobyte aligned. `CR3` is not
  touched: creating a space is not installing one.

## F-047 - `vmm_destroy_space`

Changed:

- `kernel/mm/vmm.c` - `release_table`, `vmm_destroy_space`, an `asid` bit map with
  `take_asid` skipping taken tags, `release_asid`, and the published `g_asid_live`.
- `kernel/mm/vmm.h` - the declaration and `extern uint32_t g_asid_live`.
- `boot/asm/demo_destroy.asm` - new, `demo_destroy_run`, report at
  `demo_destroy_report`.
- `Makefile` - `ASFLAGS += $(if $(DESTROY_DEMO),-DDESTROY_DEMO)`.
- `boot/asm/kernel_entry.asm` - the `%ifdef DESTROY_DEMO` extern and call.
- `tests/unit_test.sh` - `unit_f047`, 9 checks, one QEMU run.

Contract notes:

- The count is decremented and tested first: a space another holder references is not
  freed, and the call returns without touching a table.
- At zero: every owned subtree, then the root, then the tag, then the descriptor. Slots
  256 and 511 are skipped by index, and a huge entry is skipped rather than freed.
- A null space is a no-op. The kernel's own space is excluded by an assertion before
  anything else happens.
- `CR3` is not touched: destroying a space is not switching away from it.

## F-049 - `vmm_map`

Changed:

- `abi/status.h` - `geo_bool_t` with `GEO_TRUE` and `GEO_FALSE`. The header already
  carried the status codes; the boolean a hardware flag maps onto is an ABI type, not a
  kernel one, because the engine will read the same answers.
- `kernel/mm/include/vmm.h` - `page_flags_t` and the eight `VMM_*` bits, `USER_ADDR_MAX`,
  `VMM_PTE_NX`, `vma_t`, the declarations of `vmm_flags_to_entry` and `vmm_map`, the
  `VMM_VMA_POOL` size of the region pool, and `extern uint32_t g_vma_live`.
- `kernel/mm/vmm.c` - `vmm_flags_to_entry`, the region pool (`vma_alloc`, `vma_release`,
  `vma_release_all`), `vma_probe`, `vma_insert`, `is_own_space`, `is_canonical` and
  `vmm_map`; `vmm_destroy_space` now releases the regions of the space before the frame
  that holds its descriptor goes back.
- `boot/asm/demo_map.asm` - new, `demo_map_run`, report at `demo_map_report`.
- `Makefile` - `ASFLAGS += $(if $(MAP_DEMO),-DMAP_DEMO)`.
- `boot/asm/kernel_entry.asm` - the `%ifdef MAP_DEMO` extern and call.
- `tests/unit_test.sh` - `unit_f049`, 11 checks, one QEMU run; `unit_f018` now polls
  the demo marker instead of sleeping a fixed nine seconds; `unit_f047` looks for the
  null test in the first fourteen instructions rather than the first two.
- `boot/asm/demo_*.asm` - twenty seven demo routines now keep `rsp` at a multiple of
  sixteen at every call, as the C ABI requires. Not a style sweep: F-036 was faulting
  on the first `movaps` of the callee's frame.

Contract notes:

- One call maps exactly one 4 KiB page. The physical and the virtual address must both
  be page aligned, the virtual one must be canonical and below `USER_ADDR_MAX`, and the
  space must not be the kernel's own: `vmm_map` takes a space to map *into*, and the
  kernel space is mapped by the boot tables before there is a call to make.
- The entry bits come from `vmm_flags_to_entry` and from nowhere else. No read means no
  entry at all, which is how `W` without `R` is refused; execute is what clears the no
  execute bit, so a page is non executable unless it was asked for. User pages are
  reached through pointer tables that carry `PRESENT|WRITE|USER`.
- The regions are a sorted, non overlapping list, one node per run of pages with the same
  rights: two neighbouring runs with identical rights merge into one node, which is what
  keeps a large mapping from costing a node per page. A refused call inserts nothing and
  writes no entry.
- `VMM_HUGE` is refused here: a 2 MiB or 1 GiB mapping is F-050, and silently ignoring
  the bit would map 4 KiB where the caller asked for two megabytes.
- The nodes come from a fixed pool of 64, taken and released through a bit map, because
  there is no heap until F-058. Exhaustion is `GEO_E_NOMEM` and leaves the tables as they
  were: the node is taken before the first table is built, so a call that cannot record
  its region cannot leave a page mapped and unrecorded either.
- A table frame allocated on the way down stays with the space if the walk fails later.
  It is empty, it is reachable from the root, and the next call reuses it; the space
  frees it with the rest when it is destroyed.

## F-048 - `vmm_alloc_asid`

Changed:

- `kernel/mm/vmm.c` - `vmm_alloc_asid`, the worn bit map, `flush_asid`, the published
  `g_asid_flush` and `g_asid_next`, `CR4_PCIDE`, and `INVPCID`/`PCID` detection in
  `cpu_features`. `take_asid` is now a name for `vmm_alloc_asid`.
- `kernel/mm/include/vmm.h` - the declaration, `VMM_CPU_INVPCID`, `VMM_CPU_PCID`, and
  `extern uint32_t g_asid_flush` / `extern asid_t g_asid_next`.
- `boot/asm/demo_asid.asm` - new, `demo_asid_run`, report at `demo_asid_report`.
- `Makefile` - `ASFLAGS += $(if $(ASID_DEMO),-DASID_DEMO)`.
- `boot/asm/kernel_entry.asm` - the `%ifdef ASID_DEMO` extern and call.
- `tests/unit_test.sh` - `unit_f048`, 10 checks, one QEMU run.

Contract notes:

- Tags ascend from the counter and wrap to one at `MAX_ASID`; zero is never handed out.
- A tag is never handed out twice while its space is alive: the used map is consulted
  after the counter lands, and taken tags are skipped.
- A recycled tag is purged before it leaves the allocator, by `INVPCID` type one when
  `PCID` and `INVPCID` are both available and `CR4.PCIDE` is set, by a `CR3` reload
  otherwise. A virgin tag is not purged, because there is nothing to purge.
- Both counters are published for the demo; nothing outside this unit writes them,
  except the demo's forced wrap.

## Test harness: local tree, kept variant objects, checksummed dumps

Three costs in the harness had nothing to do with the code under test. Measured on the
reference machine (Inspiron 7566, i5-6300HQ, WSL2, repository on the `A:` share, QEMU
without KVM):

- a demo variant took 10 s to build on the 9p share, 2.1 s on ext4, 0.2 s when nothing
  had changed;
- each of the 46 variant trees was wiped before its build, so every run paid the full
  compile again, 45 times over;
- two demos pushed 64 KiB through the emulated 16550, roughly 45 s each, and several
  tests then waited out a 120 s timeout on a machine that had already halted.

Changed:

- `tools/sync_tree.sh` mirrors the tree into a local directory and `tools/test_fast.sh`
  compiles and tests there, with the cross toolchain on `PATH`. Defaults are
  `$HOME/geos` and `$HOME/cross/bin`, overridable through `GEOS_BUILD` and `GEOS_CROSS`.
  `build/` is never copied: it belongs to the machine that compiles.
- `Makefile` emits `-MMD -MP` dependency files and includes them back, so a reused tree
  still rebuilds every object that included a changed header. Measured on one touched
  header: 0.5 s for the whole object set of a variant, against 2.1 s for a cold build.
- `tests/unit_test.sh` keeps each variant tree, one tree per variant, and
  `wipe()` removes it only when `GEOS_REBUILD_ALL=1`.
- `serial.c` grew a tap, closed by default and opened only by a demo: while open, the
  bytes that `serial_panic_dump` emits are folded into FNV-1a 64 in the guest instead of
  going to the port. The dump runs unchanged; what changes is the destination. The short
  case still goes out on the wire in both demos, and F-016/F-017 keep the port itself
  under test.
- `qemu_until()` runs a demo until its last known line appears and then stops the process,
  so the budget bounds a hang instead of pricing every run at the timeout.

Effect, per unit, wall clock: F-018 60 s to 3 s, F-039 250 s to 2 s, F-049 122 s to 2 s.
The dependency on `python3` is optional and only sharpens the two checksum tests: without
it they compare against the recorded constants instead of recomputing them.

Contract notes:

- F-016 used to find the LSR.5 poll inside `serial_write` because -O2 inlined
  `serial_put_byte` into it. The tap made that function too big to inline, so the check
  now reads both bodies and passes on whichever one holds the poll.

## Test harness: every demo run stops when the demo stops

`qemu_until()` already watched for a known last line, but only three units used it. The
other twenty-one demo runs still paid a blind `timeout`, 120 s in ten of them, after a
machine that had already halted. They now go through the helper:

- The last line each demo writes was read out of its assembly (`tags.py`), and each run
  is watched for it with `grep -qE` every 50 ms.
- Three runs have no last line: the F-038 panic demo, its null-message twin, and the
  F-043 assertion demo. They park the CPU, so the helper takes `-` as marker and stops
  the run once the capture has been silent for 1.5 s, which is what a parked CPU looks
  like from outside.
- The helper now answers 0 when QEMU exited by itself and 2 when it had to stop it. That
  distinction is a real one: F-038 asserted `rc -eq 124` to mean "the machine never
  left", and with the helper the same statement is `rc -eq 2`.

Effect, eighteen units (F-030 to F-038, F-040 to F-048) in 76 s of wall clock, against
1720 s of budget alone before. The remaining blind waits are the ~30 interactive monitor
blocks, each an 8 s boot allowance before `info registers` or `xp`; they are left alone
because the monitor and the guest share one pipe there and the allowance is the only
clock available.

Contract notes:

- `-serial file:` is added by the helper, so a call site must not pass `-serial` itself.
- The helper writes QEMU's own output to `$cap.qemu` instead of a per-unit log, so a
  failed run is diagnosed from the capture next to it.

## F-050: vmm_map_huge

`vmm_map_huge(space, virt, phys, flags, level)` maps one 2 MiB page (`level` 2) or one
1 GiB page (`level` 3) by stopping the walk one table short of where `vmm_map` writes.

- The level is gated: only two and three are accepted, anything else is `GEO_E_INVAL`
  rather than a rounded request.
- Both `virt` and `phys` are checked against the page size, so an unaligned physical
  frame cannot be stored with its low bits gone and map the neighbouring memory.
- `VMM_USER` is refused in v1: a 2 MiB user page needs an unmap that can halve it, and
  the table split for that is not written yet.
- Pointer tables the walk builds stay plain `present | write`; a huge entry met in the
  path is refused instead of replaced, because replacing it loses what it maps.
- The region list records the page at its own size, so a 4 KiB mapping inside a 2 MiB
  region is refused by the overlap probe before any table is touched.

Demo `boot/asm/demo_huge.asm`, variant `HUGE_DEMO=1`. Two pages in one space cost two
table frames -- one pointer table and one directory, the 1 GiB page sharing the pointer
table -- against three for a single 4 KiB page, and the space gives all four frames back
when destroyed. Read back through the direct map: `0x8000000020000083` for the 2 MiB
entry, `0x40000081` for the 1 GiB one, `0x3` for the pointer table entry.

Unit test: 11 checks, `tests/unit_test.sh F-050`, 5 s of wall clock.

## F-050: vmm_map_huge

`vmm_map_huge(space, virt, phys, flags, level)` maps one 2 MiB page (`level` 2) or one
1 GiB page (`level` 3) by stopping the walk one table short of where `vmm_map` writes.

- The level is gated: only two and three are accepted, anything else is `GEO_E_INVAL`
  rather than a rounded request.
- Both `virt` and `phys` are checked against the page size, so an unaligned physical
  frame cannot be stored with its low bits gone and map the neighbouring memory.
- `VMM_USER` is refused in v1: a 2 MiB user page needs an unmap that can halve it, and
  the table split for that is not written yet.
- Pointer tables the walk builds stay plain `present | write`; a huge entry met in the
  path is refused instead of replaced, because replacing it loses what it maps.
- The region list records the page at its own size, so a 4 KiB mapping inside a 2 MiB
  region is refused by the overlap probe before any table is touched.

Demo `boot/asm/demo_huge.asm`, variant `HUGE_DEMO=1`. Two pages in one space cost two
table frames -- one pointer table and one directory, the 1 GiB page sharing the pointer
table -- against three for a single 4 KiB page, and the space gives all four frames back
when destroyed. Read back through the direct map: `0x8000000020000083` for the 2 MiB
entry, `0x40000081` for the 1 GiB one, `0x3` for the pointer table entry.

Unit test: 11 checks, `tests/unit_test.sh F-050`, 5 s of wall clock.
## Naming alignment with the reference sheet

The sheet was read in full, §0 to §8, before this pass instead of at the two or three
lines a unit needs, because the point was to find the names no unit had reached yet.
What came out of it was a rename with no logic behind it, plus two definitions the
sheet has and the code had been writing out by hand.

Renamed: the page table bits `VMM_PTE_*` to `PG_PRESENT`, `PG_RW`, `PG_USER`,
`PG_PWT`, `PG_PCD`, `PG_ACCESSED`, `PG_DIRTY`, `PG_HUGE`, `PG_GLOBAL`, `PG_PAT`,
`PG_NX` and `PG_ADDR_MASK`; `VMM_ENTRIES` to `PML4E_COUNT`; `VMM_DIRECT_BASE` and
`VMM_KERNEL_BASE` to `DIRECT_MAP_BASE` and `KERNEL_BASE`; the walk helper `table_at`
to `phys_to_virt`, which is the name §4 gives the translation it performs; the tag
counter `g_asid_next` to `g_next_asid` (§7). Four files plus one `readelf` in the
harness, 106 occurrences, nothing else moved.

Added: `HUGE_2M` and `HUGE_1G` (§3.3), now the source of the size and the alignment
mask in `vmm_map_huge` where two shifts stood, with a static assertion tying each to
the bit the walk shifts by; `PG_PAT_PDE`, the same pattern selector at bit 12 of a
huge leaf, which the sheet states in the same row as `PG_PAT`; and `g_kernel_space`
(§7), the address space the kernel itself runs on, filled by `vmm_init` from the
tables it adopted with tag zero and reference one. `is_own_space` tests the
descriptor before the root comparisons it had, so the one place that decides "this is
the kernel's space, refuse" now says so in one word.

Not renamed on purpose: the `MSR_*` numbers and `PAT_*` values that only `syscall_init`
(F-082) and the pattern table path use, `cpu.h` holding a register only once a unit
reads it; the `VEC_*` table, a driver's business; `PAGE_SIZE`, already the sheet's
value in `pmm.h`; the three `DIRECT_MAP_BASE` copies inside `lapic.c`, `ioapic.c` and
`acpi.c`, which were already spelled that way and want one shared memory-map header,
not a rename; and `geo_bool_t` against the sheet's `geos_bool_t`, an ABI decision.

Verified: `make iso` clean, F-045 to F-051 re-run green, and no occurrence of an old
name left under `kernel/`, `boot/` or `tests/`.

## F-052, a run of pages

`vmm_map_range` takes the `map_request_t` of the sheet section 2.2 -- 32 bytes, four
fields, the last word declared rather than implied -- and maps the whole run in one
call. `pages` counts 4 KiB pages whatever the leaves end up being, and zero is refused
first: a loop over nothing that returns `GEO_OK` is how a caller whose length never got
set starts mapping at address zero.

The size decision is per chunk. With `VMM_HUGE` in the request flags, every 2 MiB whose
virtual and physical addresses both start on a 2 MiB boundary and that has a whole leaf
of pages left goes through `vmm_map_huge` level two; the head and the tail that do not
fit stay `vmm_map`, one page each. The hint is stripped before either callee sees it,
since F-049 refuses it outright. A `VMM_USER` request ignores the hint altogether:
F-050 will not build a user leaf in v1, and a run that is 4 KiB everywhere is a range
the caller can reason about.

Errors are the callees', unchanged, and a failure part way leaves the pages before it
mapped. That is the honest state of the module: the undo is `vmm_unmap` (F-053), and
writing a rollback loop here without it would be a second unmap, written quickly.

The demo (`MAPRANGE_DEMO=1`) proves the boundary rather than the middle. Three pages,
then the fourth leaf read back as zero; 512 pages becoming one entry reading
`0x8000000000400083`; 514 pages becoming a leaf, a page table and two tail pages with
the leaf past the run empty again; and the region list the two runs left behind -- two
regions, the second ending at `0x602000`, which is the last byte the request asked for.
Four refusals follow (empty run, missing request, unaligned base, the kernel's own
space), then the frames: six above the empty machine, four of them the tables, zero net
after destruction, and the region pool back to zero nodes.

Ten checks, one build, one run: F-052 is green, and F-045 to F-052 were re-run together
afterwards -- 82 checks, all green.

## F-053, unmapping a run

The inverse of F-052, in two passes. The first walks every page in the request: a page
that is not there returns `GEO_E_FAULT` with nothing written, because a range half
unmapped leaves the caller holding a region it cannot name, and a page under a 2 MiB
leaf returns `GEO_E_INVAL` -- clearing the leaf would unmap 511 pages nobody asked
about, and splitting it is a walk this unit does not do. The second pass clears the
entries, drops the translation of each page when the space is the one in CR3, and cuts
the range out of the region list.

`vma_trim` is the list half: whole regions removed, a head trimmed, a tail trimmed, and
a run that sits inside one region, which is the only shape that needs a node. That node
comes from the pool before the first entry is cleared, so a full pool cannot leave the
tables and the list disagreeing.

`entry_to_flags` came with it, as section 4 and the ordering rule of section 8 ask:
present is `VMM_READ`, no no-execute bit is `VMM_EXEC`, and a not present entry is no
rights at all -- which is what makes "is this mapped" one call. `VMM_MMIO` and `VMM_WC`
are not recoverable from the bits and the comment says so instead of guessing.

The demo maps eight pages as one run and then cuts them apart: two from the middle
(`mid 0x0`, `nodes1 0x2`, `r1 0x10000 0x12000`, `r2 0x14000 0x18000`, the leaf at
`0x12000` zero and the one at `0x14000` still `0x8000000000204003`), one off the head
(`h1_start 0x11000`), four off the tail (`nodes3 0x1`, `t1 0x11000 0x12000`) and the
last page (`nodes4 0x0`). The refusals separate the sheet's fault from the file's
argument errors: `zero` and `own` and `unaligned` are `-1`, `fault` is
`0xfffffffffffffffd`. The frames stay at five through all of it and return to zero only
when the space is destroyed, which is the point of leaving empty tables where they are.

Eleven checks, one build, one run; F-045 to F-053 re-run together afterwards, 93 checks
green.

## F-054, switching address spaces

The unit is four instructions long in the happy case and took ten times that much work to
make true. `vmm_switch` takes a space, writes its root into CR3 with the tag in the low
twelve bits, reads back what CR3 held on the way in and -- when what it is leaving carried
a tag -- purges that tag before the switch, because a stale translation from the space we
just abandoned is still a live entry in a TLB that is shared by everything running under
the same root. The two obligations are in the header rather than in the code: preemption
must be off across the write, and the space must outlive the switch. PCIDE is set in CR4
before the first tagged root goes in, never after, or the tag bits of the write are a
reserved-bit fault on a machine that has no PCIDs to spend them on.

The demo is what found the real problem. It built, it booted, and the serial port stayed
silent for the whole run: `-d int` showed a `#PF` with `v=0e`, `IP` inside `vmm_switch`
and `CR2 = 0x167060`, the address of `g_kernel_desc`. The disassembly explained it.
`vmm_init` compiled `movq $0x167060, g_kernel_space(%rip)` -- the image was linked at one
mebibyte and built with `-mcmodel=kernel`, so every symbol had two addresses, the load
address and the window one, and the store took the low form. `vmm_new_space` copies slot
256 and not slot 0, so after the first process switch there was nothing at `0x167060` any
more and `vmm_switch(g_kernel_space)` walked into an unmapped page. That was a defect of
the kernel and not of the demo: any second process would have found it.

Two ways out were argued and dropped. `-mcmodel=small` or `large` only moves the problem:
every pointer would agree, all of them would be low, and the higher half would stop being
where the kernel lives. Copying slot 0 into every new space would work until it does not:
it hands each ring 3 space a mapping of physical memory including the kernel image, which
is both the isolation the design banks on and a direct collision with the user region at
`0x40000`. The third option was taken: link the image where it is compiled to run.

`boot/linker.ld` now has two halves. The low one, starting at one mebibyte, holds
`.boot`, `.bootrodata`, `.bootdata` and `.bootbss` -- the multiboot header, `_start`, the
four tables, the 32 bit GDT copy and the boot stack, everything the BIOS and the 32 bit
trampoline touch before the window exists -- and is read-only in the image. The high half
starts at `KERNEL_VIRT_BASE` and holds `.text`, `.rodata`, `.data` and `.bss`, all four
with `AT(ADDR(...) - KERNEL_VIRT_BASE)` load addresses, so the two `PT_LOAD` segments land
in low memory exactly where they landed before while every symbol in the code addresses
the window. `kernel_phys_start` and `kernel_phys_end` stay physical, which is why `pmm.c`
and the demo that drives it did not have to change; `kernel_start` and `kernel_end` stay
physical with them, and `kernel_virt_start` and `kernel_virt_end` were added for the
callers that want the other view.

Every assembly file that held a symbol which used to need `+ KERNEL_VIRT_BASE` lost the
addition, and every file that held data the 32 bit half reads had to say which half it
belongs to. `boot.asm` moved its stack and its code to the `.boot` sections. `paging.asm`
kept the page tables in `.boot.bss`, the two `dd` lists in `.boot.rodata` and the two code
stretches in `.boot.text`, and lost the `add rax, rcx` that used to lift `kernel_entry`
into the window -- the jump now lands on the window symbol directly, while the `add` on
`boot_stack_top` stays, because that stack is still low. `gdt.asm` keeps `gdt64` in
`.data`, where the C side can reach it at the window address, and emits a second copy in
`.boot.data` through a new `GDT_SHARED_ENTRIES` macro so the 32 bit `lgdt` has a physical
descriptor to point at; the two descriptors follow, `boot_gdt_pointer32` holding the low
copy and `boot_gdt_descriptor` the window one. `isr_stubs.asm` lost the same addition on
`idt64`, `kernel_entry.asm` lost it on the kernel stack and on `tss64`, and the two demos
that set up registers from symbol addresses lost it on theirs. Measured after the change:
entry at `0x100018`, `kernel_phys_start` at `0x100000`, `kernel_phys_end` at `0x169080`,
`kernel_virt_start` at `0xffffffff80100000`, `gdt64` at `0xffffffff80130198`, `boot_gdt32`
at `0x102000`, `boot_pml4` at `0x107000`, `idt64` at `0xffffffff80132000`, and two load
segments, the low one readable and the high one readable, writable and executable, with
the high one loading at `0x111000`.

The relink broke the harness in three systematic places, none of them the kernel's fault.
The monitor command `xp` reads physical memory only, and every symbol the tests asked for
had moved into the window, so seventy call sites had to become `x`, which walks the page
tables: at an identity address the answer is the same, at a window address it is the only
one that exists. `objdump --start-address` takes a decimal number, `$((0x$sym))` on a
value above two to the sixty third gives a negative one and objdump refuses it, so nine
sites became an explicit `--start-address=0x$sym --stop-address=0x...`. And objdump no
longer pads sixteen digit addresses with a leading space, which is what the `^ ` filter
under every disassembly was matching on, so nine filters became `^[0-9a-f]+:`.

Four assertions were reading through the old addresses too. F-021 subtracted two symbols
with `printf '%d'`, which overflows, and now subtracts the hex strings directly. F-023
looked for a positive displacement into a struct the compiler reaches with a negative
one, and now checks the offset inside the page. F-033 asked for a displacement ending in
`34`, which is what the low form looked like, and now masks the displacement with 4095,
which is what the window form means. F-018 polled a marker through `x` while the boot was
still loading its tables and read `Cannot access memory`, then took that for a value: it
now polls the physical address through `xp`, which is answerable at any time, and waits
for the exact marker instead of for anything non-zero.

Two real defects came out of the same regression. `signature_is_rsdp` in the ACPI driver
compared against a `static const char want[8]`, and gcc folded the loop into a displacement
computed as "window object plus index minus the direct map base" in 32 bits, which
overflowed and produced the non-canonical address `0xffff7fff80131040` and a `#GP`. It is
eight character constants now, with a comment saying why it cannot be an array. The same
file grew `ACPI_PHYS_LIMIT`, one gibibyte, because the direct map covers no more: the
signature test, both ends of `acpi_parse_rsdp` and every entry of `find_table` refuse an
address above it with `GEO_E_INVAL`, which turns a caller passing a kernel pointer into a
clean refusal instead of a page fault -- and the demo now passes physical addresses, as
the contract always said it should.

The demo itself prints sixteen keys. `status 0x0` for the switch to a fresh space,
`pcid 0x0 pcide 0x0 pge 0x0` from the CPU, `asid 0x1`, `root_ok 0x1`, `tag_ok 0x1` on the
root read back out of CR3, `probe 0x5a5a5a5a5a5a5a5a` for a page that exists only in the
new space, `shared 0x1` and `kback 0x1` for the kernel slots that survive the switch and
for coming home, `m1 0x0 u1 0x0 m2 0x0` for a mapping the kernel can make and ring 3
cannot, `stale 0xcafebabecafebabe` for a page written behind the back of a space and
`clean 0x1` for the purge that fixes it. The tagged path is not exercised: no CPU model
QEMU's TCG offers reports PCID, including `max`, so the demo reports zero and says so
instead of pretending.

Eight checks, one build, one run. The full suite was then run cold, from an empty build
directory, to prove the relink did not move anything underneath the fifty three units
before it: 497 checks, fifty four units, all green.
## F-055, dropping a run of translations

Fifty lines that mostly are not there. `vmm_invalidate` takes a base and a count and
drops what the processor remembers of them, in the space that is in CR3 -- and the sheet
gives it no error to report, so every way a caller can be wrong has to be absorbed
instead of refused. An unaligned base is pulled down to the start of its page and the
count grows by one, because the caller's first byte lives in that page and dropping it is
what was asked. A run that walks off the end of the canonical space stops at the edge:
the addresses past it cannot be named by any mapping, and INVPG faults on one. A base
that is already outside the canonical space returns without touching the processor. A
count of zero returns before anything else, and that is a real case rather than a
shrug -- the demo below reads a stale frame to prove it does nothing.

Two forms, as the sheet allows. One INVPG per page while the run is short, and past
`VMM_INVLPG_LIMIT` -- 32 pages, a number the sheet does not name because it is a property
of the machine and not of the interface -- one INVPCID that empties the whole tag. The
bulk form over invalidates: translations outside the range go too. That is invisible to
the caller, which asked for at least those pages to be dropped, and it is the reason the
wide form is only worth taking once the range is wide, since a purge walks whatever the
context had built up while a page by page pass touches exactly what was named.

The kernel's own tag is exempt. Tag zero holds the window and the direct map, and those
are precisely the translations whose rebuild cost is paid on every switch; purging them to
avoid thirty two INVPG would trade a bounded handful of cycles for the whole of the
kernel's working set. So the condition is two-fold -- a tag that is not zero and a
processor that has PCIDs at all -- and without the second there is nothing to name, since
with CR4.PCIDE clear bits 11:0 of CR3 are reserved and every entry lives in the untagged
context.

The demo had to make an invalidation necessary before it could observe one, so it rewrites
a leaf behind the processor's back: the space maps a page to a frame holding
`0x5a5a5a5a5a5a5a5a`, the demo walks its own tables through the direct map, and writes the
frame holding `0xcafebabecafebabe` into the same slot with no word to the processor. The
read after that returns the first tag -- `stale 0x5a5a5a5a5a5a5a5a` -- which is the
whole point: QEMU's TCG keeps the translation it already made, and only an invalidation
takes it away, so `fresh 0xcafebabecafebabe` after one page is the instruction working.

The rest of the run is the edges. `zero 0xcafebabecafebabe` is the leaf put back and a
count of zero asked for: the stale frame survives, which it would not if the zero path had
fallen through to the loop. `unal 0x5a5a5a5a5a5a5a5a` is the same page named from
`PROBE_VIRT + 0x10`, one byte inside it, and the page is dropped all the same.
`wrap_ok`, `nc_ok` and `bulk_ok` are three calls that must not fault -- a run starting at
`0xFFFFFFFFFFFFF000` for 4096 pages, a base at `0x0000800000000000` that no mapping can
name, and 300 pages from the probe, which is past the limit and, on a tag zero context,
takes the page by page path over nothing. `after` re-reads the page afterwards and finds
it where the last invalidation left it, and `clean 0x1` is the space destroyed with no
region node left behind.

Ten checks, one build, one run.

## F-056, a copy that expects to be interrupted

Every other copy in this kernel trusts both of its ends. `uaccess_copy_from` cannot,
because one end is an address a program supplied: it may name a page that was never
mapped, a page that belongs to another space, or an address in the kernel half that the
program has no business naming at all. A copy that trusted such an address would turn a bad
argument into a kernel page fault, and a kernel page fault taken from ring 0 with no handler
is a machine that stops answering.

The defence is in two layers, and the order matters. First the arithmetic, before a byte
moves: the base must not be zero, must not sit above `USER_ADDR_MAX`, and the length must
not exceed what is left of the user half. That last check is written as a subtraction
rather than as `base + len <= USER_ADDR_MAX`, because `base + len` is exactly the addition
that wraps -- a large enough length carries the sum below the top and a naive test passes a
range that names the kernel window. With the base already known to be under the limit,
`len > USER_ADDR_MAX - base` cannot wrap itself, and it refuses both the range that leaves
the user half and the one that leaves the address space.

What the arithmetic cannot prove is whether the range is backed. So the second layer is a
copy written to take the fault it cannot rule out. The copy is one `REP MOVSB`, and that is
a choice about observability rather than about speed: a fault is only recoverable if the
page fault path can recognise where it came from, and a loop written in C has one such
address per iteration, per optimisation level, per compiler version. One instruction has
one address -- `REP` leaves RIP on itself for every byte it repeats -- so the window the
copy publishes is as wide as the instruction. Three labels and one table row: `begin` and
`done` bracket the instruction, `fixup` is what a fault inside the window resumes at, and
`uaccess_pf_recover` compares the faulting RIP against that half open range.

The dispatcher calls the recovery before it parks the machine, and a recovery is a RIP
write into the frame the interrupt return will read: the copy resumes at its fixup, the
fixup answers one, the C wrapper closes the window with `CLAC` and hands `GEO_E_FAULT` back
to its caller. Nothing is unwound -- the bytes before the fault have already landed in the
destination, and the sheet asks this unit for a status, not for a transaction. A page fault
from anywhere else, including from the same instruction pair reached some other way, is
still a panic; the neighbours prove it, since F-029's demo faults at `0x400000` and must
still die with `CR2` printed.

The window is the other half of sheet PC-04. With SMAP enabled the kernel may not touch a
user page at all unless AC is set, so the copy is bracketed by `STAC` and `CLAC` -- and
`CLAC` runs on the fault path too, because the fixup returns into the same C code that
opened the window. Leaving AC set would be the quiet version of the bug this unit exists to
prevent: every later read in the kernel would carry the permission this unit asks for one
copy at a time. Both instructions are gated on the feature the processor reported at
`vmm_init`, since executing `STAC` where SMAP does not exist is an invalid opcode and, on
such a machine, the flag it sets means nothing.

The demo maps one page at a user address in a space of its own and runs both directions
against the three kinds of address that matter. `from 0x0`, `val 0x1122334455667788` is the
copy that works. `hole 0xfffffffd` is a page with nothing under it, `cross 0xfffffffd` is a
range that starts four bytes inside the mapped page and runs four bytes into the next one --
the boundary case the arithmetic cannot see and the fixup is for. `zero 0x0` is a length of
zero asked about the empty page: no address is examined at all. `inval 0xffffffff` and
`wrap 0xffffffff` are the two ranges refused before the processor is asked, the kernel
window as a source and `0x00007FFFFFFFFFFC` for eight bytes. The reverse direction repeats
the shape: `to 0x0` with `toval 0x99aabbccddeeff00`, read back through the direct map rather
than through the user address, so what is asserted is the frame the space maps and not the
page table that was just written; then `tohole 0xfffffffd` and `toinval 0xffffffff`.

The counters close the argument. `faults 0x3` is exactly the three recoveries, and
`copies 0x5` is exactly the calls that reached the processor -- the four refused ranges
never got that far, which is the difference between refusing a range and recovering from
one. A recovery that had swallowed a fault nobody asked for would show up as a count that
is too high rather than as a wrong status, which is why the number is printed at all.
`clean 0x1` is the space destroyed with no region node left behind.

Sixteen checks for the read direction, five for the write, one build and one run each.

## F-058, first fit out of an arena that seeds itself

Section 5.3 gives this allocator no initialisation function: the list has to exist before
anything can set it up. That is not an omission to work around, it is the shape of the
unit -- `kmalloc` seeds its single block on the first call, which is what lets an allocator
be available at the point in the boot order where the sheet needs it, before the heap could
be mapped anywhere at all.

The arena is a static array in the image and not frames taken from the PMM, for the reason
the whole unit exists: a request that can move a page table or take a lock cannot be made
from every place this allocator is called. Two hundred and fifty six kibibytes is the v1
arithmetic -- the thread stacks come from the frames directly, and what is left to allocate
is the small structures around them.

The block header is the entire bookkeeping, and its layout is one sentence of
trivial arithmetic that both this unit and F-059 depend on: a block starts eight bytes past
a sixteen byte boundary, every block size is a multiple of sixteen, so every payload starts
on sixteen. The eight comes from the header: twenty four bytes, the arena aligned to
sixteen, the first header therefore eight bytes in, its payload at thirty two. Three words
-- size, a free byte sitting in the padding the next word would have left anyway, and the
address of the next block -- for twenty four bytes exactly, which the header asserts at
compilation time rather than promising in a comment.

First fit, with the one condition a first fit needs to stay honest: the block is split only
when the tail can hold a header and one aligned payload. A smaller tail could never be
handed out, and cutting the block would turn usable memory into a hole no request can name.
The request is refused before it is rounded when it exceeds the whole arena, because
`size + 15` on a value near `UINT64_MAX` wraps, and a wrapped request would walk the list
asking for a block it could never be given. Zero bytes is refused for a different reason:
it names an allocation with no payload, and handing back a pointer to it would make a caller
that forgot to check its own size look correct.

The demo measures the invariant instead of restating it. `gap1 0x28` is forty bytes between
two payloads of sixteen bytes of request -- twenty four of header plus sixteen of payload --
and `sz3 0x20` is the size field of the third block, which is what seventeen bytes become
after the rounding. The second number had to be read out of the header rather than measured
as a gap, and finding that out cost a build: the distance between two payloads only ever
says how large the *earlier* block is, so a forty for the third request would have been
indistinguishable from a rounding that never happened. That is the kind of mistake an
allocator invites -- the state a caller can see is one step behind the decision that was
made -- and the demo now reads the decision.

The rest is the edges of the arena. `rw 0x123456789abcdef0` is a write into the payload and
the read back that proves the block is real memory. `zero 0x0` and `big 0x0` are the two
refusals of the first line, zero bytes and a gibibyte. Then the drain: sixty four bytes at a
time until the list answers nothing, `n 0xba1` blocks -- twenty nine hundred and seventy
seven, which is the arena divided by eighty eight with the last exact fit taken -- and
`after 0x0` proving that a dry arena stays dry instead of inventing a block. `clean 0x1`.

Ten checks, one build, one run.
## F-059, free is two merges, in one order

`kmalloc` with no `kfree` is a bump allocator with a list, and the arena would run dry at
the first request larger than the last one served. So the whole value of this unit is the
coalescing, and the header of the block has no backward link -- twenty four bytes, size and
a free byte and the successor -- because a backward link would cost eight bytes on every
block to save a walk on frees. The walk is the price of the compact header, and this unit
pays it: the predecessor is found by walking the list from the head until the block is
reached, which is also why freeing is the only operation in this allocator that is not
bounded by a constant.

The order of the two merges is the whole design. The successor is absorbed first, and only
then the predecessor. Done the other way round, freeing the middle of three free neighbours
would produce two blocks -- the predecessor absorbing the middle, the middle's successor
left orphaned as a separate block -- and a caller freeing a run in any order would defragment
nothing. Absorbing forward first means the predecessor has one larger block to take, and a
single free turns three into one. The size arithmetic is the same in both directions:
sixteen of header and the neighbour's payload, so ninety six bytes for three sixteenths of
payload, which is what the demo reads out of the first header.

Two refusals, and they are refusals rather than errors because the sheet gives this unit no
return value: a null pointer, and a block already free. The second matters more than it
looks. A double free that cleared the bit and merged again would add the same neighbour twice
into a neighbour's size, and the heap would be corrupt from then on with no call having
reported anything. Returning early costs one read of a byte and keeps the invariant. A
pointer that never came from this arena is not detected: validation would need a range check
that a caller with a wild pointer has already failed, and the sheet asks for none.

The demo is the merge read from the headers rather than the directory. Four neighbours of
sixteen bytes each at forty byte stride, then `kfree` on the first: `sz1 0x10` and `f1 0x1`,
the flag set, the size untouched, which is the case where the merge has nothing to do. Then
the third freed, then the second -- which now has a free successor and a free predecessor,
the one case that executes both branches. `sz2 0x60` is ninety six, and `link 0x1` is the
first block's successor being the fourth block's header, so the list skipped over the two
blocks that were absorbed rather than leaving them linked behind. `reuse 0x1` is the
reallocation of exactly ninety six bytes coming back at the address the run started at:
first fit only returns that address if the merged block really covers what the three frees
released, so the request is a proof that the size is not merely a well formed number.
`nul 0x1` is a null free leaving the fourth block taken, still sixteen bytes. And the last
two frees have to merge again through the tail of the arena: `whole 0x1` is a request of
260000 bytes succeeding, which no fragment could serve, so every block down to the eight
unused bytes at the end ended up in one. `clean 0x1`.

Eight checks, one build, one run. With this unit the memory section is complete: thirty
seven units from the frame allocator that reads the firmware map to an allocator that gives
the byte back, and the arena is one block again after every demo runs.
## F-060 to F-065, F-070 to F-072, the queue that decides and the ring that refuses

The scheduling section, up to but not including the switch. Two structures, nine
units, and three numbers in the sheet that cannot all be true.

The runqueue is sixty four heads and one bitmap, and the bitmap is not an
optimisation but the index: choosing what runs next is one `bsr` and a pointer
bump, which is the only shape that satisfies "the engine's frame budget decides
every choice". A list that becomes empty clears its bit inside the same critical
section that removed its last thread, so the bitmap can never promise a list with
nothing in it -- that is the invariant the whole structure rests on, and it is
what the demo measures rather than the trivial round trip: `bm 0xa0` for
priorities five and seven, `bm_mid 0x20` once the urgent one has been taken,
`bm_end 0x0` when the queue drains.

The order inside one priority is where the sheet contradicts itself. F-061 says
"insertion en tete de la priorite", F-062 pops the head, and F-067 puts the
running thread back. Read literally, that is a stack: the thread that just ran
returns to the head and is chosen again for ever, and every other thread of that
priority starves. F-065 promises a round robin, and a FIFO is the only ordering
that keeps the promise -- the head is the oldest, a push appends. So the push
appends, at the cost of a walk bounded by `MAX_THREADS`, which is sixty four.
That trade is written in the header, because the next person to read F-061 will
wonder why the code does the opposite of the sentence.

Three numbers of the sheet are arithmetically impossible, and the honest thing is
to say so in the file that asserts them rather than to quietly round:

- `thread_t` is given 128 bytes with the context at 48. The nine fields it lists
  need 144. The context stays at 48, where the sheet puts it twice and where
  `switch_to` needs it, and the two Ring 3 fields move behind the queue links, so
  the size is 144 -- rounded to 192 by the sheet's own 64-byte alignment. 128
  would require deleting two fields.
- `runqueue_t` is given 528 bytes, 64 byte aligned. Aligning an object to a line
  rounds its size to a multiple of that line, so 528 becomes 576; the field
  offsets (8, 520, 524) are the sheet's, and those are what the scheduler reads.
- `ring_queue_t` is given 64 bytes with `head` "aligned 64". A field cannot begin
  at offset 64 inside a 64-byte structure. The intent -- the producer's index and
  the consumer's index must not share a cache line, or every push invalidates the
  line the consumer polls -- is what is kept: `head` alone at 64, `tail` at 68,
  the object 128 bytes, a line pair of which the first line is read-mostly.

Sizes get decided by the compiler here, not by a comment, so all three are
`_Static_assert`s: `thread_t` 192, `runqueue_t` 576, `ring_queue_t` 128, plus
every field offset the two demos and the future assembly read.

The priority scale has the same problem in a different place. Section 3.8 gives
128 levels with `PRIO_IDLE 0`, `PRIO_NORMAL 96`, `PRIO_ENGINE 127`, then says v1
uses one `u64` of bitmap with `PRIO_ENGINE` at 63 -- and 96 and 127 do not fit in
sixty four bits. The structure settles it: sixty four levels. The two non-zero
levels follow the proportion the sheet's note implies, halved: `PRIO_NORMAL`
48, `PRIO_ENGINE` 63, `PRIO_IDLE` 0. The names are the sheet's; only the numbers
are reduced to what the bitmap can address.

`g_cpus_online` did not exist. Section 7 lists it, F-019 was supposed to fill it,
and nothing did -- which the scheduler made visible: a thread pinned to CPU 9 on a
machine that has only brought up CPU 0 was accepted by the queue, since 9 is a
legal array index, and would have sat there for ever. The fix is the one the
sheet already asked for: `cpu_local_init` raises a bit with `__atomic_fetch_or`,
and `scheduler_enqueue` adopts the caller's CPU when the bit is absent, correcting
the affinity field so the next enqueue needs no second guess. The demo caught it
with `cnt 0x3` where four threads had been queued; the assertion that would have
caught it without a demo is the one now in the test, `cnt 0x4`.

The idle thread is where F-059 gets its first real caller. `scheduler_init`
allocates the thread and then its sixteen kilobyte stack, and gives the thread
back when the stack cannot be had: a failure path that leaks is a failure path
that hides the second failure, and the arena is only two hundred and fifty six
kibibytes.

The ring is the interrupt-safe half: a producer that finds it full answers
`GEO_FALSE`, because inside a handler there is no one to wait for. The two
barriers are the correctness argument and nothing else is -- a payload written
before the release on `head`, a consumer that reads `head` with acquire, then the
mirror image on `tail`. The demo fills four slots, refuses the fifth
(`full 0x0`), empties half, refills past the end of the buffer, and then reads
everything back in order: `p3 0xa3`, `p4 0xa4`, `p5 0xb1`, `p6 0xb2`. A wrap that
loses or reorders an element is the only way that sequence can fail to appear.

Thirty nine checks over nine units, three demo images, no full suite -- the
module is not finished until F-069, so `all` waits for it.
## F-066 to F-069, the tick that only marks and the switch that is the whole scheduler

The scheduling module closes with the four units that actually move a CPU: a tick that
decides nothing, a yield that decides at once, the one function allowed to change thread,
and the counter that says whether it may happen at all.

**F-066 `scheduler_tick`.** Increments `g_ticks` first and unconditionally, because a tick is
a unit of time whether or not anything may be preempted for it, then decrements the running
thread's quantum and, at zero, does nothing but raise `CPU_FLAG_NEED_RESCHED`. EP-08 forbids
the switch here and the reason is mechanical: `switch_to` saves a context at the current
RSP, and inside an interrupt handler the current RSP is the handler's frame, so the context
saved would be a frame that stops existing on `iretq`. An engine thread (`priority >=
PRIO_ENGINE`) is not even counted: its frame is the deadline the rest of the kernel is
measured against.

`CPU_FLAG_NEED_RESCHED` did not exist. Section 3.4 names the flag but F-019 only ever wrote
BSP, ONLINE and IDLE, so the four bits now live together in `cpu_local.h`, in the order the
sheet gives them.

`g_ticks` needed an owner, and section 7 gives it a file: `kernel/sched/game_tick.c`, one
definition, deliberately not owned by the scheduler.

**F-067 `scheduler_yield`.** Puts the caller back at the end of its priority with a fresh
quantum and switches immediately. The idle thread is not put back: it is the answer to an
empty queue, never an entry in it, and requeueing it would make it compete with real work.

**F-068 `scheduler_switch`.** The five writes of PC-13, in the order of the sheet: `current`,
then `tss_set_rsp0`, then `cpu_local.kernel_rsp`, then the two `switch_to` makes itself. The
TSS comes before the switch and not after for a reason worth writing down: a Ring 3 entry
arriving between the two would push its frame onto the stack of the thread that is leaving.
The window holds four statements and no branch, and a unit test reads the source to check
exactly that, since the fault it prevents cannot be provoked from a demo that stays in Ring 0.

**F-069 `preempt_disable` / `preempt_enable`.** A counter, since nesting is normal. The
decrement that reaches zero honours a pending flag by yielding; an enable with the counter
already at zero is ignored rather than wrapped, because a wrap leaves the CPU unpreemptible
for the life of the machine.

**One correction to the sheet, for F-078.** `switch_to` writes the return address at `[rsp]`
and then pops it, so a hand-built context must start at `stack_top - 8`, not at `stack_top`:
starting at the top writes eight bytes past the end of the allocation before the `ret` brings
RSP back to the top, which is the empty-stack convention. `thread_create` will have to build
its first context that way. The demo does, and documents it at the store.

The demo, `demo_sched2.asm`, is the part that proves the handover really happens. It builds a
thread B with a stack and an entry point and nothing else, yields to it, and B hands the CPU
back to the idle thread; everything after the yield in the harness runs only because that
second switch returned. Thirteen values, all green on the first run:

`q1 0x1  ran 0x1  back_tid 0x0  b_state 0x3  tq 0x0  tf 0x8  gt 0x2  eq 0x5  ef 0x0  d2 0x2
e1 0x1  e0 0x0  clean 0x1`

Two harness mistakes worth keeping in mind, both caught by the demo itself: a trampoline
cannot read its thread through a callee-saved register, because the context it arrives with
was zeroed and `r12` is therefore null (the first version wrote `ZOMBIE` to address 4); and a
32-bit field read as `mov rax, [rax + 0]` picks up the neighbouring `state` in the upper half,
which is how `tid` came back as `0x100000000`.

**Fifteen checks, five / three / three / four.** The module is complete: the scheduler can be
ticked, yielded, switched and masked, and the whole suite is run against it (see the next
entry for the result).

Also in this block: `Makefile` gains the `SCHED_SWITCH_DEMO` define and
`kernel_entry.asm` the matching call; the demo is assembled into every image and harmless
when its define is absent, but the object must be rebuilt when the define changes, since
`make` does not track `ASFLAGS` in its dependencies.
### F-033's disassembly check, made to survive a relink

The full suite run after F-069 came back 599 pass and one failure, `F-033 the destination
is not read out of cpu_local`. The kernel was right and the test was wrong: it read the first
displacement of the form `-0x…(%rbx)` in `lapic_send_ipi` and required its low twelve bits to
equal 52, which only holds while the linker places `g_cpu_locals` at a page boundary.
`g_cpu_locals` is `aligned(64)`, not page aligned, and the code added since the last full run
moved it: the same instruction now reads `mov -0x7fec3f8c(%rbx),%edx`, where the printed
immediate folds the address of the table into a sign extended 32-bit displacement.

The check now resolves `g_cpu_locals` from the symbol table and compares the low 16 bits of
each displacement against `g_cpu_locals + 52`, which is what the assertion always meant:
`lapic_id` four bytes past `cpu_index`, reached through a base scaled by 64. It is a check
about an offset, and it no longer cares where the linker put the table.

Second full run: 600 checks, 0 failures, rc=0, about nine minutes with every variant image
already built.
## F-073 and F-074, the two questions asked before a byte becomes memory

The execution module opens with the cheapest checks and the ones that decide whether the
expensive ones are safe to make: is this an ELF this kernel can execute, and was it built
against this ABI.

**F-073 `elf_validate`.** The size is compared before the first field is read: a buffer
shorter than a header is not a header, and reading its fields would read whatever follows it
in memory. Then the four bytes of the magic, the class, the data encoding, the version, the
type, the machine, and finally the program header table, bounded in subtraction form --
`span > size - e_phoff` after `e_phoff > size` -- so no intermediate can wrap. `e_ehsize` and
`e_phentsize` are also checked against 64 and 56: a different entry size is not a layout to
support, it is a file built wrong, and this loader walks with these two numbers. Every
failure is `GEO_E_INVAL`; naming the field would only tell a producer of malformed files
which byte to change.

**F-074 `elf_read_abi_note`.** Walks the `PT_NOTE` segments, and inside each one walks the
notes, every advance bounded by that segment's `p_filesz` and nothing else. The note is
`namesz=5` -- four letters and the terminating NUL, which is what the ELF note convention
counts -- padded to eight, and the descriptor is a `geos_abi_note_t`. A foreign magic, a
pointer size other than eight, or an ABI version other than this kernel's are all
`GEO_E_ABI`: the file is well formed and must still not run. A binary with no note at all is
also `GEO_E_ABI`, because the note exists precisely to make "built by something that did not
know about this ABI" a visible case rather than a crash three frames deep.

**A signature to note for later.** The sheet gives F-074 no `size` parameter, so the only
thing that bounds the walk is the `p_filesz` of the segment that carries the note, and the
only thing that bounds *that* is `elf_validate` having been called on the same buffer first.
It is written into the header as a precondition instead of being papered over with an
invented parameter, but it is a signature that would be one word safer with a size in it, and
it is on the list of things to revisit if the sheet is ever revised.

**New files.** `abi/abi_version.h` (magic, version, pointer size, the 16-byte note),
`kernel/exec/include/elf_loader.h` (the three structures of section 2.3 with their static
asserts, the ELF constants, the two prototypes), `kernel/exec/elf_loader.c`.

**The demo is in C, not in assembly.** `kernel/exec/elf_demo.c` assembles one hand-built
ELF in a `.bss` buffer and then breaks one field at a time -- magic, class, machine, type,
size, phoff, phnum, then the note's magic, its version, its pointer size, and its absence --
restoring each field before the next case. Thirteen cases, and a real binary would only have
exercised one of them. It is also the first demo in this project written in C rather than
assembly: the object has to be built by hand either way, and C builds it without a
hand-assembled `db` soup.

Seventeen values, all green on the first run:

`ok 0x0  magic -1  class -1  machine -1  type -1  small -1  phoff -1  phnum -1  abi 0x0
ver 0x1  abimag -6  abiver -6  abptr -6  nonote -6  nulhdr -1  nulout -1  clean 0x1`

**Thirteen checks, seven and six.** Also: `Makefile` gains `ELF_DEMO` for both `CFLAGS` and
`ASFLAGS` (the assembly side was forgotten on the first attempt and the image booted with the
demo linked but never called -- the same trap as `SCHED_SWITCH_DEMO`, now twice), and
`kernel_entry.asm` the matching call.

## F-075 to F-081: a process, two threads, and one round trip

Seven units in one pass, because they could not be separated: a loader with nothing to load
into, a process with no threads, and four thread operations that are only meaningful together.
The order deviates from section 8 in exactly one place, deliberately and for a stated reason.

**`elf_load` (F-075).** Every `PT_LOAD` gets its own frames, file bytes are copied through
the direct map, `p_memsz` past `p_filesz` is zeroed, and the page carries `VMM_USER |
VMM_READ` plus `WRITE` or `EXEC` as the segment asks. A segment both writable and executable
is `GEO_E_INVAL` (ET-05): there is no third policy to pick, so the file is refused instead of
arbitrated. Then the user stack: 256 pages at `USER_STACK_TOP = 0x00007FFFFFF00000`, mapped
read-write and never executable, with the page below them left unmapped as a guard that costs
nothing and cannot be forgotten. A failure part way leaves its frames installed; the caller
destroys the space, which is the one answer that is never wrong, and doing better would have
meant distinguishing a frame that is mapped from one allocated for a page whose mapping then
failed.

**`process_create` / `process_exit` (F-076, F-077).** `process_t` is the sheet's 64 bytes,
with `entry` and `reserved[2]` declared so the count adds up. `create` registers the process
and takes one reference on its space; `exit` marks the state, wakes every blocked thread of
the process, clears the registry and releases the space. Waking the waiters before the space
goes is the whole point: a thread blocked on a process that no longer exists occupies a slot
of the runqueue nobody will reclaim. A thread with no process is not an error to end, so
every exit path can call it without asking who it is.

**`thread_create` (F-078).** A 16 KiB stack, a 512 byte FPU area aligned 64, and a context
with two words written. The initial RSP is `top - 16`, not the `top - 8` of F-068's note:
`switch_to` writes at `[rsp]` and then pops, so a C entry point -- entered as if through a
call -- needs RSP to land at `top - 8`, which is what a body expects. `-8` only works for a
hand written trampoline that never touches the stack. A user entry point is refused in v1:
the `iretq` trampoline that makes one arrives with F-082, and a user entry started before it
would fault on its first instruction. `stack_top` is kept in the signature and refused when
non-zero, because the stack belongs to the thread, and a block freed later must provably be
the block the thread ran on.

**`thread_exit` / `thread_block` / `thread_wake` (F-079 to F-081).** `exit` sets ZOMBIE and
calls `scheduler_switch(scheduler_pick_next())` -- never a yield, which would put the caller
back on the queue it is leaving -- then stops in a `cli; hlt` loop rather than returning into
a stack about to be reused. `block` asserts preemption is off, does its two writes (state,
queue) before switching, and returns only when something has woken it, which is what makes it
usable as a plain wait. `wake` asserts the thread is BLOCKED: waking a runnable thread
double-runs it and waking a zombie resurrects it.

**Two layout facts worth writing down.** A thread is on two lists at once -- its runqueue
through `next`, its process through a new `process_next` at offset 144 -- so `thread_t` gains
a sixteenth field: 152 bytes of fields, still 192 after the 64 byte rounding, and nothing
else moves. And `kmalloc` returns blocks eight bytes past a sixteen byte boundary, so a
`thread_t` is not 64 byte aligned whatever its type says; with the type claiming otherwise,
gcc merged two adjacent zero stores into a `movaps` on an address that is not aligned, and the
demo took a `#GP` inside `thread_create` before a first thread existed. The descriptor is now
allocated with slack and aligned by hand, with the raw block stored in the eight bytes just
below it, where a future reaper finds what to give back.

**The demo (`kernel/exec/exec_demo.c`, C, `EXEC_DEMO`).** It builds a three header image, loads
it, creates a process, then creates two threads and performs the round trip: the demo's own
execution is pointed at the first thread's descriptor, blocks on a wait queue, and switches to
the second; the second wakes the first and exits; the pick lands on the first, and the demo
continues *inside* `thread_block`. One key, `back`, is printed after that call and nothing but
a real context switch can make it appear. The demo runs on the boot stack and says so: the
saved context holds the boot stack rather than the one `thread_create` allocated, which costs
nothing here because no syscall in the demo reads `TSS.rsp0`.

Twenty-six values, green:

`load 0x0  entry 0x400000  rsp 0x7ffffff00000  code 0x4  data 0x8000000000000006
copied 0xa0  bss 0x0  guard 0x1  stack 0x7  proc 0x1  ptable 0x1  userrefused 0x1
threads 0x2  t1 0x1  t2 0x1  first 0x0  second 0x0  dequeue 0x1  before 0x0  woken 0x0
back 0x1  zombie 0x3  waited 0x0  ptableafter 0x0  spaces 0x1  clean 0x1`

**Thirty-seven checks across the seven units** (eight, four, five, six, four, five, five). `Makefile` gains `EXEC_DEMO` in both `CFLAGS`
and `ASFLAGS`, and `kernel_entry.asm` the call -- the third time this trap has been sprung,
which is why both lines were written before the first build this time.

**The deviation from the sheet's numbering:** F-077 (`process_exit`) runs after F-081, because
it wakes its blocked threads and therefore needs `thread_wake`. That is a dependency, not a
preference, and it is the only place where the implementation order and section 8 disagree.

## F-082 to F-087: the gate armed, filled, and crossed

Six functions, one subject: the path a Ring 3 call takes into the kernel and back. F-082 arms
it, F-083 gives it a table, F-084 is the dispatcher, and F-085 to F-087 are the three handlers
that need no device -- the reference call, the yield, and the exit.

**`abi/syscall_numbers.h`.** Twelve names: the ten calls of section 3.6 and `MAX_SYSCALL` at
sixteen. The four spare slots are deliberate -- adding a call becomes a row, not a resize --
and an unclaimed slot answers `GEO_E_NOSYS` rather than being invented. The numbers are ABI:
renumbering one is a change of `GEOS_ABI_VERSION`, which is what the loader refuses.

**F-082, `syscall_init`.** Five writes, each with its own failure mode if missing: STAR sends
SYSCALL into a code segment and SYSRET back to a Ring 3 one, LSTAR is where SYSCALL jumps,
FMASK keeps IF and DF from surviving the transition, EFER.SCE is what makes the instruction
exist at all, and KERNEL_GS_BASE is where the first `swapgs` lands. EFER is read and written
back rather than written whole, because a plain write clears LME and LMA and faults the next
instruction for a reason with no visible link to this line. The entry point is F-010's
`syscall_entry_asm`, declared `extern` here and nowhere else.

`syscall_init` registers no handler. That is the unit boundary: F-082 arms the gate, F-083
fills it, and the demo is what does the filling. A test asserts the absence.

STAR needs two selectors as a bitfield, in C. AR-07 keeps selector numbers in
`gdt_selectors.inc`, which no C file can include, so `gdt_tss.h` now carries
`GDT_SEL_KERNEL_CS` and `GDT_SEL_KERNEL_DS` with two static asserts tying them to the layout
the header already documents. It is a mirror, not a second source: the asserts make a
disagreement a build failure instead of a triple fault.

**F-083, `syscall_register`.** One new translation unit, `syscall_table.c`, holding
`g_syscall_table[MAX_SYSCALL]` and the writer. A number past the table is a `GEOS_ASSERT` and
then, for a build with assertions compiled out, an explicit refusal -- the guard exists so
that the failure mode is `GEO_E_BUSY` rather than a write past the array. A slot already taken
is `GEO_E_BUSY` and is the only refusal a caller sees, because two units claiming one number is
a link error that happens at boot. Boot context only, like the table itself: the gate reads it
without a lock on the strength of nothing writing it once the system is up.

**F-084, `syscall_dispatch`.** `*out` is zeroed first and unconditionally, because the assembly
loads RAX from that slot whatever the status is and a refused call must still leave a defined
word. Then a null frame or a null out is `GEO_E_FAULT`, a number past the table is
`GEO_E_NOSYS`, a null slot is `GEO_E_NOSYS`, and only then is the handler called. One load
into a local, so the value checked for null is the value called. No allocation, no lock: a gate
that could sleep would be a gate whose cost depends on its caller.

**F-085 to F-087.** `sys_null` returns `read_tsc()` and nothing else -- EP-02 measures the cost
of crossing, so the reference call measures the crossing. `sys_yield` calls `scheduler_yield`,
the same path a tick or a thread uses, and answers `GEO_OK` when there is nothing to give up.
`sys_exit` calls `thread_exit` and has no return statement at all: the frame belongs to a
thread that is stopping, so the kernel stack, the saved user RIP and the out slot are abandoned
where they are, and the trailing `cli; hlt` loop is what happens if `thread_exit` ever takes
one of its two refusals (no current thread, the idle thread) instead of switching.

`thread_exit` itself could not be marked `noreturn` for this: it has two legitimate `return`s,
which the compiler rejected the moment the attribute was added. The attribute stays on
`sys_exit` alone, where the contract does hold.

**The boot slot.** The eighth step of `kernel_main`'s table was a null waiting for this unit and
now holds it, through a small adapter: `syscall_init` returns `void` and the step contract is a
`geos_status_t`, and widening the table type to `void` would let any later step lose the
ability to report a failure. The name string is untouched, so EF-01's order still holds, and
F-014 and F-019 were rerun to say so.

**The demo (`kernel/arch/x86_64/syscall/syscall_demo.c`, C, `SYSCALL_UNIT_DEMO`).** Five MSRs
read back from the running machine, three numbers claimed and a fourth refused, a call
dispatched through the table, the four refusals, and then the round trip: the demo's own
execution is pointed at a thread descriptor, blocks on a wait queue, and switches to a thrower
that wakes it and leaves through `SYS_EXIT`. `back` is printed after `thread_block` returns,
and nothing but a real wake-and-switch can make it appear; `zombie 0x3` says the thread that
called the gate never came back.

Twenty-seven values, green:

`star 0x10000800000000  lstar 0x1  fmask 0x600  efer 0x1  kgs 0x1  regnull 0x0
regyield 0x0  regexit 0x0  regdup 0xfffffffffffffff9  table 0x1  call 0x0  value 0x1
nosys 0xfffffffffffffff6  zeroed 0x1  range 0xfffffffffffffff6  nframe 0xfffffffffffffffd
nout 0xfffffffffffffffd  yield 0x0  dequeue 0x1  before 0x0  woken 0x0  back 0x1
zombie 0x3  waited 0x0  ptable 0x0  clean 0x1`

**Forty-two checks across the six units** (ten, nine, ten, four, three, six). `Makefile` gains
`SYSCALL_UNIT_DEMO` in both `CFLAGS` and `ASFLAGS`, and `kernel_entry.asm` the call -- both
lines written before the first build, which is why this variant cost no build round trip. The
one correction the demo needed was `process_create(0)`: the registry refuses a null entry, so
the demo passes a real Ring 3 address it never uses.

## F-094 to F-099: the machine's own bus

Six functions that every later driver stands on: find a function, size its BARs, turn its
memory decoding on, and point its interrupts at a vector. Nothing here touches a device's
own registers, which is why the whole block is one file and one chain.

**`pci.h`.** `pci_bar_t` is the sheet's 24 bytes and is asserted. `pci_device_t` is not the
sheet's 96: `bar[6]` is six bars of 24, 144 bytes, so 96 was never arithmetically possible.
The six entries are what the hardware has and what section 5.6 enumerates over, so the bars
stayed and the device grew to 168 (164 of fields, rounded). The deviation is recorded the
same way `thread_t` 128 to 192 was.

**F-094, `pci_init`.** The sheet says it stores the base. It also maps the window, and the
reason is in what the other five do: they read configuration space, the direct map covers
RAM and not the MMIO hole the ECAM sits in, and the first read through the direct map took
a `#PF` with CR2 = 0xB0000000 — the address QEMU's q35 actually puts it at. So the unit that
owns the base owns the mapping: 256 MiB at `PCI_ECAM_VIRT = 0xFFFF900000000000`, uncached
(`vmm_map_mmio` with the write-combining flag clear), which is the memory type the PCIe
specification asks for and the one a cached window would silently violate. `g_pci_mcfg_base`
therefore holds the address the CPU uses, not the physical one, and the accessors add
nothing. A base of 0, or a window the address space already covers, leaves it closed and
every later unit refuses.

**F-095, `pci_enumerate`.** Bus 0..255, device 0..31, function 0..7, with function 0 read
first because the multi function bit in the header decides whether the other seven exist —
asking anyway gets 0xFFFF and reads as an empty slot on a single function device. Vendor
0xFFFF is nothing there and 0x0000 is a broken answer; neither is recorded. The registry is
emptied first: enumeration is a scan of the machine, not an append, and a second call
produces the same table. The sheet's 32 entries are the limit; a machine with more loses the
tail and the count says so.

**F-096, `pci_find_class`.** Linear over what was kept, class then subclass, first match
wins: a pair that appears twice is a machine where the choice needs a policy this function
does not have.

**F-097, `pci_bar_read`.** The probe the sheet describes, with the two details that make it
correct rather than merely written: memory decoding is cut for the duration and the command
register restored from the value read before it, because a BAR holding all ones is a function
claiming 4 GiB at an address it does not own, which on a real bus is a conflict and not a
probe. A register that reads back zero implements nothing and is refused rather than reported
as a zero sized BAR. A 64 bit register takes the next as its high half, and the entry that
follows is blanked so a driver walking six registers does not see one BAR twice.

The span cost one correction and the correction is worth writing down: a 16 MiB BAR first
came back as `0xFFFFFFFF01000000` because the complement was taken after widening to 64 bits.
A 32 bit register encodes a 32 bit span, so the complement wraps in 32 bits; the 64 bit case
complements over both halves. Both paths are now written separately rather than sharing one
expression that is right for one width only.

**F-098, `pci_enable_device`.** Memory and BusMaster together (ET-06), then a read-back: a
set bit that did not stick is a function that will not answer, and this is the place with a
device name in hand.

**F-099, `pci_msi_enable`.** Walks the capability chain from 0x34, bounded to 48 nodes
because the list is a linked list with no stated length and a corrupt one would loop inside
a kernel with interrupts off. Message address is the LAPIC window with `lapic_id` in bits
19:12, data is the vector, delivery mode and level are cleared, and the enable bit is written
last so the function cannot deliver to a half-written target. Three read-backs — address,
data, enable — because an MSI that looks programmed and delivers nowhere loses interrupts
silently. No MSI capability is `GEO_E_NODEV`, which is a different answer from I/O error.

**The demo (`kernel/drivers/io/pci_demo.c`, C, `PCI_DEMO`).** MCFG is not parsed yet — that
is an ACPI unit of its own — so the demo tries the two bases the firmware uses (0xB0000000
for q35, 0xE0000000 for the older layout) and keeps the first that names a real function,
which is the honest way to say it. Then: enumerate, enumerate again through a counting
callback, find the host bridge, refuse a pair that is absent, probe the display function's
first BAR, enable it, and wire MSI on the first function that offers one — with the negative
path asked of the host bridge, which never has one.

Seventeen values, green:

`base 0xffff900000000000  count 0x6  vendor0 0x8086  cb 0x6  again 0x6  find 0x1
absent 0x1  barbad 0xffffffffffffffff  vbase 0xfd000000  vsize 0x1000000  vmmio 0x1
enable 0x0  msi 0x1  msibus 0x0  msidev 0x2  msifunc 0x0  nomsi 0xfffffffffffffff7
clean 0x1`

**Thirty-one checks across the six units** (5, 5, 4, 6, 4, 7). `Makefile` gains `PCI_DEMO` in
both `CFLAGS` and `ASFLAGS`, `kernel_entry.asm` the call, both before the first build, so the
variant cost no extra build round trip. F-010, F-014 and F-019 rerun to prove the boot path
and the eight step table still hold.

## F-100 to F-101: the controller that answers

`ps2.c` takes the 8042 out of whatever state the firmware left it in, gives the keyboard a
vector of its own, and hands a scan code back through a ring the interrupt fills and nothing
else touches.

`ps2_init` (F-100) puts both device ports out of service, flushes the output buffer, reads the
configuration byte, sets the keyboard's interrupt bit and clears the clock-off bit -- the
inverted one, which is the failure that looks like a dead driver -- then registers the handler,
routes IRQ1 to `VEC_PS2`, raises `enabled`, and only then puts the keyboard port back in
service. Handler, then pin, then port: each step is what makes the next one safe, and the test
reads that order out of the source rather than trusting a comment.

`ps2_poll` (F-101) is straight line: a null output, then `head == tail`, then one byte and a
masked tail. The ring is the sheet's `buffer[8]`, which is eight slots and seven usable ones,
because `head == tail` already means empty and a count would be a fifth field the sheet does
not have.

The handler between the two units owns no number, and that is stated rather than glossed: the
sheet says the buffer is filled by IRQ 1/12 and names no function for the filling. It reads
exactly one byte per interrupt -- a second read would block or steal the next byte -- and drops
instead of waiting when the ring is full.

Sheet gap: section 3.5 names no vector for the keyboard, stopping at `VEC_AUDIO 0x43` and
jumping to the IPIs at `0x50`. `VEC_PS2 0x44` is the next free one. Recorded, not hidden, in
the same way as the structure sizes that did not add up.

The demo arms the I/O APIC and the local unit itself, since neither is a boot step of
`kernel_main` yet, and then manufactures a scan code with the controller's write-output
command: nobody is typing on that machine, and the byte still crosses the whole path -- 8042,
redirection entry, gate, dispatch, handler, ring -- which is what makes the key evidence of
the chain rather than of a function.

Nine values, green:

`size 0x10  enabled 0x1  empty 0x1  nullout 0x1  sc1 0x1c  empty2 0x1  drained 0x7
after 0x1  clean 0x1`

**Fifteen checks across the two units** (8, 7). `Makefile` gains `PS2_DEMO` in both `CFLAGS`
and `ASFLAGS` and `kernel_entry.asm` the call, both written before the first build. F-010,
F-014 and F-019 rerun to prove the boot path and the eight step table still hold.

## F-102 to F-106: the disk answers

`nvme.c` turns a discovered function into a working controller, stops it under command,
starts it again, lays out the admin queue, and hands it one command.

The order in `nvme_init` is the interface's, not a preference: memory decoding on, BAR0
mapped non cached, reset, queue, then enable -- because the write that sets `CC.EN` is the
write at which the controller fetches `ASQ` and `ACQ`. A controller enabled before its
queues exist fetches two physical addresses that mean nothing. `nvme_reset` clears `CC.EN`
and polls `CSTS.RDY` down, then masks every interrupt; `nvme_enable` writes `AQA`, `ASQ`,
`ACQ`, then `CC` with enable and both entry sizes, and polls the ready bit up. Every wait is
bounded and returns `GEO_E_TIMEOUT`, so a dead controller is a message rather than a hang.

`nvme_queue_init` allocates two contiguous runs, zeroes them through the direct map, keeps
both the physical and the virtual base, and starts the phase at one. `nvme_submit` stamps
the command id into bits 31:16 of `CDW0` from a wrapping counter, copies the entry, reaches
the compiler barrier, advances the tail and rings the doorbell -- one slot always free, a
full queue `GEO_E_BUSY`, never a wait.

Three things the sheet does not say, recorded in the header instead of hidden:

- section 3.7 names the submission doorbell and no completion bell; `NVME_DOORBELL_CQ` is
  the odd slot of the same pair, derived rather than invented.
- `INTMS`/`INTMC` are used by F-103 and named nowhere. `0x0C` and `0x10`.
- section 6.2's `GEOS_MMIO_*` macros and `GEOS_WMB` do not exist in the tree -- `pci.c`
  dereferences its window by hand for the same reason. The four accessors and the barrier
  are local to the driver, and they are exactly what a later `port.h` would replace.

`VEC_NVME` is deliberately **not** registered by F-102. The sheet lists it there, but the
handler it would install is F-108, and a vector with no handler is a panic; the registration
belongs to the unit that writes the handler. The controller's interrupt set stays masked
until then, and polling is the path this block verifies.

The variant needs a disk: `demo_run_nvme` attaches a 64 MiB sparse image as
`-device nvme,serial=deadbeef,drive=nvme0`, made once per build tree. Against no device the
demo prints `found 0x0` and stops, which is the honest answer for a machine with no disk.

Nineteen values, green:

`found 0x1  init 0x0  cap 0x4018200f0107ff  dstrd 0x0  depth 0x400  reset 0x0  rdy0 0x1
enable 0x0  rdy1 0x1  qid 0x0  phase 0x1  qalign 0x1  submit 0x0  cid 0x0  sqtail 0x1
submit2 0x0  cid2 0x1  subnull 0xffffffffffffffff  clean 0x1`

**Twenty-nine checks across the five units** (7, 5, 5, 5, 7). `Makefile` gains `NVME_DEMO` in
both `CFLAGS` and `ASFLAGS` and `kernel_entry.asm` the call. F-010, F-014 and F-019 rerun;
F-019 needed the default image rebuilt, because the module's objects moved
`g_cpu_locals` by a page and the test compares the two addresses it finds.

## F-107 to F-109: the disk answers

Three units, one discovery: a read is an I/O command, and the admin queue rejects it. The
QEMU controller answered `SC 0x02 Invalid Field in Command` and nothing else, which is the
interface saying the queue is wrong, not the command.

`nvme_poll_completion` (F-107) reads whichever queue has a completion -- admin first, then
I/O -- and is built on an unnumbered `nvme_poll_queue`: phase bit compare, entry copied out,
head advanced, phase flipped on wrap, completion doorbell rung, and a refused command
consumed with `GEO_E_IO` anyway, because an entry left at the head blocks the queue for good.
`nvme_irq` (F-108) walks every queue the controller has, bounded by each depth so the handler
still ends, and pushes ids into `g_nvme_completion_ring`; a full ring drops rather than waits.
`nvme_read_async` (F-109) submits `NVME_OP_READ` on namespace one to the I/O queue, with PRP1
carrying the buffer's offset inside its first page, PRP2 for the second page, and a PRP list
frame beyond that.

### the sheet gap this unit forced

Section 5.6 never creates an I/O queue, and F-109 cannot work without one. The step is
`nvme_create_io_queue`, internal and unnumbered: Create CQ (`0x05`) then Create SQ (`0x01`)
through the admin queue, each polled, then `queue_count = 2`. It is recorded here rather than
given an F-number without being asked.

The failure that cost the most time was inside that step, and it is worth writing down: a
Create command carries its queue's base address in **PRP1**. Left zero, the controller
creates the queue pointing at physical address zero, completes the command successfully, and
every later completion vanishes into nothing -- the driver polls forever with a clean queue.
`create_cq.prp1 = io->cq_phys` and `create_sq.prp1 = io->sq_phys` is the whole fix.

The I/O CQ is created without `NVME_Q_IEN`: reads are waited for by `nvme_read_async`'s own
poll loop, and an interrupt that drained the entry into the ring first would take the status
code with it, because the ring carries ids, not statuses. `NVME_Q_IEN` becomes right the day
a waiter consumes that ring.

`nvme_submit` keeps its F-106 contract and now names the admin queue over the shared body
`nvme_submit_queue`. Consequence, visible in the demo: init spends cid 0 and 1 on the two
Create commands, so the first Identify is id two. F-106's test says so explicitly.

Twenty values, green:

`read1 0x0  readok1 0x0  readstat 0x1  readzero 0x1  read16 0x0  readok16 0x0  read32 0x0
readok32 0x0  readnull 0xffffffffffffffff`

with `poll1 0x0  pollcid 0x2  pollsq 0x0  poll2 0x0  identify 0x1af41b36` for F-107,
`submit3 0x0  irqcid 0x4  irqhead 0x5  irqempty 0x1` for F-108, and `subidns 0x0  idns 0x0
nsze 0x20000  ncap 0x20000` proving the namespace before the reads.

**Twenty-one checks across the three units** (5, 7, 9). F-102 to F-106 rerun green as five
units / 30 checks, F-010, F-014 and F-019 green after the default image rebuild.

## F-088: a read started from a user structure

The first syscall that owns a device. `sys_read_async` copies its argument out of user
memory once, validates it against the buffer table, and hands the command to the driver
that already knows how to issue it.

`abi/syscall_abi.h` exists from this unit: section 2.6 names it and seven structures, and
F-088 is the first that needs one. All seven are written now, at the widths the sheet gives,
with a static assertion each -- a structure that grew a byte because a field was added
without its pad moves the next syscall's arguments by eight. Two widths needed the pad the
sheet implies but does not spell out: `geos_read_async_args_t` reaches 24 bytes with its five
fields and is 32, and `geos_audio_submit_args_t` reaches 9 and is 24.

The answer F-109 gives had to change to make this unit possible. Sheet 5.6 says the read
"retourne le `cid`", and it now does: a negative return is a refusal, zero and up is the id.
The mechanical body moved to `nvme_read_impl`, which reports the id through an out
parameter; `nvme_read_async` is the wrapper the sheet names. Cid zero and `GEO_OK` are the
same word, which is why the syscall compares the sign. The three ids are checked as a run in
the tests rather than by value, because init spends 0 and 1 on the two Create commands.

### the registry the sheet presupposes

`dst_handle` names "un buffer déjà enregistré" and no unit in section 5 registers one. The
smallest registry that works lives in the gateway: four slots of 64 KiB, contiguous, zeroed
and allocated when a slot is first claimed, published as `sys_read_buffer_register` and
`sys_read_buffer_address`. Contiguous is not a preference -- a read of more than two pages
needs a PRP list of page aligned entries, and a run the allocator returned in order is what
turns that list into a multiplication. The laziness retires the day the unit that maps a
slot into a user space exists.

### the fault that was worth the whole unit

The demo maps its argument page in a process space and switches, because the copy the
handler makes has to be a copy the kernel could only reach through uaccess. The first run
faulted on `0xFFFF920000001008` -- the I/O submission doorbell, not anything to do with the
read.

`vmm_new_space` inherited two PML4 slots from the kernel: the direct map and the image. A
driver's BAR window is mapped in a slot of its own, so a process space could reach the
kernel's memory and not its own hardware. Every driver would have hit this the moment Ring 3
ran, and F-091 and every unit after it would have been debugged against a read that failed on
a doorbell.

The fix is the invariant a macrokernel wants and should have had from the start: the whole
kernel half, entries 256 to 511, is copied whole, so the tables below it are one shared set
and a mapping added later appears in every space without a second copy. The leaves stay
supervisor only -- a process reaches none of it, and what the copy buys is that the kernel
reaches all of it whichever space is loaded. F-047, F-048, F-049, F-054 and F-075 rerun green
unchanged, so nothing depended on there being exactly two slots.

Twenty values, green:

`found 0x1  init 0x0  reg 0x0  bufreg 0x0  bufdup 0xfffffffffffffff9  addr 0x0  bufsize 0x4000
space 0x1  map 0x0  switched 0x1  ok 0x0  id 0x2  cok 0x0  ccid 0x2  czero 0x1  anull -1
azero -1  ablk -1  aflag -1  ahandle -1  abusy -9  afault -3  table 0x1  clean 0x1`

`id` and `ccid` are equal because they are the same number seen from both ends: the call's
answer and the completion's command id. `czero` is the buffer's first two bytes after being
dirtied before the call, so a path that allocated and never read would not look the same.

**Twelve checks for F-088**, and F-109's run was rewritten for the id and now counts eleven.
Regressions: F-047/048/049/054/075 56 checks, F-056/057/010/014 with F-102 to F-108 72, all
green. `Makefile` gains `SYSREAD_DEMO` in both flag sets and `kernel_entry.asm` the call; the
variant needs the disk, so it runs through `demo_run_nvme`.

## F-110 to F-117: the HDA block, written, and where it stops

The eight units of the audio controller exist: `hda_init`, `hda_reset`, `hda_corb_init`,
`hda_codec_cmd`, `hda_stream_config`, `hda_stream_write`, `hda_stream_start`, `hda_irq`, in
`kernel/drivers/audio/hda/` with `hda.h`. `fastpath/include/fastpath_audio.h` carries
`audio_format_t`, the one type of section 2.5 F-114 takes by value, and `g_tsc_per_us` --
section 7's variable, never defined -- is now defined in `game_tick.c` and zero.

Verified against a real register file (QEMU 8.2.2, `ich9-intel-hda` + `hda-duplex`, PCI
`8086:293e`, BAR0 `febd4000` of `4000`): GCAP `4401` (four output streams), STATESTS `1` (one
codec), CRST falls and rises, and the 521 µs of ET-09 is spent (`reseticks` at the 10 GHz
ceiling). A reset is shown to wipe the command ring (`wiped 0`), which is why F-112 follows
F-111. The rings come up (`corbctl 1`, `rirbctl 2`), their addresses are 128 byte aligned, both
pointers move, the command word is in the ring in memory (`corbmem f0000`), the stream is laid
out (`framebytes 4`, LVI `0`, CBL `1000`), `RUN` reads back set, and every guard refuses what
it should: a 44.1 kHz format, an odd buffer address, a null stream, a null answer pointer, a
payload wider than a byte on a verb whose low byte is not zero, and a write under a running
stream (`-7`).

**What is not green: the codec never answers.** `hda_codec_cmd` returns `GEO_E_TIMEOUT` on
every verb -- including a root-node `GET_PARAMETER` -- so `codec 0`, the converter is never
found, and no buffer completion arrives (`bcics 0`, `irq1 0`). Six hypotheses were tested and
all failed:

1. register widths: `CORBCTL`/`RIRBCTL` are byte registers at `4C`/`5C` (a 32-bit write there
   is dropped, which is what the first run proved -- this part *was* a real bug, fixed);
2. the run bit at `1`, at `2` and at `3`, and a 0-to-1 edge with a command already waiting;
3. the codec address: verbs sent to codecs 0, 1, 2 and 3;
4. the immediate command window (`IC 60`, `IR 64`, `ICS 68`), which bypasses the ring: nothing;
5. time: two seconds of waiting before and after, in case the engine answers from its own
   timer;
6. the audio backend: `-audiodev none` and `-audiodev wav` (which does open a voice -- it writes
   the 44 byte WAV header), plus both controller models, `intel-hda` and `ich9-intel-hda`.

`CORBRP` stays 0 across all of it, so the emulated controller does not consume its own command
ring even with `RUN` set, its base addresses stored and bus mastering enabled (`cmdreg 107`).

Consequences, stated rather than hidden: PD-03 was inverted for this block -- the driver was
written before its test, because the emulator's behaviour had to be discovered before a test
could assert anything. No `unit_f110..unit_f117` exists yet. The tests will be written when the
codec path is decidable, either on hardware or on an emulator that answers, and until then the
eight units are `written, register-verified` in the status table, not `green`.

## F-153: the trampoline that lets a thread be born at Ring 3

The sheet has F-009 `enter_ring3_iretq` and F-078 `thread_create`, and no unit between them.
That is a hole rather than an omission: F-009 takes its two arguments in `RDI` and `RSI`, which
is fine for a caller written in C, and impossible for a thread, whose first instruction is
reached through `switch_to`'s `ret` and which therefore owns no register worth trusting. F-078
papered over it -- a user entry point was refused, with a comment pointing at "F-082", a unit
that does not exist -- so nothing could ever create a Ring 3 thread, and F-091 `sys_thread_create`
would have had nothing to submit to.

The unit is numbered F-153, one past the sheet's F-152, and marked `†` in section 5 and in the
status table: it carries a number so the sequence has no hole, and the mark says it comes from
development and not from any version of the cahier des charges. The convention is now written
down in section 5, where the next addition will find it.

**The code.** Three instructions, next to F-009 in `boot/asm/transition.asm`:

    thread_enter_ring3:
        pop rdi                  ; the Ring 3 entry point
        pop rsi                  ; the Ring 3 stack top
        jmp enter_ring3_iretq

`thread_create` plants those two words at the top of the kernel stack, in that order, and gives
the context an RSP three slots below the top, because `switch_to` writes RIP into `[RSP]` and
then pops it: the `ret` lands on the trampoline with RSP on the entry point. `jmp` and not
`call`, deliberately: a call would leave a return address under the two words and build the
`iretq` frame eight bytes too high, and there is nothing to return to anyway.

`thread_create` no longer refuses a user entry point, and three new refusals replace the old
blanket one: a user entry with a zero stack top, one above `USER_ADDR_MAX`, one not on the 16
byte grid -- and, unchanged in spirit, a kernel entry that names a user stack at all. The
`stack_top` parameter finally means what the sheet says it means rather than being required to
be zero; `user_rsp` is now written instead of stored as zero.

**The evidence.** A new demo, `kernel/exec/thread_ring3_demo.c` (`THREAD3_DEMO`), maps a ten
byte user program at 0x400000 whose only instruction reads 0x700000, an address the process never
mapped, and a user stack at 0x600000. The demo's own frame moves into a holder thread, blocks,
and the user thread runs. The #PF arrives with CS 0x23, RIP 0x400000 and error code 0x4 -- Ring 3,
at the address the caller asked for, as a user read. Measured on QEMU 8.2.2:

    isr 1  cmap 0  smap 0  kbad 1  ubad 1  unalign 1  uok 1  ursp 0x601000
    urip 0xffffffff80119aa0  pop 1  back 1  pf 1  cs 0x23  rip 0x400000  err 0x4
    zombie 3  clean 1

`unit_f153` has 8 checks: the three instructions and the jump, the entry written into the stack
instead of the context's RIP, the two mappings, the three refusals, the trampoline in the
context, the switch out and back, the fault's three fields, and the zombie. F-153 is green.

Two older things had to move with it, and neither changes behaviour: F-078's static check
asserted the old refusal, so it now asserts the classification (`user_entry = (entry <
KERNEL_BASE)`) that F-153 kept, and `exec_demo.c`'s comment and `userrefused` key now say that
the demo's request is refused for lack of a user stack rather than for lack of a trampoline.
F-078 was re-run after the change: 14 checks over F-078 and F-153, 0 failures.

**What is still missing, named.** `scheduler_switch` does not load CR3: PC-13 lists five writes
and none of them is the address space, so which process a thread runs in is still the caller's
business. The demo switches to the process's space by hand before blocking. A real scheduler
needs that unit, and the sheet does not have one.

## F-154 † — the space travels with the thread

The hole recorded at the end of F-153 was exact: `scheduler_switch` writes five things (PC-13)
and CR3 is none of them, so a thread resumed in whatever space the previous one had left behind.
F-154 † adds the missing step and nothing else:

```c
void scheduler_activate(thread_t *next) {
    address_space_t *space = g_kernel_space;

    if (next != 0 && next->process != 0 && next->process->space != 0) {
        space = next->process->space;
    }

    vmm_switch(space);
}
```

It sits in `scheduler.c` in front of `scheduler_switch` and is called by the three paths that
leave a running thread: `scheduler_yield` (F-070, now picks `next` first), `thread_exit` (F-079)
and `thread_block` (F-080). It is deliberately **not** folded into F-068: PC-13 stays five writes,
and the switch stays atomic with respect to the stack it replaces. `vmm_switch` (F-054) already
short-circuits when the requested space is the current one, PCID tag included, so a thread that
never changes process costs a compare.

The demo (`SCHEDACT_DEMO`, `kernel/exec/sched_activate_demo.c`) creates two processes that map
their code at the **same** virtual address, `0x400000`. A also maps `0x500000` (holding
`0x41414141`), a writable `0x510000`, and a stack; B maps code and stack only. B's first
instruction is the read of `0x500000`, so if CR3 were wrong B would silently succeed. It faults
instead: `cs 0x23`, `rip 0x400000`, `cr2 0x500000`. A runs its own bytes at the same address,
stores `0x41414141` through user memory, and faults at `0x400010` on `0x520000`, which is where
its own space says the page ends. The store is read back through the direct map, not through
user memory, so the check does not depend on the thing it verifies. CR3 is compared against
`space->root_phys` at three points, and the demo never calls `vmm_switch` by hand: from the first
switch on, only `scheduler_activate` moves the register. Idling back to the kernel thread returns
`g_kernel_space`.

**A real bug, found by this demo and fixed.** With the temporary probes removed, `thread_create`
started returning 0 for all three threads, and the failure moved when unrelated globals were
added: `kmalloc(THREAD_KSTACK_SIZE)` (16 KiB) failed while 256 B allocations beside it succeeded.
The cause was in F-078, not in the heap. `thread_create` asks for `sizeof(thread_t) + 64` and
stores the raw block pointer in the eight bytes *below* the aligned descriptor. When the payload
happened to be 64-byte aligned already, the alignment moved nothing, so that word was
`payload - 8` — the heap block's own `next` field. The free list then pointed into a payload and
the next 16 KiB request found nothing. Which build hits it depends on the arena address, which is
why adding a global "fixed" it. The fix: when the payload is already aligned, the descriptor is
moved one cache line up, and the raw pointer lands in the slack that the move frees. The two
failure paths also called `kfree(thread)` on the aligned pointer instead of the raw block; both
now free `thread_raw`. The demo keeps a 16 KiB request before and after the three descriptors
(`k1`, `k3`) precisely so this cannot come back silently.

`unit_f154` has 11 checks: the activate loads a space and falls back to the kernel one, PC-13
still has no CR3 in it, the three call sites exist, the aligned-payload guard is present, the
heap survives the descriptors, the two spaces are distinct, CR3 matches three times, B faults at
the shared address, A runs and stores and faults where its own space says, the kernel space is
restored, and the demo's aggregate flag. F-154 is green; F-068..F-072, F-153, F-154 = 39 checks,
and F-011/074/077/078/079/080/081 = 35 checks, 0 failures. F-079's static check asserted the old
one-line `scheduler_switch(scheduler_pick_next());`; it now follows the three steps, which is the
same property.

The hole named at the end of F-153 is closed. What is still missing for multi-process is outside
the scheduler: `process_t` still describes a single process, and nothing yet frees a dead
process's space.
## F-155 † — a process is freed in one place, and only when it is dead

F-077 freed its own process by hand, and it was right about the process and wrong about
everything still pointing at it: it zeroed `thread_count` and gave the descriptor back to
the heap, leaving every thread of the process holding `thread->process`. Until F-154 that
pointer was only read by `process_current`; F-154 made it read on every switch, in
`scheduler_activate`, which loads `next->process->space` before the handover. The first
switch to a thread whose process had exited would have read a freed heap block and passed
whatever it found to `vmm_switch`.

`process_destroy` is now the only place a process is freed, and it refuses three things
that are caller bugs rather than states to repair: a null pointer (`GEO_E_INVAL`), a
process whose state is neither `EXITED` nor `ZOMBIE` (`GEO_E_BUSY` -- freeing a process
under a thread that is still meant to run in it is not a teardown, and `PROCESS_ZOMBIE` is
what the sheet reserves for "ended but not yet freed"), and a process whose `refcount` is
not one (`GEO_E_BUSY` -- v1 hands out exactly one reference and nothing takes a second, so a
count above one is a holder the kernel cannot see; when v2 has holders, the last one to drop
the count calls this again).

The order is the substance: detach every thread first (`thread->process = 0`, so a later
switch to one of them runs it on the kernel's tables and its first user access faults on a
page that is genuinely gone, instead of dereferencing freed memory), empty the list, clear
the registry slot, forget `g_engine_process`, free the descriptor, and only then drop the
process's reference on the space through F-047 -- last, because the space is reached through
the descriptor being freed. `process_exit` now ends with one call to it and keeps nothing of
the teardown for itself.

## F-156 † — the first handover, and whose frame the idle thread owns

Every `switch_to` in the kernel leaves a thread and arrives in another thread. The boot
thread has no descriptor, so until now the only way to start scheduling was for a caller to
lend its own frame to a thread descriptor by hand -- which is what F-068's, F-153's and
F-154's demos all did, and what the kernel itself cannot do: a frame parked in a thread is a
thread that can resume into code that has since returned, and the demos only got away with
it because they resumed once, on purpose, and nothing else could name that thread.

`scheduler_start_first(thread_t *first)` decides that the boot frame belongs to the idle
thread. It asserts the three things that make the decision safe (a thread, not the idle one,
ready, and the CPU currently on the idle thread), disables preemption, loads the thread's
space with F-154, and then lets **F-068** do the five writes of PC-13 rather than repeating
them: the switch stays correct in the one place it is defined. When the scheduler finds
nothing to run, the idle thread's context -- now the boot stack -- resumes inside the
function, which parks the CPU in a `cli; hlt` loop and never returns to its caller. That is
what the sheet says the idle thread is for, and it costs no second stack. `GEOS_NORETURN` on
the declaration is the promise, so no caller can write code after it that would never run.

`GEOS_NORETURN` itself had to be added: section 6.2 of the sheet names the macro, `panic`
spells the attribute out, and nothing else that could not return had one. It is now in
`kernel/port.h`, which is where §6.2 puts it. That is a macro, not a unit, so it carries no
number -- but it is recorded here because it was named by the sheet and absent from the code.

**Nothing calls F-156 yet.** The engine process it is meant to start arrives with F-134, and
until then the only caller is the demo. That gap is written down rather than papered over,
in the header, in the sheet row, and here.

**The demo** (`LIFECYCLE_DEMO`, `kernel/exec/lifecycle_demo.c`) runs both units in one image,
because they are the two ends of the same question. Half A never switches: it builds a live
process and a dead one, asks for the three refusals, then frees the dead one and reads back
the four things that should follow (`pclear`, `pdetach` on both of its threads, `pspace` with
the ASID count going back down, and the pinned case `prefc`). The two threads are taken off
the runqueue first, or they would be picked by half B and run the wrong program. Half B is
last, because it never returns: two threads of a live process, the second put back on the
queue, the first named to `scheduler_start_first`. It runs in its own process's space (read
out of CR3, `sspace`), yields, the second runs and exits, the first resumes and finds it a
zombie (`z2 0x3`), prints `clean`, and exits -- after which the CPU ends in the idle loop
instead of in the demo.

`unit_f155` has 10 checks, `unit_f156` has 9, all green. Two older checks moved with them,
both because the code legitimately changed shape: F-077's ordering check now finds the
delegation (`process_destroy(process);`) instead of the inline `vmm_destroy_space`, which is
the same property read one level up; and F-154's call-site count now counts
`scheduler_activate(next)` -- the three that hand over a *running* thread -- because F-156
added a fourth, the first handover. F-068..F-076, F-078..F-081, F-088, F-153..F-156: 85
checks, 0 failures; F-077, F-154, F-155, F-156: 35 checks, 0 failures.
## F-091 — a worker thread, and the stack the kernel has to build for it

The sheet's line for this call is one sentence: `thread_create` in the space of the calling
process. Everything the unit actually is comes out of the argument structure, and the first
thing it says is that the caller names a **size**, not a stack. That is the whole unit: a
process cannot place a stack for its own worker, because it does not know which pages of its
space are free, and the kernel does. So `sys_thread_create` copies the request out of user
memory once, refuses it eight ways, and then builds the thing: frames, mappings, guard page,
thread.

**The eight refusals, and why each one is a number rather than an opinion.** A null pointer,
because there is nothing to read. An entry of zero or one in the kernel half, because a worker
runs at CPL 3 and a kernel address would make a thread nobody can start -- and F-153's
trampoline would iretq into the kernel half from Ring 3, which is a fault at the first
instruction. A size of zero or not a whole number of pages. A size past `USER_STACK_SIZE`, the
sheet's one mebibyte, which is the budget of a stack and not a suggestion. A priority past the
bitmap. An affinity naming a CPU that is not this one: v1 runs one CPU, and answering `GEO_OK`
for a thread that will run elsewhere would be a lie the scheduler pays for later. And a name
that is not a NUL-terminated string of at most sixteen bytes.

**A thread that belongs to no process is refused too**, with `GEO_E_INVAL`, and that refusal is
not in the list above because it is not about the arguments: the handler reaches the space
through `cpu_current()->current->process`, and the boot thread has none. A worker cannot be
created in the space of a process nobody named.

**The stack.** Below the process's own stack, one guard page under each worker, and the
address of the next free slot kept in `process->reserved[0]` -- declared slack in `process_t`
that the sheet's 64 bytes already paid for, which is exactly what slack is for. Three
constants were added to `elf_loader.h` beside `USER_STACK_TOP`, because that header is where
the stack's addresses live: `USER_THREAD_STACK_BASE` (`USER_STACK_TOP - USER_STACK_SIZE`),
`USER_STACK_GUARD` (one page), and `USER_THREAD_STACK_FLOOR` (1 MiB, where "no stack" begins).
The cursor moves only after `thread_create` returns a thread, so a call that failed leaves the
next one the slot it would have had. Pages mapped before a later failure stay mapped -- the
same bargain F-075 makes for the image, and the space collects them when the process dies.

**A gap, named rather than papered over.** The name in the argument structure is validated and
then dropped, because sheet section 2.3 gives `thread_t` no field to keep it in. Refusing a
name outright would break the ABI the sheet hands the engine; silently accepting one is what
F-088 refused to do with flags. So it is accepted, checked, and not stored, and a thread is
identified by its tid until the sheet gives `thread_t` a name.

## F-093 — the frame clock, and one counter that had to move into the gate

Five numbers and one copy, and the interesting part is where each number comes from.
`frame_index` is `g_ticks` (F-066 is its only writer). `dt_tsc` is the distance from the
previous `SYS_CLOCK`, in TSC ticks -- **not** microseconds: the calibration that converts one
to the other is a unit of no version of the sheet, `g_tsc_per_us` is still zero, and a
conversion here would divide by zero or invent a frequency. The first call reports zero because
there is no previous call. `gpu_wait_tsc` is zero and says so rather than being made up: F-121
is what measures it. `pad` is written as zero, because the copy that follows hands the caller
every byte of the block.

`syscalls` is the one field the handler could not fill by itself, and that is the change this
unit made outside its own function: section 7 puts `g_stat_syscalls` in `kernel_main.c`, it did
not exist, and no handler can know how many calls it is the last of. So the counter was defined
where the sheet puts it and **F-084's dispatch now increments it** with one relaxed atomic add
on every call that reaches a handler -- refused calls are not counted, because the gate answers
those before it counts anything. The two other counters section 7 names, `g_stat_irqs` and
`g_stat_preemptions`, are still absent on purpose: nothing but a demo would write them, and a
counter with no reader looks maintained without being it.

The distance is kept in a static of `syscall_gateway.c` and that is a decision worth writing
down: one CPU, no preemption inside a handler, so two calls cannot interleave, and a per-CPU
variable would be the same word with a multiplication in front of it. The day handlers stop
being serialised, it moves into `cpu_local_t`.

## The demo: one image, two units, and a fault that proves a store

`SYSUNIT_DEMO` (`kernel/arch/x86_64/syscall/sys_unit_demo.c`) runs both units in one image, in
the shape F-088 established: a real space, a real user page, a real dispatch through the table.

The interesting half is the worker, and it stands on 26 bytes of user code written out as bytes
because there is no assembler here: store `0x5A` at `RSP-8`, then load from `0x700000`, an
address the process never mapped. The second instruction faults, and the fault is what proves
the first one ran on the stack the kernel built -- a stack that was not mapped would fault on
the store, at the entry, with CR2 inside the stack range instead of at `0x700000`. The RIP in
the frame is therefore nine bytes past the entry, not at it, and the test says so. The frame's
CS is `0x23`: Ring 3, and nothing in this kernel had a choice about it.

Claiming vector 14 for that demo had one consequence worth recording: it replaces the
dispatcher that offers a page fault to F-056's recovery window, and the F-093 half of the same
image needs that window to turn an unmapped destination into `GEO_E_FAULT` instead of a parked
machine. The demo's handler therefore calls `uaccess_pf_recover` first and returns if the fault
was a copy's. That is the same order the dispatcher uses, and it is why `cfault` is
`0xfffffffffffffffd` and not a hang.
## Docs added during development -- the datasheet extracts and the backend decision

Three public documents were downloaded and **extracted**, not copied, into `docs/datasheets/`:
Intel HDA 1.0a (controller registers, and the codec walk), VIRTIO v1.2 §5.7 (virtio-gpu), and
the framebuffer path (multiboot2 tag 8 / GOP / VBE). The rule of those files is written in their
README: a quoted line carries its section, and anything that could not be verified in the fetch
carries `[to verify: §x]` so that the original is opened exactly where it must be and nowhere
else.

Two decisions came with them, in `docs/gpu_audio_backends.md`:

- **A GPU is an op table, not a driver.** F-118 … F-123 keep their signatures and become
  dispatchers; `gpu_backend_register` / `gpu_backend_find` (F-157 † / F-158 †) pick a backend,
  and the last one is always the framebuffer (`fb_probe` F-159 †, `fb_present_rect` F-160 †).
  An unrecognised GPU is therefore a working screen in software, not a failure: `gpu_submit`
  answers `GEO_E_NODEV` instead of pretending.
- **Audio gets a generic walk and the datasheet becomes a quirk table.** The controller half was
  already standard; the missing half was deciding which widgets to program. F-161 † to F-164 †
  (widget type, discovery, path select, quirk lookup) are written and unit-tested against a
  fabricated widget tree, and every one of them stays **pending the real Arch machine**,
  whatever its number -- the owner's rule for every audio addition.

What remains the owner's to supply is deferred, on purpose, into
`docs/owner_inputs_required.md`: the codec dump of each machine, and the register manual of the
GPU family that matters, with the four extractables each manual must contain to be usable.
## F-159 † and F-160 † -- the screen the firmware leaves behind

Two units that are not in v1.0 of the sheet, because the sheet's graphics section begins with a
device that answers commands and a machine whose adapter is unknown has no such device.

**F-159 `fb_probe`.** Reads tag type 8 of the multiboot2 block and adopts the region it names.
The tag exists only if GRUB2 was asked for a video mode, and the request is an *optional* header
tag 5 written into the multiboot2 header in `boot/asm/boot.asm` -- optional so that a firmware
that cannot set the mode still boots, and behind `FB_DEMO` so that the other forty five images
keep the text mode they were tested in. The probe validates before it maps: a tag under eight
bytes or one that runs past the end of the block is GEO_E_INVAL, a pitch under one scan line of
the depth claimed is GEO_E_INVAL, a depth that is not 15/16/24/32 is GEO_E_INVAL, and no tag at
all, a `framebuffer_type` other than direct RGB, or a region over 32 MiB is GEO_E_NODEV -- "no
screen described" is not an error, it is an answer. The physical base is aligned down to a page
(the mapping call refuses an unaligned one) and the offset that alignment removed is kept in
`virt`, so no caller has to know it happened.

**F-160 `fb_present_rect`.** Copies a tightly packed rectangle into the screen one scan line at
a time at the destination's *pitch*. The one thing that must be right is that pitch is not width
times depth: firmware pads the line, and a blit that assumed equality shears the image on exactly
the machines that pad. A rectangle off the screen is refused rather than clipped -- a caller with
an off-screen rectangle has a bug and clipping would hide it.

Evidence, on the demo image (`FB_DEMO=1`, QEMU, 1024x768 at 32 bits, pitch 0x1000, base
0xfd000000, 0x300000 bytes mapped): the tag's fields printed rather than assumed, a 4x4 pattern
written at the origin read back byte for byte through a second pointer, the same pattern at
`(width-4, height-4)` read back through the last pixel of the screen, the four refusals each
returning GEO_E_INVAL, and the walk's refusals reached through blocks the demo builds itself
(`notag` NODEV, `shorttag` INVAL, `shortpitch` INVAL, `indexed` NODEV, `badbpp` INVAL,
`toolarge` NODEV, `tinyblock` INVAL, `nullout` INVAL).

**The one gap, and what forced it.** Every mode QEMU answers here comes back with a pitch of
exactly width times depth, so the padding the unit exists for never appears on the real screen
and `margin` is 1 by construction. Rather than claim a proof it does not have, the demo carries a
screen of its own -- 64 by 32 at 24 bits with sixteen bytes of padding per line -- and the
stride is proved there: `synstride` is 1 only if the sixteen bytes right of every written row are
still 0xEE, and `synrb` only if the pixels land where the rectangle asked. A firmware with a
padded pitch will behave the same way; this is the closest the emulator can get to saying so.

Both units are green: `tests/unit_test.sh F-159` (14 checks), `F-160` (9 checks), default image
still builds and F-093 still passes, `total cr: 0`.

### F-165 †, F-166 † and F-167 † -- a text console on the framebuffer

Three units again not in v1.0, and for a reason that is not architectural but practical: everything
GEOS says today goes out of COM1, and a laptop has no serial port. Without a console the kernel can
boot perfectly on real hardware and say nothing. This is the floor under `panic` and under the
kernel's own early output; it is not a terminal and has no input path yet.

**The font.** `tools/font8x16.ps1` rasterises Ubuntu Mono at fifteen pixels with
`SingleBitPerPixelGridFit` through GDI+, then shifts the whole family by a measured offset (`OX=3`,
`OY=-1`) so the leftmost ink lands on column 0 and the topmost on row 1. One offset for the family
rather than one per glyph, because a per-glyph shift turns text into ransom note. The result is
`kernel/drivers/gpu/font8x16.c`: 95 glyphs, sixteen bytes each, one bit per pixel, first byte the
top row, bit 7 the left column. The glyphs are Ubuntu Mono's, under the Ubuntu Font Licence, so the
table is redistributable in a way a table cut from a Microsoft font would not be. Capitals occupy
rows 5 to 14 because `(` and `|` reach the top of the cell and pull the whole family down; the five
empty rows above are the price of that, and the line spacing stays even.

**F-165 `console_init`.** Adopts a probed screen as a grid. The cell is eight by sixteen, so a 1024x768
mode is 128 columns by 48 rows, and the grid is computed rather than assumed -- the next mode, whatever
firmware picks, still gets a full screen. It refuses a depth other than 24 or 32 bits with GEO_E_NODEV:
those are the two whose byte order is not a guess. A null screen or an unmapped one is GEO_E_INVAL. On
success every pixel of the screen is painted with the background, so a console that starts on a screen
still showing the firmware's logo does not print over it.

**F-166 `console_putc`.** One character, and the four behaviours around it. The cell is filled with the
background first, then the glyph's lit bits are written in the foreground colour, so a character
replaces whatever was under it; then the cursor advances. `\n` is a feed and a return together, `\r`
returns, `\b` steps back one cell and blanks it, `\t` advances to the next multiple of four. At the last
column the cursor wraps to column zero of the next line before the next character is drawn, so a line of
exactly the screen's width does not scroll the screen. At the last line it scrolls: the rows move up by
`width * bytes_per_pixel` bytes each -- not by `pitch`, which would drag the padding along and shear the
text on a machine whose firmware pads -- and the bottom line is blanked.

**F-167 `console_write`.** The loop, and nothing else: every character goes through `console_putc`, and a
status other than GEO_OK is returned rather than ignored, so a string that fails halfway is a failure and
not a string that looks written. A null string is GEO_E_INVAL.

**Evidence, on the demo image (`CONSOLE_DEMO=1`, QEMU, 1024x768 at 32 bits).** `tag 0x0` and `init 0x0`
(the mode GRUB2 set was adopted), `cellw 0x8` `cellh 0x10`, `cols 0x80` `rows 0x30` (128 by 48, which is
the mode divided by the cell), `glyph 0x1a` and `bits 0x1a` -- the same 26 lit pixels counted in the glyph
and read back out of the framebuffer, which is the only way to know the bits landed where the cell is;
`blank 0x0` (the next cell untouched), `cy 0x1`, `wrapcol 0x0` `wraprow 0x2` (one wrap, after the last
character), `scroll 0x1` (the line that was second is now first), `cleared 0x0`, and the three refusals
`nullinit` INVAL, `badbpp` NODEV, `nullstr` INVAL. A screendump of the running image was taken through
QEMU's monitor and read back: the page of characters the scroll test wrote, and the demo's last line
"GEOS console ready." beneath it. That is what a machine with no serial port will show.

**Deliberately not wired yet.** `console_init` is not called from `kernel_main`. The boot sequence there
is a table of eight steps whose first seven are still null pointers, so the default image stops at step 0
and there is nothing for a console to report; and a console that prints nothing is indistinguishable from a
console that is broken. The wiring belongs with the boot sequence, not before it. The demo image is the
one to write to a USB stick: it proves the framebuffer path on real hardware, which is exactly what the
serial port cannot do.

Both the tests and the image are green: `tests/unit_test.sh F-165` (10 checks), `F-166` (10 checks),
`F-167` (4 checks), `F-159` and `F-160` still pass, the default image still builds, `total cr: 0`.

### The boot sequence, filled -- F-168 †, F-169 †, F-170 †, and the console wired in

`kernel_main` has been a walk over a table of eight null pointers since F-014: the sequence, its
order and its status contract were in place, and every slot stopped the boot on the honest
`GEO_E_NOSYS`. This batch fills them, which is the moment the default image stops being a demo
and becomes a kernel: after it, `build/geos.iso` boots the whole sequence by itself, in QEMU and
on a machine with a USB stick.

**The three units the table needed.**

**F-168 `mb2_relocate`.** Copies the block GRUB2 leaves into kernel memory. The reason is the
memory map: the block sits in a few kilobytes of low memory that the map itself calls available,
so the frame it occupies is a frame the PMM is entitled to hand out, and every tag pointer into
it would then point at somebody's page tables. Copying once, before anything allocates, is
cheaper than reserving a range whose length and alignment the loader chose. The walk is the
validation: every tag eight byte aligned and at least its own header, an end tag reached, and the
padded end tag landing exactly on the size the header claimed -- a block that closes on neither is
refused whole, because a half trusted list is a list whose neighbours are unknown. The four
refusals are GEO_E_INVAL for a block shorter than its header, for a walk that finds no end tag,
for a tag of size zero (a walk that cannot advance), and GEO_E_NOMEM for a block larger than the
256 KiB copy buffer -- which is a loader telling the kernel more than the kernel promised to hear.

**F-169 `mb2_find_tag`.** One tag out of a block, after the block has been proved to close. It
exists because two units need it -- the memory map walk in the PMM has its own loop, and the ACPI
step needs a tag and nothing more -- and a second copy of the loop is a second place where a
length can be read past the end. Asking for the end tag answers null: a caller asking for the end
of the list is a caller with nothing to do.

**F-170 `acpi_init`.** The fifth step, formerly a null slot: the root pointer arrives as a
multiboot2 tag (15 for revision 2 and up, 14 for the older one) whose payload *is* the thirty-six
byte structure, in the loader's low block, which the boot tables map identically -- so the
payload's address is also its physical address, which is what `acpi.c` reads through the direct
map. When neither tag is present the firmware's own windows are scanned instead. Then the MADT is
walked twice, and the order is the point: once for the first I/O unit, because `ioapic_init` has
to exist before an override can be written to one of its redirection entries, and once for the ISA
overrides, which are exactly the pins a real machine disagrees with the identity map about. The
local unit needs no call: its address is published by `acpi_madt_foreach` and `lapic_init` reads it
from there. A machine with no ACPI is GEO_OK: one CPU and an identity IRQ map is what the kernel
already assumes before this step runs, so there is nothing to report as a failure.

**The console slot, and why it is ninth in the table and sixth in the order.** The screen cannot
be adopted before the VMM -- `fb_probe` maps device memory and there are no tables to map into
before that -- and it should be adopted before ACPI, so that every later stage's failure is visible
on a machine with no serial port. So the table has nine steps and `KERNEL_BOOT_STEP_COUNT` is nine:
eight from EF-01, unchanged and in its order, and `console_init` between `vmm_init` and
`acpi_init`, marked as added during development with F-165 †. A machine whose loader was not asked
for a video mode has no framebuffer tag, and that is not a failure of the boot: the step says so on
the serial port and returns GEO_OK, and `console_write` reports the missing console to whoever asks.

**What the boot now says, on both channels.** Each stage prints its name as it starts, and the two
channels are the two reasons: the serial port for a developer, the screen for the machine without
one. `boot_stop` prints the stage's name on both and the status on the serial port -- a machine that
stops at a named stage is a machine someone can diagnose, and an unnamed stop is a reboot nobody can
fix. The numbers (`steps`, `rsdp`, `ioapic`, `lapic`) stay on the serial port, because the console
has no formatter and does not need one.

**Evidence, default image, QEMU q35, GRUB2.** The serial trace of `build/geos.iso`: nine stage
lines in the boot order, then `GEOS boot complete`, `steps 0x9`, `rsdp 0x705b8`,
`ioapic 0xfec00000`, `lapic 0xfee00000`. The machine's own tables, not constants: the root pointer
found in the loader's block, the I/O unit at the address the MADT names, the local unit at the one
it publishes. The build with `BOOT_SCREEN=1` asks GRUB2 for 1024x768x32 and runs the same sequence;
a screendump taken through the monitor shows `GEOS console ready on the framebuffer`, the last
three stage names, and `GEOS boot complete` on a real framebuffer. That image is the one to write to
a USB stick.

**One thing the demo taught that the source could not.** `acpi_init` first refused the I/O unit
because its window is at 0xFEC00000, above the gigabyte the *tables* live under, and the guard the
file uses for table addresses was applied to a device address. A device window is not a table: the
direct map's huge pages cover the low four gibibytes, and the only address that cannot be right is
zero. The boot printed `ioapic 0x0` and that single line was the whole bug.

**The tests.** `F-168` (7 checks), `F-169` (4), `F-170` (7) -- the last two through demos that build
a block tag by tag (`MB2_DEMO`) and that run the ACPI step against the real tables (`ACPI_INIT_DEMO`,
where `entries 0x18` is twenty-four redirection entries read back out of the chip, which is the proof
that the window is the chip's and not a page that answered write and forgot). `F-014` was rewritten
for the new frontier: it now asserts the walk reaches the end (`at 9`, status `0`, no name
published), reads the stage order off the serial trace, and builds the default image itself instead
of trusting whatever iso happened to be in `build/`. That last part was not pedantry: the file had
been reading a three day old iso, and the test passed against an image the tree no longer produced.

Also fixed while there, and this one was not mine: the harness computed every address it gave the
QEMU monitor with shell arithmetic, and bash 5.2 saturates a literal that does not fit in a signed
64-bit integer. Every symbol address in this kernel is higher half, so `$((0x$sym))` came back as
`0x7fffffffffffffff` and the monitor answered `Cannot access memory` -- which the tests read as a
missing magic value, i.e. as a failing unit. Fifty-two monitor reads and nine disassembly windows
now hand the address over as a string or add to it through `hexadd` / `hexdiff`, which do the
arithmetic in Python where sixty-four bits stay sixty-four bits. `F-021`, `F-022` and `F-025` were
failing for exactly that reason and pass now; every other unit that reads a symbol through the
monitor was reading the same wrong address and would have failed the same way the moment it was
run.

Green: `F-014` (6 checks), `F-021`, `F-022`, `F-025`, `F-036`, `F-040`, `F-045`, `F-093`, `F-159`,
`F-160`, `F-165` to `F-167`, `F-168` to `F-170`; `total cr: 0`.

## The boot ends in an idle thread -- F-063 wired in, and panic reaches the screen

Two things were left undone when the sequence was filled: nothing brought the scheduler up, so the
machine had no thread at all, and `panic` wrote only to the serial port, so a machine without a
cable showed a hang where it should show a message. Both are closed here, and neither adds a unit
to the sheet: F-063 exists and passes, F-038 exists and passes; what was missing was the wiring,
which is what the boot path is.

### The tenth slot: F-063 `scheduler_init`

The boot sequence is ten steps now, and the tenth is `scheduler_init(0)`. It goes last, and the
reason is allocation rather than hardware: F-063 takes the idle thread's descriptor and its 16 KiB
kernel stack out of F-058's heap, so it cannot run before the arena exists -- and the arena exists
from the first `kmalloc`, because it is a static array whose single free block `kmalloc` seeds on
the first call. That is also why there is no heap stage to add: the sheet gives this unit no
initialisation function, and a `heap_init` invented here would be a stage that does nothing.

Order, precisely: after `syscall_init`, because nothing upstream needs a thread; after
`cpu_local_init`, which runs before the sequence and writes the block `cpu_current` returns, since
F-063 asks for the CPU whose idle thread it is building.

What the machine can prove afterwards, read through the QEMU monitor rather than assumed:

    kernel_boot_stopped_at       0x0000000a
    kernel_boot_stopped_status   0x00000000
    kernel_boot_stopped_name     0
    kernel_boot_idle_declared    1
    g_cpu_locals.current         == g_cpu_locals.idle_thread, both non-zero

That last line is the whole unit, checked on the machine and not in its own test: the thread the
CPU calls current is the idle thread F-063 built. `preempt_count` reads 0, so nothing is holding
the CPU unpreemptible, and the runqueue is empty.

### `GEOS idle`, and why it is not "idle" in the full sense yet

`kernel_main` now ends by saying so on both channels -- `GEOS idle: nothing queued on cpu0, the CPU
halts here` -- and raising `kernel_boot_idle_declared`. Before this the machine simply fell off the
end of the sequence into the assembly's hang, and a park nobody announced reads like a crash.

The sentence is chosen carefully, because the machine is not yet running a thread it created. It
cannot be: `process_create` refuses an entry above `USER_ADDR_MAX` and `thread_create` refuses a
kernel entry point, so the first thread of a process is a Ring 3 thread and needs an image. v1 has
no loader for that yet -- F-075 loads the ELF, F-134 starts the engine -- so the honest state after
the boot is "current is the idle thread and nothing is queued", which is exactly what the trace
says. Handing the CPU to a real thread is F-156 `scheduler_start_first`, written and tested, and it
will be called from the engine's startup and nowhere earlier.

### `panic` on the console

F-038's body gains one channel: the banner and the message go to the framebuffer console as well
as to the serial port, through a small `panic_say` that ignores the console's refusal -- the same
rule `boot_say` follows, and for the same reason: the message must never depend on the screen
existing. The numbers (`rip`, `rsp`, `cr3`) stay on the serial port, because the console has no
formatter and a dying kernel is the last place to grow one.

The evidence is a picture, and it is the only kind of evidence this path can have: the CPU is
parked when it runs. A new `CONSOLE_PANIC_DEMO` image adopts the screen, writes two ordinary lines
through the console, and calls the real `panic`. The screenshot taken through the QEMU monitor
shows the two lines, then the banner, then the message -- written by F-038 itself, not by the demo.

### Two defects in the harness, both found by this batch

`unit_f014` read the ELF before `make` built it. Pointed at a stale ELF it reported the new step
name absent from `.rodata` and `kernel_boot_idle_declared` absent from the symbol table -- both
true of the old image and both false of the tree. The image is now built at the top of the test,
before a single symbol is read: a stale iso makes a test describe an image the tree no longer
produces, and a stale ELF also hides a missing symbol behind one that used to exist.

`qemu_until` read its capture file before QEMU had opened it, and the failing redirection printed
`No such file or directory` into every trace that used the helper. The file is now tested for
existence before it is read, which is the fix as well as the reason the message appeared.

Green: `F-014` (ten checks, rewritten for the tenth step and reading the idle thread back),
`F-038` (two new: the console call in the disassembly, and the console image that really panics),
plus the sweep of the previous batch; `total cr: 0`.
