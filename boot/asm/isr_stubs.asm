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
; ten byte descriptor, the idtr_t layout of the reference sheet. The table is linked
; in the window, so the base is the symbol itself, and every space carries that window
global boot_idt_descriptor
boot_idt_descriptor:
    dw idt64_end - idt64 - 1
    dq idt64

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

; F-028: the one path every vector reaches.
;
; SAVE_ALL and RESTORE_ALL are the two macros the sheet fixes by name, and their
; order is the order of interrupt_frame_t in section 2.1 -- the struct declares
; r15 first at offset 0, so r15 is pushed last, because the stack grows down. Any
; reordering here silently swaps two registers in every handler and in every
; context switch that later copies this frame.
;
; The C side receives rsp, which by then points at the frame, and never enables
; interrupts: an interrupt gate already cleared IF on entry, and nothing here
; sets it again (EP-08, PC-14). A handler that runs with IF set may be interrupted
; by the same vector it is answering.
%macro SAVE_ALL 0
    push rax
    push rbx
    push rcx
    push rdx
    push rsi
    push rdi
    push rbp
    push r8
    push r9
    push r10
    push r11
    push r12
    push r13
    push r14
    push r15
%endmacro

%macro RESTORE_ALL 0
    pop r15
    pop r14
    pop r13
    pop r12
    pop r11
    pop r10
    pop r9
    pop r8
    pop rbp
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rbx
    pop rax
%endmacro

extern isr_dispatch

global isr_common
isr_common:
    cld                         ; the ABI wants DF clear, and a handler may assume it
    SAVE_ALL
    mov rdi, rsp                ; the frame, as interrupt_frame_t describes it
    call isr_dispatch
    RESTORE_ALL
    add rsp, 16                 ; the vector and the error code the stub pushed
    iretq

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

; the two counters that used to live here moved into isr_dispatch.c with the
; dispatch itself: one definition, and it is the one that increments them

section .note.GNU-stack noalloc noexec nowrite progbits
