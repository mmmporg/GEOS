; F-022 demo. Initialises the CPU block, rebuilds the table, initialises the TSS,
; then reads back what the processor and memory now hold: the task register, the
; descriptor as the table carries it, the structure behind it, and the GS block
; that a careless reload would have taken with it.

    global demo_tss_run
    global demo_tss_magic
    global demo_tss_tr
    global demo_tss_iopb
    global demo_tss_rsp0
    global demo_tss_ist0
    global demo_tss_limit
    global demo_tss_access
    global demo_tss_base
    global demo_tss_gs
    global demo_tss_block

    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern gdt64
    extern tss64

%include "boot/asm/cpu_offsets.inc"

section .text
demo_tss_run:
    push rbp
    mov rbp, rsp
    push rbx
    sub rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8

    xor edi, edi
    call cpu_local_init

    ; the table first, since tss_init writes into a slot of it: this is the order
    ; the boot sequence will use
    call gdt_init

    xor edi, edi
    call tss_init

    xor rax, rax
    str ax
    mov [rel demo_tss_tr], rax

    ; the structure itself
    mov rbx, tss64
    movzx rax, word [rbx + 102]
    mov [rel demo_tss_iopb], rax
    mov rax, [rbx + 4]
    mov [rel demo_tss_rsp0], rax
    mov rax, [rbx + 36]
    mov [rel demo_tss_ist0], rax

    ; and the descriptor, reassembled the way the processor would read it
    mov rbx, gdt64
    movzx rax, word [rbx + 0x28]
    mov [rel demo_tss_limit], rax

    movzx rax, byte [rbx + 0x2d]
    mov [rel demo_tss_access], rax

    mov rcx, [rbx + 0x28]
    mov rax, rcx
    shr rax, 16
    and rax, 0xFFFFFF          ; base bits 23:0
    mov rdx, rcx
    shr rdx, 56
    shl rdx, 24                ; base bits 31:24
    or rax, rdx
    mov edx, [rbx + 0x30]      ; base bits 63:32
    shl rdx, 32
    or rax, rdx
    mov [rel demo_tss_base], rax

    ; the two things the previous units depend on
    mov rax, [gs:CPU_SELF]
    mov [rel demo_tss_gs], rax
    mov rax, [gs:CPU_TSS]
    mov [rel demo_tss_block], rax

    mov rax, 0x600D22E1
    mov [rel demo_tss_magic], rax

    add rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    pop rbx
    pop rbp
    ret

section .data
align 8
demo_tss_magic:  dq 0
demo_tss_tr:     dq 0
demo_tss_iopb:   dq 0
demo_tss_rsp0:   dq 0
demo_tss_ist0:   dq 0
demo_tss_limit:  dq 0
demo_tss_access: dq 0
demo_tss_base:   dq 0
demo_tss_gs:     dq 0
demo_tss_block:  dq 0

section .note.GNU-stack noalloc noexec nowrite progbits