; F-020 demo. Asks cpu_current twice and reads %gs:CPU_SELF by hand, so the
; test can compare three answers with the address the linker gave the block.
; Calling init first is not politeness: the demo runs before kernel_main, and GS
; would otherwise still be the boot loader's zero.

    global demo_current_run
    global demo_current_magic
    global demo_current_ptr
    global demo_current_again
    global demo_current_gs
    global demo_current_expected

    extern cpu_local_init
    extern cpu_current
    extern g_cpu_locals

%include "boot/asm/cpu_offsets.inc"

section .text
demo_current_run:
    push rbp
    mov rbp, rsp

    xor edi, edi
    call cpu_local_init

    call cpu_current
    mov [rel demo_current_ptr], rax

    ; a second call: the function must not consume anything, and must not be
    ; able to return a different block while nothing has changed
    call cpu_current
    mov [rel demo_current_again], rax

    ; and the same field read directly, with no C between the CPU and the read
    mov rax, [gs:CPU_SELF]
    mov [rel demo_current_gs], rax

    ; where the linker put the block, computed by the demo rather than by the test
    lea rcx, [rel g_cpu_locals]
    mov [rel demo_current_expected], rcx

    mov rax, 0x600D20C1
    mov [rel demo_current_magic], rax

    pop rbp
    ret

section .data
align 8
demo_current_magic:    dq 0
demo_current_ptr:      dq 0
demo_current_again:    dq 0
demo_current_gs:       dq 0
demo_current_expected: dq 0

section .note.GNU-stack noalloc noexec nowrite progbits