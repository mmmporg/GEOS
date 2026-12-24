; GEOS boot pagination tables.
; F-003 build_page_tables, four level tables built by hand before Long Mode is on.
; Every table lives in .bss and is 4 KiB aligned, nothing is allocated here.

%include "boot/asm/gdt_selectors.inc"
%include "boot/asm/mem.inc"

PAGE_PRESENT equ 1 << 0
PAGE_RW      equ 1 << 1
PAGE_PS      equ 1 << 7
PAGE_PWT     equ 1 << 3
PAGE_PCD     equ 1 << 4
PAGE_ENTRIES equ 512
HUGE_2M      equ 0x200000

; index of 0xFFFF800000000000 in the PML4, direct physical map
PML4_DIRECT  equ 256
; index of 0xFFFFFFFF80000000 in the PML4, kernel image window
PML4_KERNEL  equ 511
; and its index in the PDPT, 0xFFFFFFFF80000000 >> 30 & 0x1ff, the 510th gibibyte
; of the last PML4 slot, not the first one
PDPT_KERNEL  equ 510

; F-030 maps the local APIC page through the direct map. The window is at
; 0xFEE00000, which is the 511th frame of the fourth gibibyte: direct map PDPT
; entry 3, its page directory entry 511, and page table entry 224. Only the 4 KiB
; page is mapped, not the 2 MiB frame around it, so no other device window is
; exposed by accident; and it is mapped write combining off, cache off, because a
; cacheable mapping of a device register is a register whose writes can sit in a
; line and never arrive.
PDPT_APIC    equ 3                   ; 0xFEE00000 >> 30
PD_APIC      equ 503                 ; (0xFEE00000 >> 21) & 0x1ff
PT_APIC      equ 0                   ; the window is 2 MiB aligned
LAPIC_PHYS   equ 0xFEE00000

; F-034 maps the I/O APIC the same way, two 2 MiB frames below: 0xFEC00000 is page
; directory entry 502 of the same table, page table entry 0, one 4 KiB page. The
; registers are not cacheable for the same reason the local unit's were not.
PD_IOAPIC    equ 502                 ; (0xFEC00000 >> 21) & 0x1ff
PT_IOAPIC    equ 0
IOAPIC_PHYS  equ 0xFEC00000

; the four level tables, in a .boot section: build_page_tables runs with paging still
; off, so it can only name them by their physical address, and the .boot sections are
; linked at it
section .boot.bss
align 4096
global boot_pml4
global boot_pdpt_identity
global boot_pdpt_direct
global boot_pdpt_kernel
global boot_pd_identity
global boot_pd_direct
global boot_pd_kernel
global boot_pd_apic
global boot_pt_apic
global boot_pt_ioapic
boot_pml4:          resb 4096
boot_pdpt_identity: resb 4096
boot_pdpt_direct:   resb 4096
boot_pdpt_kernel:   resb 4096
boot_pd_identity:   resb 4096
boot_pd_direct:     resb 4096
boot_pd_kernel:     resb 4096
boot_pd_apic:       resb 4096
boot_pt_apic:       resb 4096
boot_pt_ioapic:     resb 4096

section .boot.rodata
align 4
top_table_list:
    dd boot_pml4, boot_pdpt_identity, boot_pdpt_direct, boot_pdpt_kernel
    dd boot_pd_apic, boot_pt_apic, boot_pt_ioapic
pd_table_list:
    dd boot_pd_identity, boot_pd_direct, boot_pd_kernel

section .boot.text
bits 32
global build_page_tables
build_page_tables:
    ; clear the PML4 and the three page directory pointers, a stale present bit
    ; left by the loader would map memory nobody asked for
    mov esi, top_table_list
    mov edx, 7
.zero_tables:
    mov edi, [esi]
    xor eax, eax
    mov ecx, 1024                       ; 4096 bytes, four bytes at a time
    rep stosd
    add esi, 4
    dec edx
    jnz .zero_tables

    ; fill the three page directories, each describes the first gibibyte of
    ; physical memory as 512 frames of 2 MiB, present, writable and huge
    mov esi, pd_table_list
    mov edx, 3
.fill_directory:
    mov edi, [esi]
    add esi, 4
    xor eax, eax                        ; physical address of the current frame
    xor ecx, ecx
.fill_entry:
    mov ebx, eax
    or  ebx, PAGE_PRESENT | PAGE_RW | PAGE_PS
    mov [edi + ecx * 8], ebx
    add eax, HUGE_2M
    inc ecx
    cmp ecx, PAGE_ENTRIES
    jb .fill_entry
    dec edx
    jnz .fill_directory

    ; three windows on the same physical gibibyte, one directory each, so that a
    ; later change of one mapping never leaks into the two others
    mov eax, boot_pdpt_identity
    or  eax, PAGE_PRESENT | PAGE_RW
    mov [boot_pml4 + 0 * 8], eax        ; identity, virtual address 0
    mov eax, boot_pdpt_direct
    or  eax, PAGE_PRESENT | PAGE_RW
    mov [boot_pml4 + PML4_DIRECT * 8], eax
    mov eax, boot_pdpt_kernel
    or  eax, PAGE_PRESENT | PAGE_RW
    mov [boot_pml4 + PML4_KERNEL * 8], eax

    ; each pointer table hands the whole first gibibyte to its own directory, the
    ; kernel window excepted: 0xFFFFFFFF80000000 sits in the 510th gibibyte of
    ; its last PML4 slot, pointing it at entry 0 would map 0xFFFFFF8000000000
    ; instead and the CPU would page fault on the first instruction fetch
    mov eax, boot_pd_identity
    or  eax, PAGE_PRESENT | PAGE_RW
    mov [boot_pdpt_identity], eax
    mov eax, boot_pd_direct
    or  eax, PAGE_PRESENT | PAGE_RW
    mov [boot_pdpt_direct], eax
    mov eax, boot_pd_kernel
    or  eax, PAGE_PRESENT | PAGE_RW
    mov [boot_pdpt_kernel + PDPT_KERNEL * 8], eax

    ; the local APIC page, reached through the direct map. Three levels, because
    ; the 4 KiB granularity is the point: the device window is one page of
    ; registers, and the frames around it belong to other devices
    mov eax, boot_pd_apic
    or  eax, PAGE_PRESENT | PAGE_RW
    mov [boot_pdpt_direct + PDPT_APIC * 8], eax
    mov eax, boot_pt_apic
    or  eax, PAGE_PRESENT | PAGE_RW
    mov [boot_pd_apic + PD_APIC * 8], eax
    mov eax, LAPIC_PHYS | PAGE_PRESENT | PAGE_RW | PAGE_PCD | PAGE_PWT
    mov [boot_pt_apic + PT_APIC * 8], eax

    ; the I/O APIC page, same directory, the neighbouring entry
    mov eax, boot_pt_ioapic
    or  eax, PAGE_PRESENT | PAGE_RW
    mov [boot_pd_apic + PD_IOAPIC * 8], eax
    mov eax, IOAPIC_PHYS | PAGE_PRESENT | PAGE_RW | PAGE_PCD | PAGE_PWT
    mov [boot_pt_ioapic + PT_IOAPIC * 8], eax
    ret

; F-004 enable_long_mode
; Turns paging on with the tables of F-003, arms Long Mode and lands in 64-bit
; code in the higher half. Does not return: the entry point of the kernel is the
; end of this unit.

; the descriptor table itself belongs to F-005, gdt.asm, and is shared by both

MSR_EFER         equ 0xC0000080
EFER_LME         equ 1 << 8
EFER_NXE         equ 1 << 11
CR4_PAE          equ 1 << 5
CR0_WP           equ 1 << 16
CR0_PG           equ 1 << 31

section .boot.text
bits 32
extern boot_stack_top
extern boot_gdt_pointer32
extern boot_gdt_descriptor
extern load_gdt
extern kernel_entry
global enable_long_mode
enable_long_mode:
    ; PAE must be on before CR3 is allowed to hold a PML4 physical address
    mov eax, cr4
    or  eax, CR4_PAE
    mov cr4, eax

    ; the four level walk starts here, tables built and aligned by F-003
    mov eax, boot_pml4
    mov cr3, eax

    ; LME arms Long Mode, NXE lets the tables carry a no execute bit later on
    mov ecx, MSR_EFER
    rdmsr
    or  eax, EFER_LME | EFER_NXE
    wrmsr

    ; paging on plus write protect, the identity map of F-003 keeps this code
    ; reachable for the few instructions that follow
    mov eax, cr0
    or  eax, CR0_PG | CR0_WP
    mov cr0, eax

    lgdt [boot_gdt_pointer32]

    ; a far jump made in 32-bit mode carries a 32-bit offset, so the target is
    ; the low address of the entry point; the higher half is reached afterwards,
    ; once RIP is wide enough to hold it
    jmp KERNEL_CS:long_mode_entry

; from here the assembler emits 64-bit encodings, the far jump above selected a
; long mode code segment, which is the only way in
bits 64
long_mode_entry:
    ; flat data segments, otherwise every string and stack access uses a stale base
    mov ax, KERNEL_DS
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    mov ss, ax

    ; the boot stack reached through its higher half alias, physical plus the
    ; kernel window base, so the stack pointer is canonical from now on
    mov rax, boot_stack_top
    mov rcx, KERNEL_VIRT_BASE
    add rax, rcx
    mov rsp, rax
    mov rbp, rsp

    ; and the code itself moves on to kernel_entry, which the link already placed in
    ; the window: any symbol of the image is a window address now, so the value needs
    ; no adjustment, only a jump
    ; kernel_entry belongs to F-006 and owns the kernel stack from here on
    mov rax, kernel_entry
    jmp rax

section .note.GNU-stack noalloc noexec nowrite progbits