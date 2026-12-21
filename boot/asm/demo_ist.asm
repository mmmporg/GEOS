; F-024 demo. Installs three IST stacks on CPU 0 and reads the seven slots back
; out of the segment: the three that were written, the four that were not, and the
; fields next door, which a wrong index would have taken instead.

    global demo_ist_run
    global demo_ist_magic
    global demo_ist_1
    global demo_ist_2
    global demo_ist_3
    global demo_ist_block1
    global demo_ist_4
    global demo_ist_rsp0
    global demo_ist_iopb

    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern tss_set_ist
    extern tss64

%include "boot/asm/cpu_offsets.inc"

; #DF, NMI, #MC: three distinct tops, far enough apart to be told apart in a dump
%define IST1_TOP 0x0000000015DF0000
%define IST2_TOP 0x0000000015E00000
%define IST3_TOP 0x0000000015E10000

section .text
demo_ist_run:
    push rbp
    mov rbp, rsp
    push rbx
    sub rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8

    xor edi, edi
    call cpu_local_init
    call gdt_init
    xor edi, edi
    call tss_init

    ; index 1, 2, 3 in the sheet's numbering, which are slots 0, 1, 2 of the array
    mov edi, 1
    mov rsi, IST1_TOP
    call tss_set_ist
    mov edi, 2
    mov rsi, IST2_TOP
    call tss_set_ist
    mov edi, 3
    mov rsi, IST3_TOP
    call tss_set_ist

    ; the array starts at offset 36 and every entry is eight bytes
    mov rbx, tss64
    mov rax, [rbx + 36]
    mov [rel demo_ist_1], rax
    mov rax, [rbx + 44]
    mov [rel demo_ist_2], rax
    mov rax, [rbx + 52]
    mov [rel demo_ist_3], rax

    ; slot 4 was never written: a write at the wrong index lands here
    mov rax, [rbx + 60]
    mov [rel demo_ist_4], rax

    ; the same first slot, reached the way a gate handler would: block first
    mov rax, [gs:CPU_TSS]
    mov rax, [rax + 36]
    mov [rel demo_ist_block1], rax

    ; and the two fields that bracket the array, to prove the write stayed inside
    mov rax, [rbx + 4]
    mov [rel demo_ist_rsp0], rax
    movzx rax, word [rbx + 102]
    mov [rel demo_ist_iopb], rax

    mov rax, 0x600D24E1
    mov [rel demo_ist_magic], rax

    add rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    pop rbx
    pop rbp
    ret

section .data
align 8
demo_ist_magic:  dq 0
demo_ist_1:      dq 0
demo_ist_2:      dq 0
demo_ist_3:      dq 0
demo_ist_block1: dq 0
demo_ist_4:      dq 0
demo_ist_rsp0:   dq 0
demo_ist_iopb:   dq 0

section .note.GNU-stack noalloc noexec nowrite progbits