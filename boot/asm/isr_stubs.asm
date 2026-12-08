; GEOS interrupt descriptor plumbing.
; F-007 load_idt, plus the storage the table will occupy and the descriptor that
; points at it. The entries stay empty on purpose: idt_init (F-025) installs the
; 256 stubs, this unit only makes sure the register is loaded and observable.

%include "boot/asm/gdt_selectors.inc"
%include "boot/asm/mem.inc"

; reference sheet section 3.4
VEC_COUNT      equ 256
IDT_ENTRY_SIZE equ 16

section .bss
; the CPU walks the table by address, the 4 KiB alignment keeps it on one page
align 4096
global idt64
idt64:
    resb VEC_COUNT * IDT_ENTRY_SIZE
idt64_end:

section .rodata
align 8
; ten byte descriptor, the idtr_t layout of the reference sheet, loaded through
; the higher half alias
global boot_idt_descriptor
boot_idt_descriptor:
    dw idt64_end - idt64 - 1
    dq idt64 + KERNEL_VIRT_BASE

section .text
bits 64
global load_idt
; void load_idt(const idtr_t *descriptor)
; RDI carries the descriptor, System V. Only the IDTR is written, no other
; register and no flag is touched, so the caller keeps its state.
load_idt:
    lidt [rdi]
    ret

section .note.GNU-stack noalloc noexec nowrite progbits