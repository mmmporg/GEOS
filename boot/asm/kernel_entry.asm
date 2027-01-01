; GEOS kernel entry.
; F-006 kernel_entry_asm, the last assembly step before C takes over.
; Contract: RDI carries the multiboot2 information block, the stack becomes the
; kernel stack, kernel_main is called and never returns.

%include "boot/asm/gdt_selectors.inc"
%include "boot/asm/mem.inc"

; one page is enough for the boot path, threads get their own stacks later
KERNEL_STACK_SIZE equ 16384

extern kernel_boot_info

global kernel_entry
global kernel_stack_bottom
global kernel_stack_top

extern kernel_main
extern load_gdt
extern boot_gdt_descriptor
extern load_idt
extern boot_idt_descriptor
extern load_tr

extern gdt64
extern tss64

%ifdef RING3_DEMO
extern enter_ring3_iretq
%endif

%ifdef SYSCALL_DEMO
extern demo_syscall_run
%endif

%ifdef SWITCH_DEMO
extern demo_switch_run
%endif

%ifdef CR3_DEMO
extern demo_cr3_run
%endif

%ifdef TLB_DEMO
extern demo_tlb_run
%endif

%ifdef SERIAL_DEMO
extern demo_serial_run
%endif

%ifdef WRITE_DEMO
extern demo_write_run
%endif

%ifdef FMT_DEMO
extern demo_fmt_run
%endif

%ifdef DUMP_DEMO
extern demo_dump_run
%endif

%ifdef LOCAL_DEMO
extern demo_local_run
%endif

%ifdef CURRENT_DEMO
extern demo_current_run
%endif

%ifdef GDT_DEMO
extern demo_gdt_run
%endif

%ifdef TSS_DEMO
extern demo_tss_run
%endif
%ifdef RSP0_DEMO
extern demo_rsp0_run
%endif
%ifdef IST_DEMO
extern demo_ist_run
%endif
%ifdef IST_BAD_DEMO
extern demo_ist_bad_run
%endif
%ifdef IDT_DEMO
extern demo_idt_run
%endif
%ifdef SETGATE_DEMO
extern demo_setgate_run
%endif
%ifdef SETGATE_BAD_DEMO
extern demo_setgate_bad_run
%endif
%ifdef ISRREG_DEMO
extern demo_isrreg_run
%endif
%ifdef ISR_DEMO
extern demo_isr_run
%endif
%ifdef ISR_UNCLAIMED_DEMO
extern demo_isr_unhandled_run
%endif
%ifdef PANIC_DEMO
extern demo_panic_run
%endif
%ifdef LAPIC_DEMO
extern demo_lapic_run
%endif
%ifdef EOI_DEMO
extern demo_eoi_run
%endif
%ifdef DEADLINE_DEMO
extern demo_deadline_run
%endif
%ifdef IPI_DEMO
extern demo_ipi_run
%endif
%ifdef IOAPIC_DEMO
extern demo_ioapic_run
%endif
%ifdef ROUTE_DEMO
extern demo_route_run
%endif
%ifdef ACPI_DEMO
extern demo_acpi_run
%endif
%ifdef MADT_DEMO
extern demo_madt_run
%endif
%ifdef FATAL_DEMO
extern demo_fatal_run
%endif
%ifdef FATAL_NULL_DEMO
extern demo_fatal_run
%endif
%ifdef LOG_DEMO
extern demo_log_run
%endif
%ifdef PMM_DEMO
extern demo_pmm_run
%endif
%ifdef ALLOC_DEMO
extern demo_alloc_run
%endif
%ifdef CONTIG_DEMO
extern demo_contig_run
%endif
%ifdef FREE_DEMO
extern demo_free_run
%endif
%ifdef FREE_BAD_DEMO
extern demo_free_bad_run
%endif
%ifdef RESERVE_DEMO
extern demo_reserve_run
%endif
%ifdef VMM_DEMO
extern demo_vmm_run
%endif
%ifdef SPACE_DEMO
extern demo_space_run
%endif
%ifdef DESTROY_DEMO
extern demo_destroy_run
%endif
%ifdef ASID_DEMO
extern demo_asid_run
%endif
%ifdef MAP_DEMO
extern demo_map_run
%endif
%ifdef HUGE_DEMO
extern demo_huge_run
%endif
%ifdef MMIO_DEMO
extern demo_mmio_run
%endif
%ifdef MAPRANGE_DEMO
extern demo_maprange_run
%endif
%ifdef UNMAP_DEMO
extern demo_unmap_run
%endif
%ifdef VSPACE_DEMO
extern demo_vspace_run
%endif
%ifdef INVAL_DEMO
extern demo_inval_run
%endif
%ifdef UACCESS_DEMO
extern demo_uaccess_run
%endif
%ifdef HEAP_DEMO
extern demo_heap_run
%endif
%ifdef KFREE_DEMO
extern demo_kfree_run
%endif
%ifdef RUNQUEUE_DEMO
extern demo_runqueue_run
%endif
%ifdef SCHED_DEMO
extern demo_sched_run
%endif
%ifdef RINGQ_DEMO
extern demo_ringq_run
%endif
%ifdef SCHED_SWITCH_DEMO
extern demo_sched2_run
%endif
%ifdef ELF_DEMO
extern demo_elf_run
%endif
%ifdef EXEC_DEMO
extern demo_exec_run
%endif
%ifdef SYSCALL_UNIT_DEMO
extern demo_syscall_run
%endif
%ifdef PCI_DEMO
extern demo_pci_run
%endif
%ifdef PS2_DEMO
extern demo_ps2_run
%endif
%ifdef SYSREAD_DEMO
extern demo_sysread_run
%endif

%ifdef NVME_DEMO
extern demo_nvme_run
%endif

%ifdef HDA_DEMO
extern demo_hda_run
%endif

%ifdef THREAD3_DEMO
extern demo_thread_ring3_run
%endif

%ifdef SCHEDACT_DEMO
extern demo_sched_activate_run
%endif

%ifdef FB_DEMO
extern demo_fb_run
%endif

%ifdef CONSOLE_DEMO
extern demo_console_run
%endif

%ifdef CONSOLE_PANIC_DEMO
extern demo_console_panic_run
%endif

%ifdef MB2_DEMO
extern demo_mb2_run
%endif

%ifdef ACPI_INIT_DEMO
extern demo_acpi_init_run
%endif

section .text
kernel_entry:
    ; reached by long_mode_entry already in the higher half, RDI holds the
    ; physical address of the multiboot2 block, nothing may be pushed yet

    ; the block address survives the descriptor table reload, load_gdt takes its
    ; argument in RDI and only clobbers RAX apart from the segment registers
    mov rbx, rdi

    ; the block address, published where the C side reads it. It is the copy in
    ; conventional memory made by _start, not the one GRUB2 left
    mov [rel kernel_boot_info], rdi

    ; the boot loader stack is abandoned for the kernel stack of the image. Its
    ; symbol is already a window address, so no adjustment is needed before it can
    ; be used. The alignment is the SysV one
    mov rax, kernel_stack_top
    mov rsp, rax
    and rsp, -16
    xor rbp, rbp

    ; the table loaded in 32-bit mode with a physical base is reloaded through
    ; its higher half alias, which revalidates every descriptor in use
    lea rdi, [rel boot_gdt_descriptor]
    call load_gdt

    ; the interrupt table is loaded before any code that can fault, with the same
    ; higher half alias. Its entries are still empty, F-025 fills them.
    lea rdi, [rel boot_idt_descriptor]
    call load_idt

    ; the task register points at the TSS descriptor of index 5, so RSP0 and the
    ; IST slots are addressable before any Ring 3 transition of F-009. That
    ; descriptor needs the base of tss64, a link time value, so the four base
    ; fields and the type byte are written here first: limit 0x67 covers the 104
    ; bytes of tss64_t, access 0x89 is a present available 64-bit TSS at DPL 0,
    ; granularity 0 keeps byte granularity as the sheet requires.
    mov rdi, gdt64 + 0x28
    mov word [rdi], 0x0067
    mov rax, tss64
    mov [rdi + 2], ax
    shr rax, 16
    mov [rdi + 4], al
    shr rax, 8
    mov [rdi + 7], al
    shr rax, 8
    mov [rdi + 8], eax
    mov byte [rdi + 5], 0x89
    mov byte [rdi + 6], 0x00
    mov dword [rdi + 12], 0

    call load_tr

%ifdef RING3_DEMO
    ; test build only, never part of the default image: the transition never
    ; returns, so exercising it here replaces the call to kernel_main. Both
    ; values are canonical and both pages are supervisor only, so the CPU must
    ; accept the selectors and fault on the first fetch, at CPL 3.
    mov rdi, 0x0000000000400000
    mov rsi, 0x00007FFFFFFFFFF0
    call enter_ring3_iretq
    hlt
%endif

%ifdef SWITCH_DEMO
    ; test build only: two fabricated contexts hand the CPU back and forth, the
    ; last one never returns here
    call demo_switch_run
    hlt
%endif

%ifdef CR3_DEMO
    ; test build only: CR3 is flipped and put back, this one returns
    call demo_cr3_run
%endif

%ifdef TLB_DEMO
    ; test build only: a hot translation is moved under the TLB and flushed
    call demo_tlb_run
%endif

%ifdef SYSCALL_DEMO
    ; test build only: the gate is exercised for real, a user stub issues SYSCALL
    ; and comes back through SYSRET. Like the transition above, it never returns
    call demo_syscall_run
    hlt
%endif

%ifdef SERIAL_DEMO
    ; test build only: the UART is opened twice before the boot path opens it a
    ; third time, the guard is the subject and this call returns
    call demo_serial_run
%endif
%ifdef WRITE_DEMO
    ; test build only: one known line goes to the port before the boot path
    ; runs, so the captured bytes can be compared against the source
    call demo_write_run
%endif
%ifdef FMT_DEMO
    ; test build only: every number the formatters claim to handle, printed
    ; before the boot path so the capture can be compared with the source
    call demo_fmt_run
%endif
%ifdef DUMP_DEMO
    ; test build only: the trace ring filled, overflowed, then dumped twice
    call demo_dump_run
%endif
%ifdef LOCAL_DEMO
    ; test build only: CPU 0 initialised here, before the boot path does it
    ; again through kernel_main, and the result read back
    call demo_local_run
%endif
%ifdef CURRENT_DEMO
    ; test build only: cpu_current asked twice and %gs:CPU_SELF read by hand
    call demo_current_run
%endif
%ifdef GDT_DEMO
    ; test build only: the table rebuilt in C and reloaded, then read back
    call demo_gdt_run
%endif
%ifdef TSS_DEMO
    ; test build only: gdt_init then tss_init, and the TSS read back
    call demo_tss_run
%endif
%ifdef RSP0_DEMO
    ; test build only: two segments given a ring 0 stack, read back
    call demo_rsp0_run
%endif
%ifdef IST_DEMO
    ; test build only: three IST slots installed and read back
    call demo_ist_run
%endif
%ifdef IST_BAD_DEMO
    ; test build only: an index of 0, which must never return
    call demo_ist_bad_run
%endif
%ifdef IDT_DEMO
    ; test build only: the 256 gates, then one interrupt taken through them
    call demo_idt_run
%endif
%ifdef SETGATE_DEMO
    ; test build only: two gates replaced through idt_set_gate
    call demo_setgate_run
%endif
%ifdef SETGATE_BAD_DEMO
    ; test build only: a gate asked for at DPL 3, which must not be installed
    call demo_setgate_bad_run
%endif
%ifdef ISRREG_DEMO
    ; test build only: claim two vectors and refuse the rest
    call demo_isrreg_run
%endif
%ifdef ISR_DEMO
    ; test build only: a frame through SAVE_ALL, then a real #GP
    call demo_isr_run
%endif
%ifdef ISR_UNCLAIMED_DEMO
    ; test build only: a vector with no handler, which must park
    call demo_isr_unhandled_run
%endif
%ifdef PANIC_DEMO
    ; test build only: a page fault nobody claimed, into the dump
    call demo_panic_run
%endif
%ifdef LAPIC_DEMO
    ; test build only: enable the local APIC and record the result
    call demo_lapic_run
%endif
%ifdef EOI_DEMO
    ; test build only: periodic timer, acknowledged, measured through ISR
    call demo_eoi_run
%endif
%ifdef DEADLINE_DEMO
    ; test build only: TSC deadline, one shot, cancelled with zero
    call demo_deadline_run
%endif
%ifdef IPI_DEMO
    ; test build only: send an interrupt to this CPU and let it arrive
    call demo_ipi_run
%endif
%ifdef IOAPIC_DEMO
    ; test build only: bring the I/O APIC up quiet and read the state back
    call demo_ioapic_run
%endif
%ifdef ROUTE_DEMO
    ; test build only: route an external line and let the UART pull it
    call demo_route_run
%endif
%ifdef ACPI_DEMO
    ; test build only: find and validate the root pointer
    call demo_acpi_run
%endif
%ifdef MADT_DEMO
    ; test build only: walk the MADT against an unfiltered control
    call demo_madt_run
%endif
%ifdef FATAL_DEMO
    ; test build only: call panic and try to come back
    call demo_fatal_run
%endif
%ifdef FATAL_NULL_DEMO
    ; test build only: the same call with a null message
    call demo_fatal_run
%endif
%ifdef LOG_DEMO
    ; test build only: fill the trace ring and dump it
    call demo_log_run
%endif
%ifdef PMM_DEMO
    ; test build only: build the frame bitmap and read it back
    call demo_pmm_run
%endif
%ifdef ALLOC_DEMO
    ; test build only: hand out frames until the bitmap is empty
    call demo_alloc_run
%endif
%ifdef CONTIG_DEMO
    ; test build only: hand out runs of frames
    call demo_contig_run
%endif
%ifdef FREE_DEMO
    ; test build only: give frames back
    call demo_free_run
%endif
%ifdef FREE_BAD_DEMO
    ; test build only: free the same frame twice
    call demo_free_bad_run
%endif
%ifdef RESERVE_DEMO
    ; test build only: reserve ranges
    call demo_reserve_run
%endif
%ifdef VMM_DEMO
    ; test build only: adopt the boot tables
    call demo_vmm_run
%endif
%ifdef SPACE_DEMO
    ; test build only: create address spaces
    call demo_space_run
%endif
%ifdef DESTROY_DEMO
    ; test build only: create and give back address spaces
    call demo_destroy_run
%endif
%ifdef ASID_DEMO
    ; test build only: hand out, recycle and wrap address space tags
    call demo_asid_run
%endif
%ifdef MAP_DEMO
    ; test build only: map pages and refuse the bad requests
    call demo_map_run
%endif
%ifdef HUGE_DEMO
    ; test build only: map large pages and refuse the bad requests
    call demo_huge_run
%endif
%ifdef MMIO_DEMO
    ; test build only: map device memory with both cache policies
    call demo_mmio_run
%endif
%ifdef MAPRANGE_DEMO
    ; test build only: map runs of pages and refuse the bad requests
    call demo_maprange_run
%endif
%ifdef UNMAP_DEMO
    ; test build only: unmap runs of pages and check what is left
    call demo_unmap_run
%endif
%ifdef VSPACE_DEMO
    ; test build only: load address spaces into CR3 and check what survives
    call demo_vspace_run
%endif
%ifdef INVAL_DEMO
    ; test build only: drop a run of translations after rewriting a leaf behind the
    ; processor's back, and check what the next read sees
    call demo_inval_run
%endif
%ifdef UACCESS_DEMO
    ; test build only: copy across the user boundary, take a page fault inside the copy
    ; and check that the caller gets a status instead of the machine stopping
    call demo_uaccess_run
%endif
%ifdef HEAP_DEMO
    ; test build only: first fit, the alignment it promises, and the arena running out
    call demo_heap_run
%endif
%ifdef KFREE_DEMO
    ; test build only: free a run of neighbours and check the merges in the headers
    call demo_kfree_run
%endif
%ifdef RUNQUEUE_DEMO
    ; test build only: the bitmap of the runqueue and the order it hands threads back
    call demo_runqueue_run
%endif
%ifdef SCHED_DEMO
    ; test build only: the idle thread, affinity, and the pick order
    call demo_sched_run
%endif
%ifdef RINGQ_DEMO
    ; test build only: a ring that fills, refuses, and wraps
    call demo_ringq_run
%endif

%ifdef SCHED_SWITCH_DEMO
    call demo_sched2_run
%endif
%ifdef ELF_DEMO
    call demo_elf_run
%endif
%ifdef EXEC_DEMO
    call demo_exec_run
%endif
%ifdef SYSCALL_UNIT_DEMO
    call demo_syscall_run
%endif
%ifdef PCI_DEMO
    call demo_pci_run
%endif
%ifdef PS2_DEMO
    call demo_ps2_run
%endif
%ifdef NVME_DEMO
    call demo_nvme_run
%endif
%ifdef HDA_DEMO
    ; test build only: the audio controller, a verb on its command ring, and one buffer
    ; played through a codec until the completion interrupt says the list was read
    call demo_hda_run
%endif
%ifdef THREAD3_DEMO
    ; test build only: a thread started by thread_create that runs at CPL 3 and faults
    ; there, so the frame proves which ring the trampoline reached
    call demo_thread_ring3_run
%endif
%ifdef SCHEDACT_DEMO
    ; test build only: two processes on the same virtual address, so that the fault's CR2
    ; says which translation tables the scheduler loaded
    call demo_sched_activate_run
%endif
%ifdef LIFECYCLE_DEMO
extern demo_lifecycle_run
    ; test build only: a process freed and a scheduler started from the boot thread
    call demo_lifecycle_run
%endif
%ifdef SYSREAD_DEMO
    call demo_sysread_run
%endif
%ifdef SYSUNIT_DEMO
extern demo_sys_unit_run
    ; test build only: a worker created by the gate, on the stack the kernel built for it,
    ; and the frame clock that reports how many calls the gate has seen
    call demo_sys_unit_run
%endif
%ifdef FB_DEMO
    ; test build only: the framebuffer the header asked GRUB2 for, adopted, drawn into at
    ; both corners, and the four refusals around an off-screen rectangle
    call demo_fb_run
%endif
%ifdef CONSOLE_DEMO
    ; test build only: the same screen given to the text console, one glyph read back pixel by
    ; pixel, the wrap at the edge, the scroll at the bottom, and the three refusals
    call demo_console_run
%endif
%ifdef CONSOLE_PANIC_DEMO
    ; test build only: the console up, two ordinary lines on it, then a real panic -- so the
    ; screenshot shows the banner F-038 writes and not a line about it
    call demo_console_panic_run
%endif
%ifdef MB2_DEMO
    ; test build only: a block built tag by tag, copied, asked for its tags, and the four
    ; blocks that must be refused whole
    call demo_mb2_run
%endif
%ifdef ACPI_INIT_DEMO
    ; test build only: the ACPI step on the real tables, the local unit it publishes, and the
    ; I/O unit read back out of the chip
    call demo_acpi_init_run
%endif
    mov rdi, rbx
    call kernel_main

.hang:
    ; kernel_main returns a status, the boot path only gets here if the
    ; orchestration of F-014 is not in place yet, a silent future is a bug
    cli
    hlt
    jmp .hang

section .bss
align 16
kernel_stack_bottom:
    resb KERNEL_STACK_SIZE
kernel_stack_top:

section .note.GNU-stack noalloc noexec nowrite progbits