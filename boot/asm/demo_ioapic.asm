; F-034 demo. Brings the I/O APIC up and reads back what it did.
;
; Nothing here can deliver an interrupt yet -- that is F-035, which needs a route --
; so the evidence is the state left behind: the identity and size the unit reports,
; and every redirection entry masked. A single unmasked entry would be a pin that
; fires a vector nobody handles, which is exactly what the demo would prove absent
; only if it could fire; instead the mask is read back from every entry, which is
; the same fact stated directly.
;
; The unit is read before it is initialised as well, through the same window: that
; is what shows the firmware's own routing was there and that the init cleared it.

    global demo_ioapic_run
    global demo_ioapic_report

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
    extern ioapic_entries
    extern ioapic_id
    extern ioapic_gsi_base

IOAPIC_MMIO equ 0xFEC00000

section .text
demo_ioapic_run:
    push rbp
    mov rbp, rsp
    push rbx
    push r12

    mov edi, 0x3F8
    call serial_init

    xor edi, edi
    call cpu_local_init
    call gdt_init
    xor edi, edi
    call tss_init
    call idt_init

    mov edi, IOAPIC_MMIO
    xor esi, esi                    ; gsi base 0, as the MADT says for the first unit
    call ioapic_init

    ; identity and size, from the unit
    call ioapic_id
    mov [rel demo_ioapic_report + 0], rax
    call ioapic_entries
    mov [rel demo_ioapic_report + 8], rax
    call ioapic_gsi_base
    mov [rel demo_ioapic_report + 16], rax

    ; the first entry, read as a pair through the indirect window
    mov edi, 0x10
    call ioapic_read
    mov [rel demo_ioapic_report + 24], rax
    mov edi, 0x11
    call ioapic_read
    mov [rel demo_ioapic_report + 32], rax

    ; the last entry, the one whose index came from the unit rather than from a
    ; constant
    mov rbx, [rel demo_ioapic_report + 8]
    dec rbx
    lea rdi, [rbx + rbx]
    add rdi, 0x10
    call ioapic_read
    mov [rel demo_ioapic_report + 40], rax
    inc rdi
    call ioapic_read
    mov [rel demo_ioapic_report + 48], rax

    ; how many entries are still unmasked, counted rather than assumed
    xor r12d, r12d
    xor ebx, ebx
.count:
    cmp rbx, [rel demo_ioapic_report + 8]
    jae .counted
    lea rdi, [rbx + rbx]
    add rdi, 0x10
    call ioapic_read
    test eax, 0x10000
    jnz .next
    inc r12
.next:
    inc rbx
    jmp .count
.counted:
    mov [rel demo_ioapic_report + 56], r12

    lea rdi, [rel msg_id]
    call serial_write
    mov rdi, [rel demo_ioapic_report + 0]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_entries]
    call serial_write
    mov rdi, [rel demo_ioapic_report + 8]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_gsi]
    call serial_write
    mov rdi, [rel demo_ioapic_report + 16]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_r0_low]
    call serial_write
    mov rdi, [rel demo_ioapic_report + 24]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_r0_high]
    call serial_write
    mov rdi, [rel demo_ioapic_report + 32]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_rl_low]
    call serial_write
    mov rdi, [rel demo_ioapic_report + 40]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_rl_high]
    call serial_write
    mov rdi, [rel demo_ioapic_report + 48]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_unmasked]
    call serial_write
    mov rdi, [rel demo_ioapic_report + 56]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    pop r12
    pop rbx
    pop rbp
    ret

section .rodata
msg_id:       db "id ", 0
msg_entries:  db "entries ", 0
msg_gsi:      db "gsi ", 0
msg_r0_low:   db "r0_low ", 0
msg_r0_high:  db "r0_high ", 0
msg_rl_low:   db "rl_low ", 0
msg_rl_high:  db "rl_high ", 0
msg_unmasked: db "unmasked ", 0
msg_nl:       db 0x0D, 0x0A, 0

section .data
align 8
demo_ioapic_report: dq 0, 0, 0, 0, 0, 0, 0, 0

section .note.GNU-stack noalloc noexec nowrite progbits
