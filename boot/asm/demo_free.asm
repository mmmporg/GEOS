; F-043 demo. Gives frames back and checks that the allocator sees them again.
;
; Freeing is where a memory manager goes wrong quietly: a frame freed twice, or a frame
; whose bit is cleared but whose count is not, produces a machine that boots and then
; hands the same page to two owners an hour later. So the demo looks at the bit, at the
; count, and at what the next allocation answers -- including the frame that was just
; returned and should now come back first.

    global demo_free_run

    extern serial_init
    extern serial_write
    extern serial_write_hex
    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern idt_init
    extern pmm_init
    extern pmm_alloc_frame
    extern pmm_free_frame
    extern kernel_boot_info

    extern g_pmm

%define P_BITMAP      0
%define P_FREE        16

section .text
; rax = bit `rdi` of the bitmap, 0 or 1
free_demo_bit:
    mov rax, rdi
    shr rax, 6
    mov rdx, [rel g_pmm + P_BITMAP]
    mov rdx, [rdx + rax * 8]
    mov rcx, rdi
    and rcx, 63
    shr rdx, cl
    mov rax, rdx
    and rax, 1
    ret

demo_free_run:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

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
    movsxd rax, eax
    mov [rel demo_free_report + 0], rax

    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_free_report + 8], rax

    call pmm_alloc_frame
    mov rbx, rax
    mov [rel demo_free_report + 16], rax
    call pmm_alloc_frame
    mov r12, rax
    mov [rel demo_free_report + 24], rax
    call pmm_alloc_frame
    mov r13, rax
    mov [rel demo_free_report + 32], rax

    ; give the middle one back
    mov rdi, r12
    call pmm_free_frame

    mov rdi, r12
    shr rdi, 12
    call free_demo_bit
    mov [rel demo_free_report + 40], rax

    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_free_report + 48], rax

    ; and it comes back first: the search starts at the word that was returned to
    call pmm_alloc_frame
    mov r14, rax
    mov [rel demo_free_report + 56], rax
    xor rdx, rdx
    cmp r14, r12
    sete dl
    movzx rdx, dl
    mov [rel demo_free_report + 64], rdx

    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_free_report + 72], rax

    ; everything back: the machine is where it started
    mov rdi, r13
    call pmm_free_frame
    mov rdi, r14
    call pmm_free_frame
    mov rdi, rbx
    call pmm_free_frame

    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_free_report + 80], rax

    ; and the lowest free frame is the first one again
    call pmm_alloc_frame
    mov [rel demo_free_report + 88], rax
    xor rdx, rdx
    cmp rax, rbx
    sete dl
    movzx rdx, dl
    mov [rel demo_free_report + 96], rdx

    lea rdi, [rel msg_status]
    call serial_write
    mov rdi, [rel demo_free_report + 0]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_before]
    call serial_write
    mov rdi, [rel demo_free_report + 8]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_a]
    call serial_write
    mov rdi, [rel demo_free_report + 16]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_b]
    call serial_write
    mov rdi, [rel demo_free_report + 24]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_c]
    call serial_write
    mov rdi, [rel demo_free_report + 32]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_bit_b]
    call serial_write
    mov rdi, [rel demo_free_report + 40]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_free_after_free]
    call serial_write
    mov rdi, [rel demo_free_report + 48]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_d]
    call serial_write
    mov rdi, [rel demo_free_report + 56]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_d_is_b]
    call serial_write
    mov rdi, [rel demo_free_report + 64]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_free_after_realloc]
    call serial_write
    mov rdi, [rel demo_free_report + 72]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_free_restored]
    call serial_write
    mov rdi, [rel demo_free_report + 80]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_e]
    call serial_write
    mov rdi, [rel demo_free_report + 88]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_e_is_a]
    call serial_write
    mov rdi, [rel demo_free_report + 96]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

section .rodata
msg_status:            db "status ", 0
msg_before:            db "before ", 0
msg_a:                 db "a ", 0
msg_b:                 db "b ", 0
msg_c:                 db "c ", 0
msg_bit_b:             db "bit_b ", 0
msg_free_after_free:   db "free_after_free ", 0
msg_d:                 db "d ", 0
msg_d_is_b:            db "d_is_b ", 0
msg_free_after_realloc: db "free_after_realloc ", 0
msg_free_restored:     db "free_restored ", 0
msg_e:                 db "e ", 0
msg_e_is_a:            db "e_is_a ", 0
msg_nl:                db 0x0D, 0x0A, 0

section .data
align 8
demo_free_report: times 16 dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
