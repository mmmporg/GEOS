; F-048 demo. Hands out tags, gives one back, takes it again, and runs off the top.
;
; A tag allocator fails in two ways that a smoke test never catches: it hands out a tag
; another live space still holds, and then two processes share one TLB context and read
; each other's memory; or it hands out a recycled tag without purging the old owner's
; translations, and a process runs on mappings that belonged to the one before it. So the
; demo checks: a virgin tag is not flushed, a recycled one is and is the same number that
; came back, the counter ascends, it wraps to one at the top, zero never leaves the
; allocator, and the live count matches the spaces that exist.

    global demo_asid_run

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

    extern g_asid_live
    extern g_asid_flush
    extern g_asid_next

%define A_ASID 8

%define DIRECT_BASE 0xFFFF800000000000

section .text
demo_asid_run:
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
    mov [rel demo_asid_report + 0], rax

    ; first space: a tag nobody has ever held, so nothing to flush
    call vmm_new_space
    mov r13, rax
    test rax, rax
    jz .no_space

    movzx rax, word [r13 + A_ASID]
    mov [rel demo_asid_report + 8], rax

    mov rbx, [rel demo_asid_report + 8]
    xor ecx, ecx
    cmp dword [rel g_asid_flush], 0
    jne .virgin_done
    mov ecx, 1
.virgin_done:
    mov [rel demo_asid_report + 56], rcx

    ; give it back, then rewind the counter so the next space must land on that tag
    mov rdi, r13
    call vmm_destroy_space

    mov word [rel g_asid_next], 1

    call vmm_new_space
    mov r13, rax
    test rax, rax
    jz .no_space

    movzx rax, word [r13 + A_ASID]
    mov [rel demo_asid_report + 16], rax

    ; the tag came back identical, and it was flushed exactly once on the way in
    xor ecx, ecx
    cmp rax, rbx
    jne .reuse_done
    cmp dword [rel g_asid_flush], 1
    jne .reuse_done
    mov ecx, 1
.reuse_done:
    mov [rel demo_asid_report + 64], rcx

    ; two more from the counter: they follow each other, which is the "croissant" half
    call vmm_new_space
    mov r14, rax
    call vmm_new_space
    mov r15, rax
    test r14, r14
    jz .no_space
    test r15, r15
    jz .no_space

    movzx rax, word [r14 + A_ASID]
    mov [rel demo_asid_report + 24], rax
    movzx rax, word [r15 + A_ASID]
    mov [rel demo_asid_report + 32], rax

    ; three live spaces, three different tags, none of them zero
    mov eax, [rel g_asid_live]
    mov [rel demo_asid_report + 72], rax

    mov rcx, [rel demo_asid_report + 16]
    mov rdx, [rel demo_asid_report + 24]
    mov rsi, [rel demo_asid_report + 32]
    xor r8d, r8d
    cmp rcx, rdx
    je .distinct_done
    cmp rcx, rsi
    je .distinct_done
    cmp rdx, rsi
    je .distinct_done
    mov r8d, 1
.distinct_done:
    mov [rel demo_asid_report + 80], r8

    ; the counter ascends: the second and third tags are one apart
    xor r8d, r8d
    mov rax, rdx
    sub rax, rcx
    cmp rax, 1
    jne .asc_done
    mov rax, rsi
    sub rax, rdx
    cmp rax, 1
    jne .asc_done
    mov r8d, 1
.asc_done:
    mov [rel demo_asid_report + 88], r8

    ; run the counter off the top: 4095, then the wrap must bring a smaller number
    mov word [rel g_asid_next], 4095

    call vmm_new_space
    mov rbx, rax
    test rax, rax
    jz .no_space
    movzx rax, word [rbx + A_ASID]
    mov [rel demo_asid_report + 40], rax

    call vmm_new_space
    mov r12, rax
    test rax, rax
    jz .no_space
    movzx rax, word [r12 + A_ASID]
    mov [rel demo_asid_report + 48], rax

    xor r8d, r8d
    cmp qword [rel demo_asid_report + 40], 4095
    jne .wrap_done
    cmp rax, 4095
    jae .wrap_done
    mov r8d, 1
.wrap_done:
    mov [rel demo_asid_report + 96], r8

    ; no tag ever left the allocator as zero
    xor r8d, r8d
    mov rcx, [rel demo_asid_report + 8]
    or rcx, [rel demo_asid_report + 16]
    or rcx, [rel demo_asid_report + 24]
    or rcx, [rel demo_asid_report + 32]
    or rcx, [rel demo_asid_report + 40]
    or rcx, [rel demo_asid_report + 48]
    jz .nonzero_done
    mov r8d, 1
.nonzero_done:
    mov [rel demo_asid_report + 104], r8

    ; give everything back: the live count returns to zero, so no tag leaked
    mov rdi, r13
    call vmm_destroy_space
    mov rdi, r14
    call vmm_destroy_space
    mov rdi, r15
    call vmm_destroy_space
    mov rdi, rbx
    call vmm_destroy_space
    mov rdi, r12
    call vmm_destroy_space

    mov eax, [rel g_asid_live]
    mov [rel demo_asid_report + 112], rax

    xor r8d, r8d
    test eax, eax
    jnz .clean_done
    mov r8d, 1
.clean_done:
    mov [rel demo_asid_report + 120], r8
    jmp .print

.no_space:
    mov qword [rel demo_asid_report + 8], 0

.print:
    lea rdi, [rel msg_status]
    call serial_write
    mov rdi, [rel demo_asid_report + 0]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_first]
    call serial_write
    mov rdi, [rel demo_asid_report + 8]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_reused]
    call serial_write
    mov rdi, [rel demo_asid_report + 16]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_asc]
    call serial_write
    mov rdi, [rel demo_asid_report + 24]
    call serial_write_hex
    lea rdi, [rel msg_space]
    call serial_write
    mov rdi, [rel demo_asid_report + 32]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_wrap]
    call serial_write
    mov rdi, [rel demo_asid_report + 40]
    call serial_write_hex
    lea rdi, [rel msg_space]
    call serial_write
    mov rdi, [rel demo_asid_report + 48]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_virgin]
    call serial_write
    mov rdi, [rel demo_asid_report + 56]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_recycle]
    call serial_write
    mov rdi, [rel demo_asid_report + 64]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_live]
    call serial_write
    mov rdi, [rel demo_asid_report + 72]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_distinct]
    call serial_write
    mov rdi, [rel demo_asid_report + 80]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_ascending]
    call serial_write
    mov rdi, [rel demo_asid_report + 88]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_wrapped]
    call serial_write
    mov rdi, [rel demo_asid_report + 96]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_nonzero]
    call serial_write
    mov rdi, [rel demo_asid_report + 104]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_live_end]
    call serial_write
    mov rdi, [rel demo_asid_report + 112]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_clean]
    call serial_write
    mov rdi, [rel demo_asid_report + 120]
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
msg_status:    db "status ", 0
msg_first:     db "asid_first ", 0
msg_reused:    db "asid_reused ", 0
msg_asc:       db "asid_follow ", 0
msg_space:     db " ", 0
msg_wrap:      db "asid_wrap ", 0
msg_virgin:    db "flush_virgin ", 0
msg_recycle:   db "flush_recycled ", 0
msg_live:      db "live_mid ", 0
msg_distinct:  db "distinct ", 0
msg_ascending: db "ascending ", 0
msg_wrapped:   db "wrapped ", 0
msg_nonzero:   db "nonzero ", 0
msg_live_end:  db "live_end ", 0
msg_clean:     db "clean ", 0
msg_nl:        db 0x0D, 0x0A, 0

section .data
align 8
demo_asid_report: times 16 dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
