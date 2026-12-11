; F-024 negative demo. Calls tss_set_ist with slot 0, which does not exist, and
; then tries to write a witness. If the assertion works, the witness stays zero
; and the CPU never reaches the store: the assertion is checked by its effect,
; not by its disassembly.

    global demo_ist_bad_run
    global demo_ist_bad_magic

    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern tss_set_ist

section .text
demo_ist_bad_run:
    push rbp
    mov rbp, rsp

    xor edi, edi
    call cpu_local_init
    call gdt_init
    xor edi, edi
    call tss_init

    ; slot 0 is "no stack switch", not IST1, and the sheet makes it a programme
    ; error rather than a silent write into rsp0
    xor edi, edi
    mov rsi, 0x0000000015DF0000
    call tss_set_ist

    ; only reached if the assertion failed to stop the machine
    mov rax, 0x600D24BA
    mov [rel demo_ist_bad_magic], rax

    pop rbp
    ret

section .data
align 8
demo_ist_bad_magic: dq 0

section .note.GNU-stack noalloc noexec nowrite progbits