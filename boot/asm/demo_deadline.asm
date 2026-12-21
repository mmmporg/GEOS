; F-032 demo. Arms the one shot timer and measures what this machine can actually
; show: that the counter the deadline is expressed in is real and advancing, that
; arming and cancelling do not disturb the unit, and whether the MSR keeps the
; value at all.
;
; The last question has an uncomfortable answer here and the demo prints it rather
; than hiding it: under QEMU's TCG, MSR 0x6E0 reads back as zero after being
; written, and no interrupt ever arrives. QEMU's userspace local APIC does not
; implement TSC deadline mode; the in kernel APIC does, and that needs KVM, which
; this test machine does not have. So delivery is not observable here, and the demo
; records `msr_back` so the day it runs on KVM the number will say so.

    global demo_deadline_run
    global demo_deadline_report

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
    extern lapic_arm_deadline
    extern read_tsc
    extern msr_read

FAR_AHEAD equ 1000000000                   ; 1 G cycles in the future, never reached here

section .text
demo_deadline_run:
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

    ; the counter must move between two reads, otherwise nothing below has meaning
    call read_tsc
    mov [rel demo_deadline_report + 0], rax
    mov rbx, rax
.spin:
    call read_tsc
    sub rax, rbx
    cmp rax, 100000
    jb .spin
    add rax, rbx
    mov [rel demo_deadline_report + 8], rax

    ; vector 0x40 in TSC deadline mode, unmasked
    mov edi, 0x320
    mov esi, 0x00040040
    call lapic_write

    mov rdi, [rel demo_deadline_report + 8]
    add rdi, FAR_AHEAD
    call lapic_arm_deadline

    ; what the MSR kept, and whether the unit was disturbed
    mov edi, 0x6E0
    call msr_read
    mov [rel demo_deadline_report + 16], rax

    mov edi, 0x320
    call lapic_read
    mov [rel demo_deadline_report + 24], rax

    mov edi, 0x0F0
    call lapic_read
    mov [rel demo_deadline_report + 32], rax

    ; zero cancels; the unit must look exactly the same afterwards
    xor edi, edi
    call lapic_arm_deadline

    mov edi, 0x320
    call lapic_read
    mov [rel demo_deadline_report + 40], rax

    lea rdi, [rel msg_tsc1]
    call serial_write
    mov rdi, [rel demo_deadline_report + 0]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_tsc2]
    call serial_write
    mov rdi, [rel demo_deadline_report + 8]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_msr_back]
    call serial_write
    mov rdi, [rel demo_deadline_report + 16]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_lvt]
    call serial_write
    mov rdi, [rel demo_deadline_report + 24]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_svr]
    call serial_write
    mov rdi, [rel demo_deadline_report + 32]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_lvt_after]
    call serial_write
    mov rdi, [rel demo_deadline_report + 40]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    add rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    pop rbx
    pop rbp
    ret

section .rodata
msg_tsc1:      db "tsc1 ", 0
msg_tsc2:      db "tsc2 ", 0
msg_msr_back:  db "msr_back ", 0
msg_lvt:       db "lvt ", 0
msg_svr:       db "svr ", 0
msg_lvt_after: db "lvt_after ", 0
msg_nl:        db 0x0D, 0x0A, 0

section .data
align 8
demo_deadline_report: dq 0, 0, 0, 0, 0, 0

section .note.GNU-stack noalloc noexec nowrite progbits
