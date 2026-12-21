; F-035 demo. Routes an external line and lets the hardware pull it.
;
; The proof a route works cannot be the entry's contents alone: a masked entry and a
; correct unmasked entry differ by one bit and both look plausible. So the demo takes
; the one external source this machine has -- the serial port's transmit register
; empty condition, IRQ 4 on the ISA bus -- routes it, arms it, enables it in the
; UART, and waits for the handler. If the route, the destination, the vector or the
; mask were wrong, nothing arrives.
;
; The override is exercised too, with a line that has no device on it: IRQ 3 is told
; to land on GSI 11, so the entry that must change is 11 and the entry that must not
; is 3.

    global demo_route_run
    global demo_route_report

    extern serial_init
    extern serial_write
    extern serial_write_hex
    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern idt_init
    extern ioapic_init
    extern ioapic_read
    extern ioapic_write
    extern ioapic_route
    extern ioapic_add_iso
    extern ioapic_gsi_of
    extern isr_register

IOAPIC_MMIO equ 0xFEC00000
UART_BASE   equ 0x3F8

section .text

; void demo_route_handler(interrupt_frame_t *frame)
demo_route_handler:
    push rbx
    mov rbx, rdi

    ; silence the source: the transmit register stays empty, so a level style
    ; condition would re-assert on every acknowledgement without this
    mov dx, UART_BASE + 1
    xor al, al
    out dx, al

    mov rax, [rbx + 120]
    mov [rel demo_route_report + 56], rax

    inc qword [rel demo_route_report + 64]
    pop rbx
    ret

demo_route_run:
    push rbp
    mov rbp, rsp
    push rbx
    sub rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8

    mov edi, UART_BASE
    call serial_init

    xor edi, edi
    call cpu_local_init
    call gdt_init
    xor edi, edi
    call tss_init
    call idt_init

    mov edi, IOAPIC_MMIO
    xor esi, esi
    call ioapic_init

    ; the handler must exist before any pin can deliver it
    mov edi, 0x42
    lea rsi, [rel demo_route_handler]
    call isr_register

    ; entry 4 before any route: masked, straight out of ioapic_init
    mov edi, 0x18
    call ioapic_read
    mov [rel demo_route_report + 0], rax

    ; the override: IRQ 3 is told it is GSI 11
    xor edi, edi
    mov esi, 3
    mov edx, 11
    xor ecx, ecx
    call ioapic_add_iso

    mov edi, 3
    call ioapic_gsi_of
    mov [rel demo_route_report + 8], rax

    mov edi, 3
    mov esi, 0x43
    xor edx, edx
    call ioapic_route

    ; entry 3 untouched, entry 11 carrying what the route wrote
    mov edi, 0x16
    call ioapic_read
    mov [rel demo_route_report + 16], rax
    mov edi, 0x26
    call ioapic_read
    mov [rel demo_route_report + 24], rax

    ; and the real line: IRQ 4 to vector 0x42 on CPU 0
    mov edi, 4
    mov esi, 0x42
    xor edx, edx
    call ioapic_route

    mov edi, 0x18
    call ioapic_read
    mov [rel demo_route_report + 32], rax
    mov edi, 0x19
    call ioapic_read
    mov [rel demo_route_report + 40], rax

    ; the UART asserts the line by being told to interrupt on an empty transmitter
    mov dx, UART_BASE + 1
    mov al, 0x02
    out dx, al

    sti
.wait:
    cmp qword [rel demo_route_report + 64], 1
    jae .done
    pause
    jmp .wait

.done:
    cli
    ; mask the line again, so nothing arrives between the measurement and the print
    mov edi, 0x18
    mov esi, 0x10042
    call ioapic_write
    lea rdi, [rel msg_e4_before]
    call serial_write
    mov rdi, [rel demo_route_report + 0]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_gsi3]
    call serial_write
    mov rdi, [rel demo_route_report + 8]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_e3]
    call serial_write
    mov rdi, [rel demo_route_report + 16]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_e11]
    call serial_write
    mov rdi, [rel demo_route_report + 24]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_e4_low]
    call serial_write
    mov rdi, [rel demo_route_report + 32]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_e4_high]
    call serial_write
    mov rdi, [rel demo_route_report + 40]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_vec]
    call serial_write
    mov rdi, [rel demo_route_report + 56]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_count]
    call serial_write
    mov rdi, [rel demo_route_report + 64]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    add rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    pop rbx
    pop rbp
    ret

section .rodata
msg_e4_before: db "e4_before ", 0
msg_gsi3:      db "gsi3 ", 0
msg_e3:        db "e3 ", 0
msg_e11:       db "e11 ", 0
msg_e4_low:    db "e4_low ", 0
msg_e4_high:   db "e4_high ", 0
msg_vec:       db "vec ", 0
msg_count:     db "count ", 0
msg_nl:        db 0x0D, 0x0A, 0

section .data
align 8
demo_route_report: dq 0, 0, 0, 0, 0, 0, 0, 0, 0

section .note.GNU-stack noalloc noexec nowrite progbits
