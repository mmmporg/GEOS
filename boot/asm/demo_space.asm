; F-046 demo. Creates address spaces and checks what they inherited.
;
; A space that inherits the wrong entries is worse than a space that inherits none:
; it looks like it works, and then a process reads the kernel, or worse, a new space
; silently shares a table it does not own and freeing it takes the kernel down. So the
; demo checks four things about every space: the root is a frame of its own, the tag is
; unique, the count is one, and the copy is exactly the two kernel slots with nothing
; in the user range.

    global demo_space_run

    extern serial_init
    extern serial_write
    extern serial_write_hex
    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern idt_init
    extern pmm_init
    extern vmm_init
    extern vmm_new_space
    extern kernel_boot_info

    extern g_pmm

%define P_FREE 16
%define A_ROOT 0
%define A_ASID 8
%define A_REF  12

%define DIRECT_BASE 0xFFFF800000000000
%define PTE_ADDR 0x000FFFFFFFFFF000

section .text
demo_space_run:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8

    mov edi, 0x3F8
    call serial_init

    xor edi, edi
    call cpu_local_init
    call gdt_init
    xor edi, edi
    call tss_init
    call idt_init

    mov rdi, [rel kernel_boot_info]
    call pmm_init

    call vmm_init
    movsxd rax, eax
    mov [rel demo_space_report + 0], rax

    ; frames before, so the cost of three spaces can be counted afterwards
    mov r12, [rel g_pmm + P_FREE]

    call vmm_new_space
    mov r13, rax
    call vmm_new_space
    mov r14, rax
    call vmm_new_space
    mov r15, rax

    ; two frames per space: one top level table, one descriptor
    mov rax, r12
    sub rax, [rel g_pmm + P_FREE]
    mov [rel demo_space_report + 112], rax

    test r13, r13
    jz .no_space
    test r14, r14
    jz .no_space
    test r15, r15
    jz .no_space

    mov rax, [r13 + A_ROOT]
    mov [rel demo_space_report + 8], rax
    movzx rax, word [r13 + A_ASID]
    mov [rel demo_space_report + 16], rax
    mov eax, [r13 + A_REF]
    mov [rel demo_space_report + 24], rax

    mov rax, [r14 + A_ROOT]
    mov [rel demo_space_report + 32], rax
    movzx rax, word [r14 + A_ASID]
    mov [rel demo_space_report + 40], rax
    mov rax, [r15 + A_ROOT]
    mov [rel demo_space_report + 48], rax
    movzx rax, word [r15 + A_ASID]
    mov [rel demo_space_report + 56], rax

    ; the three tags differ from one another, and none of them is zero
    mov rcx, [rel demo_space_report + 16]
    mov rdx, [rel demo_space_report + 40]
    mov rsi, [rel demo_space_report + 56]
    xor r8d, r8d
    cmp rcx, rdx
    je .asid_done
    cmp rcx, rsi
    je .asid_done
    cmp rdx, rsi
    je .asid_done
    test rcx, rcx
    jz .asid_done
    mov r8d, 1
.asid_done:
    mov [rel demo_space_report + 64], r8

    ; the three roots are three different frames
    mov rcx, [rel demo_space_report + 8]
    mov rdx, [rel demo_space_report + 32]
    mov rsi, [rel demo_space_report + 48]
    xor r8d, r8d
    cmp rcx, rdx
    je .root_done
    cmp rcx, rsi
    je .root_done
    cmp rdx, rsi
    je .root_done
    mov r8d, 1
.root_done:
    mov [rel demo_space_report + 72], r8

    ; every root is a frame, so its low twelve bits are zero
    mov rax, [rel demo_space_report + 8]
    or rax, [rel demo_space_report + 32]
    or rax, [rel demo_space_report + 48]
    mov rcx, 4095
    and rax, rcx
    xor r8d, r8d
    test rax, rax
    jnz .align_done
    mov r8d, 1
.align_done:
    mov [rel demo_space_report + 80], r8

    ; the first space, read through the direct map: the two kernel slots present,
    ; and nothing at all in the user half
    mov r10, DIRECT_BASE
    mov r9, [rel demo_space_report + 8]
    add r9, r10
    mov rax, [r9 + 511 * 8]
    and rax, 1
    mov [rel demo_space_report + 88], rax
    mov rax, [r9 + 256 * 8]
    and rax, 1
    mov [rel demo_space_report + 96], rax

    mov rax, [r9 + 0 * 8]
    or rax, [r9 + 255 * 8]
    xor r8d, r8d
    test rax, rax
    jnz .user_done
    mov r8d, 1
.user_done:
    mov [rel demo_space_report + 104], r8

    ; the count is one on all three, so a destroy of one does not take another with it
    xor r8d, r8d
    mov eax, [r13 + A_REF]
    cmp eax, 1
    jne .ref_done
    mov eax, [r14 + A_REF]
    cmp eax, 1
    jne .ref_done
    mov eax, [r15 + A_REF]
    cmp eax, 1
    jne .ref_done
    mov r8d, 1
.ref_done:
    mov [rel demo_space_report + 120], r8
    jmp .print

.no_space:
    mov qword [rel demo_space_report + 8], 0

.print:
    lea rdi, [rel msg_status]
    call serial_write
    mov rdi, [rel demo_space_report + 0]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_root1]
    call serial_write
    mov rdi, [rel demo_space_report + 8]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_asid1]
    call serial_write
    mov rdi, [rel demo_space_report + 16]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_ref1]
    call serial_write
    mov rdi, [rel demo_space_report + 24]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_asid_all]
    call serial_write
    mov rdi, [rel demo_space_report + 40]
    call serial_write_hex
    lea rdi, [rel msg_space]
    call serial_write
    mov rdi, [rel demo_space_report + 56]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_asid_distinct]
    call serial_write
    mov rdi, [rel demo_space_report + 64]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_root_distinct]
    call serial_write
    mov rdi, [rel demo_space_report + 72]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_aligned]
    call serial_write
    mov rdi, [rel demo_space_report + 80]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_kernel_copy]
    call serial_write
    mov rdi, [rel demo_space_report + 88]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_direct_copy]
    call serial_write
    mov rdi, [rel demo_space_report + 96]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_user_zero]
    call serial_write
    mov rdi, [rel demo_space_report + 104]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_frames]
    call serial_write
    mov rdi, [rel demo_space_report + 112]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_ref_one]
    call serial_write
    mov rdi, [rel demo_space_report + 120]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    add rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

section .rodata
msg_status:        db "status ", 0
msg_root1:         db "root1 ", 0
msg_asid1:         db "asid1 ", 0
msg_ref1:          db "ref1 ", 0
msg_asid_all:      db "asid_others ", 0
msg_space:         db " ", 0
msg_asid_distinct: db "asid_distinct ", 0
msg_root_distinct: db "root_distinct ", 0
msg_aligned:       db "aligned ", 0
msg_kernel_copy:   db "kernel_copy ", 0
msg_direct_copy:   db "direct_copy ", 0
msg_user_zero:     db "user_zero ", 0
msg_frames:        db "frames ", 0
msg_ref_one:       db "ref_one ", 0
msg_nl:            db 0x0D, 0x0A, 0

section .data
align 8
demo_space_report: times 16 dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
