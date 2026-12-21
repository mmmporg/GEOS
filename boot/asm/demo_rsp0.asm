; F-023 demo. Brings up CPU 0 and CPU 1, gives each a different ring 0 stack
; through tss_set_rsp0, then reads the segments back from memory and through the
; per-CPU block: the store must land on one CPU only, must not disturb the field
; next to it, and must leave the array alone when the index is past the end.

    global demo_rsp0_run
    global demo_rsp0_magic
    global demo_rsp0_cpu0
    global demo_rsp0_cpu1
    global demo_rsp0_block0
    global demo_rsp0_iopb0
    global demo_rsp0_ist0
    global demo_rsp0_after
    global demo_rsp0_tail

    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern tss_set_rsp0
    extern tss64

%include "boot/asm/cpu_offsets.inc"

%define STACK0 0xA11CE00000001230
%define STACK1 0xB0B0000000004560

section .text
demo_rsp0_run:
    push rbp
    mov rbp, rsp
    push rbx
    sub rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8

    xor edi, edi
    call cpu_local_init

    call gdt_init

    ; two segments, so that a store aimed at one is visible as absent from the
    ; other. CPU 1 first: tss_init also records the segment in the per-CPU block,
    ; and the block read below must end up naming CPU 0, the one this code runs on
    mov edi, 1
    call tss_init
    xor edi, edi
    call tss_init

    ; CPU 0 gets STACK0, CPU 1 gets STACK1
    xor edi, edi
    mov rsi, STACK0
    call tss_set_rsp0
    mov edi, 1
    mov rsi, STACK1
    call tss_set_rsp0

    mov rbx, tss64
    mov rax, [rbx + 4]
    mov [rel demo_rsp0_cpu0], rax
    mov rax, [rbx + 104 + 4]
    mov [rel demo_rsp0_cpu1], rax

    ; the same field, reached the way the scheduler will reach it: block first
    mov rax, [gs:CPU_TSS]
    mov rax, [rax + 4]
    mov [rel demo_rsp0_block0], rax

    ; neighbours untouched: the I/O bitmap offset four fields down, and the first
    ; IST slot, which a whole-structure copy would have carried along
    movzx rax, word [rbx + 102]
    mov [rel demo_rsp0_iopb0], rax
    mov rax, [rbx + 36]
    mov [rel demo_rsp0_ist0], rax

    ; an index past the table must write nothing at all: aim far outside and read
    ; CPU 0 back, then read the last segment of the array, which must stay zeroed
    mov edi, 64
    mov rsi, 0xDEADDEADDEADDEAD
    call tss_set_rsp0
    mov rbx, tss64
    mov rax, [rbx + 4]
    mov [rel demo_rsp0_after], rax
    mov rax, [rbx + 31 * 104 + 4]
    mov [rel demo_rsp0_tail], rax

    mov rax, 0x600D23E1
    mov [rel demo_rsp0_magic], rax

    add rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    pop rbx
    pop rbp
    ret

section .data
align 8
demo_rsp0_magic:  dq 0
demo_rsp0_cpu0:   dq 0
demo_rsp0_cpu1:   dq 0
demo_rsp0_block0: dq 0
demo_rsp0_iopb0:  dq 0
demo_rsp0_ist0:   dq 0
demo_rsp0_after:  dq 0
demo_rsp0_tail:   dq 0

section .note.GNU-stack noalloc noexec nowrite progbits