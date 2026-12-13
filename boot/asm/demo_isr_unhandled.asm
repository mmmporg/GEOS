; F-028 negative demo. A vector nobody claimed must not be resumed: the dispatcher
; records it and parks, so the witness after the interrupt stays untouched.

    global demo_isr_unhandled_run
    global demo_isr_unhandled_witness

    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern idt_init

section .text
demo_isr_unhandled_run:
    push rbp
    mov rbp, rsp

    xor edi, edi
    call cpu_local_init
    call gdt_init
    xor edi, edi
    call tss_init
    call idt_init

    mov eax, 0x60
    int 0x60

    ; unreachable: no handler was registered for 0x60
    mov rax, 0xBAD02800
    mov [rel demo_isr_unhandled_witness], rax

.hang:
    hlt
    jmp .hang

section .data
align 8
demo_isr_unhandled_witness: dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
