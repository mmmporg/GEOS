; GEOS boot pagination tables.
; F-003 build_page_tables, four level tables built by hand before Long Mode is on.
; Every table lives in .bss and is 4 KiB aligned, nothing is allocated here.

%include "boot/asm/gdt_selectors.inc"
%include "boot/asm/mem.inc"

PAGE_PRESENT equ 1 << 0
PAGE_RW      equ 1 << 1
PAGE_PS      equ 1 << 7
PAGE_ENTRIES equ 512
HUGE_2M      equ 0x200000

; index of 0xFFFF800000000000 in the PML4, direct physical map
PML4_DIRECT  equ 256
; index of 0xFFFFFFFF80000000 in the PML4, kernel image window
PML4_KERNEL  equ 511
; and its index in the PDPT, 0xFFFFFFFF80000000 >> 30 & 0x1ff, the 510th gibibyte
; of the last PML4 slot, not the first one
PDPT_KERNEL  equ 510

section .bss
align 4096
global boot_pml4
global boot_pdpt_identity
global boot_pdpt_direct
global boot_pdpt_kernel
global boot_pd_identity
global boot_pd_direct
global boot_pd_kernel
boot_pml4:          resb 4096
boot_pdpt_identity: resb 4096
boot_pdpt_direct:   resb 4096
boot_pdpt_kernel:   resb 4096
boot_pd_identity:   resb 4096
boot_pd_direct:     resb 4096
boot_pd_kernel:     resb 4096

section .rodata
align 4
top_table_list:
    dd boot_pml4, boot_pdpt_identity, boot_pdpt_direct, boot_pdpt_kernel
pd_table_list:
    dd boot_pd_identity, boot_pd_direct, boot_pd_kernel

section .text
bits 32
global build_page_tables
build_page_tables:
    ; clear the PML4 and the three page directory pointers, a stale present bit
    ; left by the loader would map memory nobody asked for
    mov esi, top_table_list
    mov edx, 4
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

section .text
bits 32
extern boot_stack_top
extern boot_gdt_pointer32
extern boot_gdt_descriptor
extern load_gdt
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

    ; and the code itself moves to the alias, the identity map served its purpose
    mov rax, kernel_entry
    add rax, rcx
    jmp rax

global kernel_entry
kernel_entry:
    ; the multiboot2 information block address was left in EDI by _start, the
    ; explicit 32-bit write zeroes the upper half of the register
    mov edi, edi

    ; the bootstrap load in enable_long_mode used the physical address of the
    ; table, F-005 reloads it through its higher half alias and revalidates every
    ; segment register while doing so
    mov rbx, rdi
    lea rdi, [rel boot_gdt_descriptor]
    call load_gdt
    mov rdi, rbx

.hold:
    ; deliberate halt, the first C unit takes over from here in F-006
    hlt
    jmp .hold

section .note.GNU-stack noalloc noexec nowrite progbits