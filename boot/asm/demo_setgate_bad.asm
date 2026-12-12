; F-026 negative demo. Asks for a gate at DPL 3, which PC-06 forbids: the request
; must stop inside idt_set_gate rather than install a vector Ring 3 could reach.

    global demo_setgate_bad_run
    global demo_setgate_bad_witness
    global demo_setgate_bad_target

    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern idt_init
    extern idt_set_gate

section .text
demo_setgate_bad_run:
    push rbp
    mov rbp, rsp

    xor edi, edi
    call cpu_local_init
    call gdt_init
    xor edi, edi
    call tss_init
    call idt_init

    mov edi, 0x41
    lea rsi, [rel demo_setgate_bad_target]
    mov edx, 3
    xor ecx, ecx
    call idt_set_gate

    ; unreachable if the rule holds
    mov rax, 0xBAD02600
    mov [rel demo_setgate_bad_witness], rax

.hang:
    hlt
    jmp .hang

demo_setgate_bad_target:
    iretq

section .data
align 8
demo_setgate_bad_witness: dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
