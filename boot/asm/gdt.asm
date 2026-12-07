; GEOS descriptor table.
; F-005 load_gdt, the table used from Long Mode onwards, and the reload of every
; segment register from it.

%include "boot/asm/gdt_selectors.inc"
%include "boot/asm/mem.inc"

section .rodata
align 8
global gdt64
gdt64:
    ; index 0, null. The CPU rejects the whole table without it.
    dq 0x0000000000000000
    ; index 1 KERNEL_CS, ring 0 code, access 0x9a, granularity 0x20: L=1, so 64-bit
    dq 0x00A09A000000FFFF
    ; index 2 KERNEL_DS, ring 0 data, access 0x92, granularity 0xc0: G=1, D=1
    dq 0x00C092000000FFFF
    ; index 3 USER_DS, ring 3 data, access 0xf2, granularity 0xc0
    dq 0x00C0F2000000FFFF
    ; index 4 USER_CS, ring 3 code, access 0xfa, granularity 0x20: L=1
    dq 0x00A0FA000000FFFF
    ; index 5 and 6 stay empty until F-008 installs the 16 byte TSS descriptor
gdt64_end:

; six byte pointer, read by the 32-bit lgdt of enable_long_mode where a 64-bit
; base does not fit
global boot_gdt_pointer32
boot_gdt_pointer32:
    dw gdt64_end - gdt64 - 1
    dd gdt64

; ten byte descriptor, the gdtr_t layout of the reference sheet: limit then base,
; read by load_gdt once the code lives in the higher half
global boot_gdt_descriptor
boot_gdt_descriptor:
    dw gdt64_end - gdt64 - 1
    dq gdt64 + KERNEL_VIRT_BASE

section .text
bits 64
global load_gdt
; void load_gdt(const gdtr_t *descriptor)
; RDI carries the descriptor, System V. No other register is touched, the caller
; keeps its own state across the reload.
load_gdt:
    lgdt [rdi]

    ; CS is only writable by a far transfer. The far return also revalidates the
    ; descriptor just loaded, so a wrong selector faults here and not later.
    lea rax, [rel .reloaded]
    push KERNEL_CS
    push rax
    retfq

.reloaded:
    ; the data segments are loaded one by one, a null or stale base would make
    ; every later memory access wrong without any fault
    mov ax, KERNEL_DS
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    mov ss, ax
    ret

section .note.GNU-stack noalloc noexec nowrite progbits