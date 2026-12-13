; F-029 demo. Reads one canonical address that the boot page tables never map, so
; the processor raises #PF before any of our code runs. No handler is registered:
; the dispatcher's unclaimed branch is what calls isr_panic, which is the wiring
; the panic path is meant to have.
;
; The witness after the load is what says the machine did not resume. Everything
; else -- the register dump, CR2, the banner -- is text, and text is checked by
; looking for it.

    global demo_panic_run
    global demo_panic_witness
    global demo_panic_fault_site

    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern idt_init
    extern serial_init

section .text
demo_panic_run:
    push rbp
    mov rbp, rsp

    xor edi, edi
    call cpu_local_init
    call gdt_init
    xor edi, edi
    call tss_init
    call idt_init

    mov edi, 0x3F8
    call serial_init

    ; canonical (bit 47 clear, bits 63:47 equal to it) and outside the identity
    ; map, which stops at 1 GiB
    mov rax, 0x0000100000000000
demo_panic_fault_site:
    mov rbx, [rax]

    ; unreachable: no handler is registered for vector 14, so the panic never returns
    mov rax, 0xBAD02900
    mov [rel demo_panic_witness], rax

.hang:
    hlt
    jmp .hang

section .data
align 8
demo_panic_witness: dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
