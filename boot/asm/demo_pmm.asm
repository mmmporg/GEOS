; F-040 demo. Builds the bitmap from the real memory map and reads it back.
;
; What has to be true after pmm_init is not "the function returned zero": it is that
; the bitmap says the right thing about specific frames. So the demo does not trust
; free_count, it recomputes it by walking every bit, and it looks up four frames whose
; answer is known in advance -- frame zero, a frame inside the image, the frame holding
; the multiboot block, and the first frame the map calls available.

    global demo_pmm_run
    global demo_pmm_report

    extern serial_init
    extern serial_write
    extern serial_write_hex
    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern idt_init
    extern pmm_init
    extern kernel_boot_info

    extern g_pmm
    extern kernel_start
    extern kernel_end

%define P_BITMAP      0
%define P_FRAMES      8
%define P_FREE        16
%define P_FIRST       32
%define P_LAST        40

section .text
; rax = bit number `rdi` of the bitmap, as 0 or 1
pmm_demo_bit:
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

; rax = number of clear bits over frame_count frames, recounted from scratch
pmm_demo_recount:
    push rbx
    push r12
    mov r12, [rel g_pmm + P_FRAMES]
    xor ebx, ebx
    xor edi, edi
.loop:
    cmp rdi, r12
    jae .done
    mov rax, rdi
    shr rax, 6
    mov rdx, [rel g_pmm + P_BITMAP]
    mov rdx, [rdx + rax * 8]
    mov rcx, rdi
    and rcx, 63
    shr rdx, cl
    test dl, 1
    jnz .taken
    inc rbx
.taken:
    inc rdi
    jmp .loop
.done:
    mov rax, rbx
    pop r12
    pop rbx
    ret

demo_pmm_run:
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

    lea rdi, [rel msg_info]
    call serial_write
    mov rdi, [rel kernel_boot_info]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write
    lea rdi, [rel msg_size]
    call serial_write
    mov rax, [rel kernel_boot_info]
    xor ecx, ecx
    test rax, rax
    jz .skip
    mov rax, [rax]
    mov rdi, rax
    call serial_write_hex
.skip:
    lea rdi, [rel msg_nl]
    call serial_write

    ; a block that is not a block, and no block at all: both are refused before the
    ; bitmap is touched, so the state above is untouched by these two calls
    xor edi, edi
    call pmm_init
    movsxd rax, eax
    mov [rel demo_pmm_report + 96], rax

    lea rdi, [rel bad_block]
    call pmm_init
    movsxd rax, eax
    mov [rel demo_pmm_report + 104], rax

    mov rdi, [rel kernel_boot_info]
    call pmm_init
    movsxd rax, eax
    mov [rel demo_pmm_report + 0], rax

    mov rax, [rel g_pmm + P_FRAMES]
    mov [rel demo_pmm_report + 8], rax
    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_pmm_report + 16], rax
    mov rax, [rel g_pmm + P_FIRST]
    mov [rel demo_pmm_report + 32], rax
    mov rax, [rel g_pmm + P_LAST]
    mov [rel demo_pmm_report + 40], rax

    mov rax, kernel_start
    mov [rel demo_pmm_report + 48], rax
    mov rax, kernel_end
    mov [rel demo_pmm_report + 56], rax

    ; the recount: free_count has to be the truth about the bitmap, not a counter
    ; somebody incremented
    call pmm_demo_recount
    mov [rel demo_pmm_report + 24], rax

    ; frame zero: never handed out
    xor edi, edi
    call pmm_demo_bit
    mov [rel demo_pmm_report + 64], rax

    ; a frame in the middle of the image
    mov rdi, kernel_start
    shr rdi, 12
    call pmm_demo_bit
    mov [rel demo_pmm_report + 72], rax

    ; the frame holding the block that describes memory
    mov rdi, [rel kernel_boot_info]
    shr rdi, 12
    call pmm_demo_bit
    mov [rel demo_pmm_report + 80], rax

    ; the last byte of the image, the last frame the reservation has to cover
    mov rdi, kernel_end
    dec rdi
    shr rdi, 12
    call pmm_demo_bit
    mov [rel demo_pmm_report + 112], rax

    ; the first frame left free after the reservations
    mov rdi, [rel g_pmm + P_FIRST]
    shr rdi, 12
    call pmm_demo_bit
    mov [rel demo_pmm_report + 88], rax

    lea rdi, [rel msg_status]
    call serial_write
    mov rdi, [rel demo_pmm_report + 0]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_frames]
    call serial_write
    mov rdi, [rel demo_pmm_report + 8]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_free]
    call serial_write
    mov rdi, [rel demo_pmm_report + 16]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_recount]
    call serial_write
    mov rdi, [rel demo_pmm_report + 24]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_first]
    call serial_write
    mov rdi, [rel demo_pmm_report + 32]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_last]
    call serial_write
    mov rdi, [rel demo_pmm_report + 40]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_kstart]
    call serial_write
    mov rdi, [rel demo_pmm_report + 48]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_kend]
    call serial_write
    mov rdi, [rel demo_pmm_report + 56]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_bit_zero]
    call serial_write
    mov rdi, [rel demo_pmm_report + 64]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_bit_kernel]
    call serial_write
    mov rdi, [rel demo_pmm_report + 72]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_bit_mb2]
    call serial_write
    mov rdi, [rel demo_pmm_report + 80]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_bit_free]
    call serial_write
    mov rdi, [rel demo_pmm_report + 88]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_bit_kend]
    call serial_write
    mov rdi, [rel demo_pmm_report + 112]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_null]
    call serial_write
    mov rdi, [rel demo_pmm_report + 96]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_bad]
    call serial_write
    mov rdi, [rel demo_pmm_report + 104]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    add rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    pop rbx
    pop rbp
    ret

section .rodata
msg_info:      db "info ", 0
msg_size:      db "size ", 0
msg_status:    db "status ", 0
msg_frames:    db "frames ", 0
msg_free:      db "free ", 0
msg_recount:   db "recount ", 0
msg_first:     db "first ", 0
msg_last:      db "last ", 0
msg_kstart:    db "kstart ", 0
msg_kend:      db "kend ", 0
msg_bit_zero:  db "bit_zero ", 0
msg_bit_kernel: db "bit_kernel ", 0
msg_bit_mb2:   db "bit_mb2 ", 0
msg_bit_kend:  db "bit_kend ", 0
msg_null:      db "null_status ", 0
msg_bad:       db "bad_status ", 0
msg_bit_free:  db "bit_free ", 0
msg_nl:        db 0x0D, 0x0A, 0

section .data
align 8
demo_pmm_report: times 32 dq 0

; a header whose size covers nothing: the smallest thing a caller can pass that is
; not a block
align 8
bad_block: dd 4
           dd 0

section .note.GNU-stack noalloc noexec nowrite progbits
