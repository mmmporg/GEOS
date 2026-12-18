; F-042 demo. Asks for runs of frames and checks that each run is really a run.
;
; A contiguous allocation is the one case where the answer cannot be verified by
; trusting it: the caller hands one address and a length to a device, and if any frame
; in the middle is not actually free, the device writes into somebody else's memory.
; So the demo marks nothing itself -- it asks, then reads the bitmap at the first and
; last frame of every run, and checks that the runs do not overlap and that the free
; count fell by exactly what was handed out.

    global demo_contig_run

    extern serial_init
    extern serial_write
    extern serial_write_hex
    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern idt_init
    extern pmm_init
    extern pmm_alloc_contiguous
    extern kernel_boot_info

    extern g_pmm

%define P_BITMAP      0
%define P_FRAMES      8
%define P_FREE        16
%define P_FIRST       32
%define P_LAST        40

section .text
; rax = bit number `rdi` of the bitmap, as 0 or 1
contig_demo_bit:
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

demo_contig_run:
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
    mov [rel demo_contig_report + 0], rax

    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_contig_report + 8], rax

    ; a queue ring of four frames, then a two megabyte descriptor list of 512
    mov edi, 4
    call pmm_alloc_contiguous
    mov [rel demo_contig_report + 16], rax
    mov edi, 512
    call pmm_alloc_contiguous
    mov [rel demo_contig_report + 24], rax

    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_contig_report + 32], rax

    ; the two runs do not overlap: the second starts past the end of the first
    xor rdx, rdx
    mov rax, [rel demo_contig_report + 16]
    add rax, 4 * 4096
    cmp [rel demo_contig_report + 24], rax
    setae dl
    movzx rdx, dl
    mov [rel demo_contig_report + 40], rdx

    ; both runs are page aligned, and neither is zero
    mov rax, [rel demo_contig_report + 16]
    mov rcx, rax
    and rcx, 0xFFF
    test rcx, rcx
    setz cl
    movzx rcx, cl
    test rax, rax
    setnz dl
    movzx rdx, dl
    and rcx, rdx
    mov rax, [rel demo_contig_report + 24]
    mov r8, rax
    and r8, 0xFFF
    test r8, r8
    setz r8b
    movzx r8, r8b
    test rax, rax
    setnz dl
    movzx rdx, dl
    and r8, rdx
    and rcx, r8
    mov [rel demo_contig_report + 48], rcx

    ; the first and the last frame of each run are taken now
    mov rdi, [rel demo_contig_report + 16]
    shr rdi, 12
    call contig_demo_bit
    mov [rel demo_contig_report + 56], rax

    mov rdi, [rel demo_contig_report + 16]
    shr rdi, 12
    add rdi, 3
    call contig_demo_bit
    mov [rel demo_contig_report + 64], rax

    mov rdi, [rel demo_contig_report + 24]
    shr rdi, 12
    call contig_demo_bit
    mov [rel demo_contig_report + 72], rax

    mov rdi, [rel demo_contig_report + 24]
    shr rdi, 12
    add rdi, 511
    call contig_demo_bit
    mov [rel demo_contig_report + 80], rax

    ; what was handed out is exactly what the free count lost
    mov rax, [rel demo_contig_report + 8]
    sub rax, [rel demo_contig_report + 32]
    mov [rel demo_contig_report + 88], rax

    ; a request for nothing is answered with nothing, and costs nothing
    xor edi, edi
    call pmm_alloc_contiguous
    mov [rel demo_contig_report + 96], rax

    ; and a request larger than the whole machine is refused rather than truncated or
    ; wrapped, and leaves the free count alone
    mov rdi, 0x100000
    call pmm_alloc_contiguous
    mov [rel demo_contig_report + 104], rax

    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_contig_report + 112], rax

    lea rdi, [rel msg_status]
    call serial_write
    mov rdi, [rel demo_contig_report + 0]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_before]
    call serial_write
    mov rdi, [rel demo_contig_report + 8]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_c1]
    call serial_write
    mov rdi, [rel demo_contig_report + 16]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_c2]
    call serial_write
    mov rdi, [rel demo_contig_report + 24]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_disjoint]
    call serial_write
    mov rdi, [rel demo_contig_report + 40]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_aligned]
    call serial_write
    mov rdi, [rel demo_contig_report + 48]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_bit_c1_first]
    call serial_write
    mov rdi, [rel demo_contig_report + 56]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_bit_c1_last]
    call serial_write
    mov rdi, [rel demo_contig_report + 64]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_bit_c2_first]
    call serial_write
    mov rdi, [rel demo_contig_report + 72]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_bit_c2_last]
    call serial_write
    mov rdi, [rel demo_contig_report + 80]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_delta]
    call serial_write
    mov rdi, [rel demo_contig_report + 88]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_none]
    call serial_write
    mov rdi, [rel demo_contig_report + 96]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_toobig]
    call serial_write
    mov rdi, [rel demo_contig_report + 104]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_free_after]
    call serial_write
    mov rdi, [rel demo_contig_report + 112]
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
msg_status:       db "status ", 0
msg_before:       db "before ", 0
msg_c1:           db "c1 ", 0
msg_c2:           db "c2 ", 0
msg_disjoint:     db "disjoint ", 0
msg_aligned:      db "aligned ", 0
msg_bit_c1_first: db "bit_c1_first ", 0
msg_bit_c1_last:  db "bit_c1_last ", 0
msg_bit_c2_first: db "bit_c2_first ", 0
msg_bit_c2_last:  db "bit_c2_last ", 0
msg_delta:        db "delta ", 0
msg_none:         db "none_req ", 0
msg_toobig:       db "toobig_req ", 0
msg_free_after:   db "free_after ", 0
msg_nl:           db 0x0D, 0x0A, 0

section .data
align 8
demo_contig_report: times 20 dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
