; F-038 demo. Calls panic and then tries to keep going.
;
; The line after the call is the test. panic is declared noreturn, and the only way
; to know the attribute is not a comment is to put code behind it that would prove
; otherwise: if `after_panic` ever appears on the wire, the machine returned from
; something that must not return.

    global demo_fatal_run
    global demo_fatal_report

    extern serial_init
    extern serial_write
    extern serial_write_hex
    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern idt_init
    extern panic

section .text
demo_fatal_run:
    push rbp
    mov rbp, rsp

    mov edi, 0x3F8
    call serial_init

    ; the panic prints through the same port, and the tables are set up so that the
    ; trace is what a real dying kernel would produce rather than a bare one
    xor edi, edi
    call cpu_local_init
    call gdt_init
    xor edi, edi
    call tss_init
    call idt_init

    lea rdi, [rel msg_before]
    call serial_write

%ifdef FATAL_NULL_DEMO
    xor edi, edi                      ; a panic with nothing to add
%else
    lea rdi, [rel msg_reason]
%endif
    call panic                        ; never returns

    ; unreachable by construction; its absence on the wire is the proof
    mov qword [rel demo_fatal_report], 1
    lea rdi, [rel msg_after]
    call serial_write

    pop rbp
    ret

section .rodata
msg_before: db "before_panic", 0x0D, 0x0A, 0
msg_reason: db "demo panic message", 0
msg_after:  db "after_panic", 0x0D, 0x0A, 0

section .data
align 8
demo_fatal_report: dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
