; F-033 demo. Sends an interrupt to the CPU that sends it and watches it arrive.
;
; A self IPI is the only delivery this machine can prove: the second CPU does not
; exist yet (F-040 and later), and the message is addressed by APIC id, which this
; unit learnt from CPUID at boot rather than from the index. Because the sender is
; the receiver, arrival is directly observable -- the handler runs -- and so is the
; register the message was built in, which keeps the vector and the mode bits it was
; given.
;
; The send happens with interrupts off on purpose. Nothing is lost: a message to
; oneself stays pending until the flags allow it to be taken, so `sti` is part of a
; working send, not a race against it.

    global demo_ipi_run
    global demo_ipi_report

    extern serial_init
    extern serial_write
    extern serial_write_hex
    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern idt_init
    extern lapic_init
    extern lapic_read
    extern lapic_send_ipi
    extern isr_register

section .text

; void demo_ipi_handler(interrupt_frame_t *frame)
demo_ipi_handler:
    push rbx
    mov rbx, rdi

    mov rax, [rbx + 120]            ; vector at offset 120
    mov [rel demo_ipi_report + 24], rax

    inc qword [rel demo_ipi_report + 32]
    pop rbx
    ret

demo_ipi_run:
    push rbp
    mov rbp, rsp
    push rbx
    sub rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8

    mov edi, 0x3F8
    call serial_init

    xor edi, edi
    call cpu_local_init
    call gdt_init
    xor edi, edi
    call tss_init
    call idt_init
    call lapic_init

    mov edi, 0x41
    lea rsi, [rel demo_ipi_handler]
    call isr_register

    ; what the command register says before anything is sent
    mov edi, 0x300
    call lapic_read
    mov [rel demo_ipi_report + 0], rax

    xor edi, edi                    ; CPU 0
    mov esi, 0x41
    call lapic_send_ipi

    ; the low half keeps what was written, minus the status bit
    mov edi, 0x300
    call lapic_read
    mov [rel demo_ipi_report + 8], rax
    and eax, 0x1000
    mov [rel demo_ipi_report + 16], rax

    sti
.wait:
    cmp qword [rel demo_ipi_report + 32], 1
    jae .done
    pause
    jmp .wait

.done:
    cli

    lea rdi, [rel msg_icr_before]
    call serial_write
    mov rdi, [rel demo_ipi_report + 0]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_icr_low]
    call serial_write
    mov rdi, [rel demo_ipi_report + 8]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_pending]
    call serial_write
    mov rdi, [rel demo_ipi_report + 16]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_vec]
    call serial_write
    mov rdi, [rel demo_ipi_report + 24]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_count]
    call serial_write
    mov rdi, [rel demo_ipi_report + 32]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    add rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    pop rbx
    pop rbp
    ret

section .rodata
msg_icr_before: db "icr_before ", 0
msg_icr_low:    db "icr_low ", 0
msg_pending:    db "pending ", 0
msg_vec:        db "vec ", 0
msg_count:      db "count ", 0
msg_nl:         db 0x0D, 0x0A, 0

section .data
align 8
demo_ipi_report: dq 0, 0, 0, 0, 0

section .note.GNU-stack noalloc noexec nowrite progbits
