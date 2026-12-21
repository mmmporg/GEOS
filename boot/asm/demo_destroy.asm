; F-047 demo. Creates spaces, gives them back, and counts the frames.
;
; Freeing an address space is the kind of code whose bugs are invisible until much
; later: a leaked table shows up as an allocator that runs dry after a thousand
; process launches, a freed shared table shows up as the next process reading garbage
; in the kernel window. So the demo counts three things: the frames before and after a
; full cycle, that a space another holder references is not freed, and that the two
; kernel slots still point where they did.

    global demo_destroy_run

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
    extern vmm_destroy_space
    extern kernel_boot_info

    extern g_pmm
    extern g_vmm
    extern g_asid_live

%define P_FREE 16
%define A_REF  12

%define DIRECT_BASE 0xFFFF800000000000

section .text
demo_destroy_run:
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
    mov [rel demo_destroy_report + 0], rax

    mov r12, [rel g_pmm + P_FREE]
    mov [rel demo_destroy_report + 8], r12

    ; three spaces, then all three given back
    call vmm_new_space
    mov r13, rax
    call vmm_new_space
    mov r14, rax
    call vmm_new_space
    mov r15, rax

    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_destroy_report + 16], rax
    mov rax, [rel g_asid_live]
    mov [rel demo_destroy_report + 24], rax

    mov rdi, r13
    call vmm_destroy_space
    mov rdi, r14
    call vmm_destroy_space
    mov rdi, r15
    call vmm_destroy_space

    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_destroy_report + 32], rax
    mov rax, [rel g_asid_live]
    mov [rel demo_destroy_report + 40], rax

    ; every frame came back, no more and no less
    mov rax, [rel demo_destroy_report + 32]
    cmp rax, r12
    sete al
    movzx rax, al
    mov [rel demo_destroy_report + 48], rax

    ; a space with two holders: the first destroy leaves it standing
    call vmm_new_space
    mov r13, rax
    mov dword [r13 + A_REF], 2
    mov rdi, r13
    call vmm_destroy_space
    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_destroy_report + 56], rax
    mov rax, [r13 + A_REF]
    mov [rel demo_destroy_report + 64], rax

    ; and the second takes it down
    mov rdi, r13
    call vmm_destroy_space
    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_destroy_report + 72], rax
    mov rax, [rel g_asid_live]
    mov [rel demo_destroy_report + 80], rax

    ; nothing destroyed is the kernel's, so both its slots still point at the same
    ; tables: the direct map at frame zero and the image window present
    mov r10, DIRECT_BASE
    mov r8, [rel g_vmm]
    add r8, r10
    mov r9, [r8 + 256 * 8]
    and r9, 1
    mov [rel demo_destroy_report + 88], r9
    mov r9, [r8 + 511 * 8]
    and r9, 1
    mov [rel demo_destroy_report + 96], r9

    ; a null space is nothing to do
    xor edi, edi
    call vmm_destroy_space
    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_destroy_report + 104], rax

    ; and the whole cycle leaves the allocator exactly where it started
    mov rax, [rel demo_destroy_report + 104]
    cmp rax, r12
    sete al
    movzx rax, al
    mov [rel demo_destroy_report + 112], rax

    lea rdi, [rel msg_status]
    call serial_write
    mov rdi, [rel demo_destroy_report + 0]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_before]
    call serial_write
    mov rdi, [rel demo_destroy_report + 8]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_after_created]
    call serial_write
    mov rdi, [rel demo_destroy_report + 16]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_live_created]
    call serial_write
    mov rdi, [rel demo_destroy_report + 24]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_after_destroyed]
    call serial_write
    mov rdi, [rel demo_destroy_report + 32]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_live_destroyed]
    call serial_write
    mov rdi, [rel demo_destroy_report + 40]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_frames_back]
    call serial_write
    mov rdi, [rel demo_destroy_report + 48]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_shared_free]
    call serial_write
    mov rdi, [rel demo_destroy_report + 56]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_shared_ref]
    call serial_write
    mov rdi, [rel demo_destroy_report + 64]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_after_second]
    call serial_write
    mov rdi, [rel demo_destroy_report + 72]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_live_after]
    call serial_write
    mov rdi, [rel demo_destroy_report + 80]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_direct_slot]
    call serial_write
    mov rdi, [rel demo_destroy_report + 88]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_kernel_slot]
    call serial_write
    mov rdi, [rel demo_destroy_report + 96]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_null_free]
    call serial_write
    mov rdi, [rel demo_destroy_report + 104]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_clean]
    call serial_write
    mov rdi, [rel demo_destroy_report + 112]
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
msg_status:          db "status ", 0
msg_before:          db "before ", 0
msg_after_created:   db "after_created ", 0
msg_live_created:    db "live_created ", 0
msg_after_destroyed: db "after_destroyed ", 0
msg_live_destroyed:  db "live_destroyed ", 0
msg_frames_back:     db "frames_back ", 0
msg_shared_free:     db "shared_free ", 0
msg_shared_ref:      db "shared_ref ", 0
msg_after_second:    db "after_second ", 0
msg_live_after:      db "live_after ", 0
msg_direct_slot:     db "direct_slot ", 0
msg_kernel_slot:     db "kernel_slot ", 0
msg_null_free:       db "null_free ", 0
msg_clean:           db "clean ", 0
msg_nl:              db 0x0D, 0x0A, 0

section .data
align 8
demo_destroy_report: times 16 dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
