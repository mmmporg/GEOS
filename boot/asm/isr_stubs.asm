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
global idt64_end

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

; ---------------------------------------------------------------------------
; F-025: one stub per vector.
;
; Every vector needs its own entry point, because the number of the vector is not
; in any register when the CPU arrives: it is either implied by the instruction
; (int3, int n) or not known at all (an external interrupt). Pushing it here is
; what lets one common path tell them apart.
;
; The frame the stubs build is fixed: a dummy error code where the CPU pushed none,
; then the vector. From then on every vector has the same stack shape, which is the
; only way a single common entry can read it. The sheet names these two macros
; ISR_STUB_NOERR and ISR_STUB_ERR and fixes exactly that role.

section .text

%macro ISR_STUB_NOERR 1
isr_stub_%1:
    push qword 0                ; no error code from the CPU: keep the frame uniform
    push qword %1               ; the vector, the only thing that names the cause
    jmp isr_common
%endmacro

%macro ISR_STUB_ERR 1
isr_stub_%1:
    push qword %1               ; the CPU already pushed its error code
    jmp isr_common
%endmacro

; the vectors whose error code the CPU pushes itself. A stub that pushed a second
; one would shift the frame and make the return address read as a selector.
%macro ISR_STUB 1
%if %1 = 8 || %1 = 10 || %1 = 11 || %1 = 12 || %1 = 13 || %1 = 14 || %1 = 17 || %1 = 21 || %1 = 29 || %1 = 30
    ISR_STUB_ERR %1
%else
    ISR_STUB_NOERR %1
%endif
%endmacro

%assign vec 0
%rep VEC_COUNT
    ISR_STUB vec
%assign vec vec + 1
%endrep

; The landing point of every vector, until F-028 dispatches. It records which
; vector arrived and how many have, then parks: an interrupt answered by silence is
; a bug that hides, and these two fields are what a test reads.
;
; What it deliberately does not do yet: no SAVE_ALL, no interrupt_frame_t, no EOI.
; SAVE_ALL is F-028's frame and the sheet fixes its order register by register.
global isr_common
isr_common:
    mov rax, [rsp]              ; the vector the stub pushed
    mov [rel g_isr_last_vector], rax
    inc qword [rel g_isr_count]
.hang:
    cli
    hlt
    jmp .hang

section .rodata
align 8
; the table idt_init walks: index is the vector, value is its entry point
global isr_stub_table
isr_stub_table:
%assign vec 0
%rep VEC_COUNT
    dq isr_stub_ %+ vec
%assign vec vec + 1
%endrep

section .data
align 8
global g_isr_last_vector
g_isr_last_vector: dq 0
global g_isr_count
g_isr_count:       dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
