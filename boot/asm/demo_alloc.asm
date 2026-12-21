; F-041 demo. Hands out frames until the machine is empty.
;
; What a frame allocator must do is easy to say and easy to get wrong: never twice the
; same frame, never zero, never one that overlaps something already reserved, and tell
; the truth when it has nothing left. So the demo allocates three frames and looks at
; them one by one, then drains the whole bitmap and counts what came out against the
; free count the bitmap claimed before the drain started.

    global demo_alloc_run

    extern serial_init
    extern serial_write
    extern serial_write_hex
    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern idt_init
    extern pmm_init
    extern pmm_alloc_frame
    extern kernel_boot_info

    extern g_pmm

%define P_BITMAP      0
%define P_FRAMES      8
%define P_FREE        16
%define P_FIRST       32
%define P_LAST        40

section .text
; rax = bit number `rdi` of the bitmap, as 0 or 1
alloc_demo_bit:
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

demo_alloc_run:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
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
    movsxd rax, eax
    mov [rel demo_alloc_report + 0], rax

    ; what the bitmap says before anything is taken
    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_alloc_report + 16], rax

    call pmm_alloc_frame
    mov [rel demo_alloc_report + 24], rax
    call pmm_alloc_frame
    mov [rel demo_alloc_report + 32], rax
    call pmm_alloc_frame
    mov [rel demo_alloc_report + 40], rax

    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_alloc_report + 48], rax

    ; a frame is page aligned and is not zero: the two things every caller assumes
    mov rax, [rel demo_alloc_report + 24]
    mov rcx, rax
    and rcx, 0xFFF
    test rcx, rcx
    setz cl
    movzx rcx, cl
    test rax, rax
    setnz dl
    movzx rdx, dl
    and rcx, rdx
    mov [rel demo_alloc_report + 56], rcx

    ; three allocations, three different frames, and each one takes exactly one
    ; frame out of the free count
    mov rax, [rel demo_alloc_report + 32]
    mov rcx, [rel demo_alloc_report + 24]
    xor rdx, rdx
    cmp rax, rcx
    seta dl
    movzx rdx, dl
    mov r12, [rel demo_alloc_report + 40]
    xor r8, r8
    cmp r12, rax
    seta r8b
    movzx r8, r8b
    and rdx, r8
    mov [rel demo_alloc_report + 64], rdx

    ; the frame the allocator just gave out is taken in the bitmap, and the count went
    ; down by the three that were handed out
    mov rdi, [rel demo_alloc_report + 24]
    shr rdi, 12
    call alloc_demo_bit
    mov [rel demo_alloc_report + 72], rax

    mov rax, [rel demo_alloc_report + 16]
    sub rax, [rel demo_alloc_report + 48]
    mov [rel demo_alloc_report + 80], rax

    ; the drain: keep asking until the answer is zero, which is the only answer that
    ; means "nothing left". The count is checked against the free count above, so a
    ; frame handed out twice or lost on the way shows up as a mismatch.
    xor ebx, ebx
    xor r13, r13
.drain:
    call pmm_alloc_frame
    test rax, rax
    jz .drained
    inc rbx
    mov r13, rax
    jmp .drain
.drained:
    mov [rel demo_alloc_report + 88], rbx
    mov [rel demo_alloc_report + 104], r13

    ; and asking again when there is nothing left answers the same way, no fault, no
    ; count that goes negative
    call pmm_alloc_frame
    mov [rel demo_alloc_report + 96], rax

    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_alloc_report + 112], rax

    lea rdi, [rel msg_status]
    call serial_write
    mov rdi, [rel demo_alloc_report + 0]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_before]
    call serial_write
    mov rdi, [rel demo_alloc_report + 16]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_a1]
    call serial_write
    mov rdi, [rel demo_alloc_report + 24]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_a2]
    call serial_write
    mov rdi, [rel demo_alloc_report + 32]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_a3]
    call serial_write
    mov rdi, [rel demo_alloc_report + 40]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_aligned]
    call serial_write
    mov rdi, [rel demo_alloc_report + 56]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_distinct]
    call serial_write
    mov rdi, [rel demo_alloc_report + 64]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_bit_a1]
    call serial_write
    mov rdi, [rel demo_alloc_report + 72]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_delta3]
    call serial_write
    mov rdi, [rel demo_alloc_report + 80]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_drained]
    call serial_write
    mov rdi, [rel demo_alloc_report + 88]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_free_after]
    call serial_write
    mov rdi, [rel demo_alloc_report + 112]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_again]
    call serial_write
    mov rdi, [rel demo_alloc_report + 96]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_last]
    call serial_write
    mov rdi, [rel demo_alloc_report + 104]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_kmem]
    call serial_write
    mov rdi, [rel g_pmm + P_LAST]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    add rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

section .rodata
msg_status:     db "status ", 0
msg_before:     db "before ", 0
msg_a1:         db "a1 ", 0
msg_a2:         db "a2 ", 0
msg_a3:         db "a3 ", 0
msg_aligned:    db "aligned ", 0
msg_distinct:   db "distinct ", 0
msg_bit_a1:     db "bit_a1 ", 0
msg_delta3:     db "delta3 ", 0
msg_drained:    db "drained ", 0
msg_free_after: db "free_after ", 0
msg_again:      db "again ", 0
msg_last:       db "last ", 0
msg_kmem:       db "last_usable ", 0
msg_nl:         db 0x0D, 0x0A, 0

section .data
align 8
demo_alloc_report: times 20 dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
