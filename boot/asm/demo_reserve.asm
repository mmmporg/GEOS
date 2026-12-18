; F-044 demo. Takes ranges away from the allocator and reads the count back.
;
; A reservation that costs the wrong number of frames is invisible until the allocator
; runs out early, or worse, hands out memory that a device is already using. So the demo
; looks at three things every time: the bits at the ends of the range, and the free
; count -- which must fall by the frames that were free and by nothing else.

    global demo_reserve_run

    extern serial_init
    extern serial_write
    extern serial_write_hex
    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern idt_init
    extern pmm_init
    extern pmm_reserve
    extern kernel_boot_info

    extern g_pmm

%define P_BITMAP      0
%define P_FRAMES      8
%define P_FREE        16
%define P_LAST        40

section .text
; rax = bit `rdi` of the bitmap, 0 or 1
reserve_demo_bit:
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

demo_reserve_run:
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
    mov [rel demo_reserve_report + 0], rax

    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_reserve_report + 8], rax

    ; three frames at 2 MiB, well past the image
    mov edi, 0x200000
    mov esi, 0x3000
    call pmm_reserve
    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_reserve_report + 16], rax

    ; and again: a reservation that is already reserved costs nothing
    mov edi, 0x200000
    mov esi, 0x3000
    call pmm_reserve
    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_reserve_report + 24], rax

    ; the ends of the range are taken
    mov edi, 0x200
    call reserve_demo_bit
    mov [rel demo_reserve_report + 32], rax
    mov edi, 0x202
    call reserve_demo_bit
    mov [rel demo_reserve_report + 40], rax

    ; an unaligned window: 0x300123 for 8 KiB covers frames 0x300, 0x301 and 0x302
    mov edi, 0x300123
    mov esi, 0x2000
    call pmm_reserve
    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_reserve_report + 48], rax

    ; three frames of that window are taken, the fourth is not
    mov edi, 0x300
    call reserve_demo_bit
    mov [rel demo_reserve_report + 56], rax
    mov edi, 0x303
    call reserve_demo_bit
    mov [rel demo_reserve_report + 64], rax

    ; a reservation of nothing
    mov edi, 0x400000
    xor esi, esi
    call pmm_reserve
    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_reserve_report + 72], rax

    ; and one entirely past the map: nothing to take, nothing to break
    mov rdi, 0x100000000
    mov esi, 0x1000
    call pmm_reserve
    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_reserve_report + 80], rax

    ; a length that would run past the end of the map is clamped to it: the two frames
    ; below last_usable are taken, the count does not go somewhere it cannot come back
    mov rbx, [rel g_pmm + P_LAST]
    sub rbx, 0x2000
    mov rdi, rbx
    mov esi, 0x100000
    call pmm_reserve
    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_reserve_report + 88], rax

    ; the last usable frame is taken now
    mov rdi, [rel g_pmm + P_LAST]
    shr rdi, 12
    sub rdi, 1
    call reserve_demo_bit
    mov [rel demo_reserve_report + 96], rax

    ; the frame just past the map is still what it always was: taken, not reserved
    mov rdi, [rel g_pmm + P_FRAMES]
    call reserve_demo_bit
    mov [rel demo_reserve_report + 104], rax

    ; and the count is still inside the map: a clamp that went the other way would
    ; wrap it into the billions
    xor rdx, rdx
    mov rax, [rel g_pmm + P_FREE]
    cmp rax, [rel g_pmm + P_FRAMES]
    setbe dl
    movzx rdx, dl
    mov [rel demo_reserve_report + 112], rdx

    lea rdi, [rel msg_status]
    call serial_write
    mov rdi, [rel demo_reserve_report + 0]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_before]
    call serial_write
    mov rdi, [rel demo_reserve_report + 8]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_after3]
    call serial_write
    mov rdi, [rel demo_reserve_report + 16]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_after_again]
    call serial_write
    mov rdi, [rel demo_reserve_report + 24]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_bit_first]
    call serial_write
    mov rdi, [rel demo_reserve_report + 32]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_bit_last]
    call serial_write
    mov rdi, [rel demo_reserve_report + 40]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_after_unaligned]
    call serial_write
    mov rdi, [rel demo_reserve_report + 48]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_bit_u_first]
    call serial_write
    mov rdi, [rel demo_reserve_report + 56]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_bit_u_past]
    call serial_write
    mov rdi, [rel demo_reserve_report + 64]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_after_zero]
    call serial_write
    mov rdi, [rel demo_reserve_report + 72]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_after_past]
    call serial_write
    mov rdi, [rel demo_reserve_report + 80]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_after_clamp]
    call serial_write
    mov rdi, [rel demo_reserve_report + 88]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_bit_last_usable]
    call serial_write
    mov rdi, [rel demo_reserve_report + 96]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_bit_past_map]
    call serial_write
    mov rdi, [rel demo_reserve_report + 104]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_count_sane]
    call serial_write
    mov rdi, [rel demo_reserve_report + 112]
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
msg_status:          db "status ", 0
msg_before:          db "before ", 0
msg_after3:          db "after3 ", 0
msg_after_again:     db "after_again ", 0
msg_bit_first:       db "bit_first ", 0
msg_bit_last:        db "bit_last ", 0
msg_after_unaligned: db "after_unaligned ", 0
msg_bit_u_first:     db "bit_u_first ", 0
msg_bit_u_past:      db "bit_u_past ", 0
msg_after_zero:      db "after_zero ", 0
msg_after_past:      db "after_past ", 0
msg_after_clamp:     db "after_clamp ", 0
msg_bit_last_usable: db "bit_last_usable ", 0
msg_bit_past_map:    db "bit_past_map ", 0
msg_count_sane:      db "count_sane ", 0
msg_nl:              db 0x0D, 0x0A, 0

section .data
align 8
demo_reserve_report: times 16 dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
