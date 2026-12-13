; F-031 demo. Arms the local APIC timer in periodic mode -- the only interrupt
; source that exists before F-032 and F-034 -- and lets it fire until it has been
; delivered several times.
;
; The point is that it can only be delivered several times if something
; acknowledges each one. The handler records the in service register before the
; acknowledgement and the interrupted code records it after, so the two numbers say
; both that the interrupt was really in service and that the acknowledgement freed
; the slot. A missing EOI would show as a count of one and an in service bit that
; never clears.

    global demo_eoi_run
    global demo_eoi_report

    extern serial_init
    extern serial_write
    extern serial_write_hex
    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern idt_init
    extern lapic_init
    extern lapic_read
    extern lapic_write
    extern isr_register

section .text

; void demo_eoi_handler(interrupt_frame_t *frame)
demo_eoi_handler:
    push rbx
    mov rbx, rdi

    cmp qword [rel demo_eoi_report + 8], 0
    jne .count

    ; first delivery: what the frame says, and what the unit says is in service
    mov rax, [rbx + 120]
    mov [rel demo_eoi_report + 16], rax
    mov edi, 0x120                  ; in service register, vectors 64..95
    call lapic_read
    mov [rel demo_eoi_report + 0], rax

.count:
    inc qword [rel demo_eoi_report + 8]
    pop rbx
    ret

demo_eoi_run:
    push rbp
    mov rbp, rsp

    mov edi, 0x3F8
    call serial_init

    xor edi, edi
    call cpu_local_init
    call gdt_init
    xor edi, edi
    call tss_init
    call idt_init
    call lapic_init

    mov edi, 0x40
    lea rsi, [rel demo_eoi_handler]
    call isr_register

    ; divide by one, periodic, vector 0x40, unmasked
    mov edi, 0x3E0
    mov esi, 0x0B
    call lapic_write
    mov edi, 0x320
    mov esi, 0x00020040
    call lapic_write
    mov edi, 0x380
    mov esi, 20000
    call lapic_write

    sti
.wait:
    cmp qword [rel demo_eoi_report + 8], 3
    jae .done
    pause
    jmp .wait

.done:
    cli
    ; stop the source, so nothing arrives between the measurement and the print
    mov edi, 0x320
    mov esi, 0x10000
    call lapic_write

    mov edi, 0x120
    call lapic_read
    mov [rel demo_eoi_report + 24], rax

    lea rdi, [rel msg_count]
    call serial_write
    mov rdi, [rel demo_eoi_report + 8]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_isr_handler]
    call serial_write
    mov rdi, [rel demo_eoi_report + 0]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_vec]
    call serial_write
    mov rdi, [rel demo_eoi_report + 16]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_isr_after]
    call serial_write
    mov rdi, [rel demo_eoi_report + 24]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    pop rbp
    ret

section .rodata
msg_count:       db "count ", 0
msg_isr_handler: db "isr_handler ", 0
msg_vec:         db "vec ", 0
msg_isr_after:   db "isr_after ", 0
msg_nl:          db 0x0D, 0x0A, 0

section .data
align 8
demo_eoi_report: dq 0, 0, 0, 0

section .note.GNU-stack noalloc noexec nowrite progbits
