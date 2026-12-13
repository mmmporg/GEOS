; F-030 demo. Turns the unit off, calls lapic_init, and prints what the hardware
; says afterwards. Every number is read back from the APIC page or from the MSR,
; never echoed from a constant, so a write that did not land cannot pass.
;
; The machine is brought up the way the boot path will bring it up -- CPU block,
; table, task segment, gates -- so that a fault here shows as the F-029 panic dump
; instead of a triple fault with nothing on the wire.

    global demo_lapic_run
    global demo_lapic_report

    extern lapic_init
    extern lapic_read
    extern lapic_write
    extern lapic_base
    extern msr_read
    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern idt_init
    extern serial_init
    extern serial_write
    extern serial_write_hex

%macro RECORD 2
    mov [rel demo_lapic_report + %2], rax
%endmacro

%macro EMIT 2
    lea rdi, [rel %1]
    call serial_write
    mov rdi, [rel demo_lapic_report + %2]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write
%endmacro

section .text
demo_lapic_run:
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

    ; the unit is on when GRUB hands over, so switch it off first: the init has to
    ; be what turns it on, not the firmware
    mov edi, 0x0F0
    xor esi, esi
    call lapic_write

    mov edi, 0x0F0
    call lapic_read
    RECORD rax, 0
    EMIT msg_svr_before, 0

    call lapic_init

    mov edi, 0x0F0
    call lapic_read
    RECORD rax, 8
    EMIT msg_svr, 8

    mov edi, 0x080
    call lapic_read
    RECORD rax, 16
    EMIT msg_tpr, 16

    mov edi, 0x320
    call lapic_read
    RECORD rax, 24
    EMIT msg_lvt_timer, 24

    mov edi, 0x330
    call lapic_read
    RECORD rax, 32
    EMIT msg_lvt_thermal, 32

    mov edi, 0x340
    call lapic_read
    RECORD rax, 40
    EMIT msg_lvt_perf, 40

    mov edi, 0x350
    call lapic_read
    RECORD rax, 48
    EMIT msg_lvt_lint0, 48

    mov edi, 0x360
    call lapic_read
    RECORD rax, 56
    EMIT msg_lvt_lint1, 56

    mov edi, 0x370
    call lapic_read
    RECORD rax, 64
    EMIT msg_lvt_error, 64

    ; reads as zero on a machine whose APIC page is not decoded at all, so this is
    ; also the check that the window really is the device
    mov edi, 0x030
    call lapic_read
    RECORD rax, 72
    EMIT msg_version, 72

    mov edi, 0x1B
    call msr_read
    RECORD rax, 80
    EMIT msg_msr, 80

    call lapic_base
    RECORD rax, 88
    EMIT msg_base, 88

    ; a second call must not change anything: the same path runs on every CPU
    call lapic_init
    mov edi, 0x0F0
    call lapic_read
    RECORD rax, 96
    EMIT msg_svr_again, 96

    pop rbp
    ret

section .rodata
msg_svr_before:  db "svr_before ", 0
msg_svr:         db "svr ", 0
msg_tpr:         db "tpr ", 0
msg_lvt_timer:   db "lvt_timer ", 0
msg_lvt_thermal: db "lvt_thermal ", 0
msg_lvt_perf:    db "lvt_perf ", 0
msg_lvt_lint0:   db "lvt_lint0 ", 0
msg_lvt_lint1:   db "lvt_lint1 ", 0
msg_lvt_error:   db "lvt_error ", 0
msg_version:     db "version ", 0
msg_msr:         db "msr ", 0
msg_base:        db "base ", 0
msg_svr_again:   db "svr_again ", 0
msg_nl:          db 0x0D, 0x0A, 0

section .data
align 8
demo_lapic_report: dq 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0

section .note.GNU-stack noalloc noexec nowrite progbits
