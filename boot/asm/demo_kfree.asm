; F-059 demo. Freeing, and the two merges that make freeing useful.
;
; A free that only clears a bit is correct and useless: the arena would fill with blocks the
; size of the last request. So the demo builds four neighbours, frees the two outer ones and
; the middle, and then reads the header of the first: 96 bytes is three payloads of 16 and
; two headers of 24, which is what a forward and a backward merge of two frees produce. The
; reallocation of exactly that size has to come back at the same address, and the last
; allocation of the run -- almost the whole arena -- only succeeds if everything, tail
; included, ended up in one block again.

    global demo_kfree_run

    extern serial_init
    extern serial_write
    extern serial_write_hex
    extern kmalloc
    extern kfree

%define R_SZ1    0
%define R_F1     8
%define R_SZ2    16
%define R_LINK   24
%define R_REUSE  32
%define R_NUL    40
%define R_WHOLE  48
%define R_CLEAN  56

%define NEARLY_ALL 260000

section .text

demo_kfree_run:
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

    ; four neighbours, each a header plus sixteen bytes of payload
    mov edi, 16
    call kmalloc
    mov r12, rax
    mov edi, 16
    call kmalloc
    mov r13, rax
    mov edi, 16
    call kmalloc
    mov r14, rax
    mov edi, 16
    call kmalloc
    mov r15, rax

    ; free the first: the second is still taken, so nothing merges and the size stays 16
    mov rdi, r12
    call kfree

    mov rax, [r12 - 24]
    mov [rel demo_kfree_report + R_SZ1], rax

    movzx eax, byte [r12 - 16]
    mov [rel demo_kfree_report + R_F1], rax

    ; free the third, then the second: the second now has a free successor to absorb and a
    ; free predecessor to be absorbed by, which is the pair of merges under test
    mov rdi, r14
    call kfree
    mov rdi, r13
    call kfree

    ; 16 + 24 + 16 + 24 + 16 = 96, read out of the header of the block that started it
    mov rax, [r12 - 24]
    mov [rel demo_kfree_report + R_SZ2], rax

    ; and the list now skips over the two absorbed blocks: the first block's successor is
    ; the fourth block's header
    mov rax, [r12 - 8]
    mov rdx, r15
    sub rdx, 24
    xor ecx, ecx
    cmp rax, rdx
    jne .link_done
    mov ecx, 1
.link_done:
    mov [rel demo_kfree_report + R_LINK], rcx

    ; the merged run is exactly what a caller of 96 bytes asks for: first fit has to return
    ; it whole, at the address the run started at
    mov edi, 96
    call kmalloc
    xor ecx, ecx
    cmp rax, r12
    jne .reuse_done
    mov ecx, 1
.reuse_done:
    mov [rel demo_kfree_report + R_REUSE], rcx

    ; a null free is a no-op: the fourth block is still taken, still sixteen
    xor edi, edi
    call kfree

    xor ecx, ecx
    mov rax, [r15 - 24]
    cmp rax, 16
    jne .nul_done
    movzx eax, byte [r15 - 16]
    test eax, eax
    jnz .nul_done
    mov ecx, 1
.nul_done:
    mov [rel demo_kfree_report + R_NUL], rcx

    ; free the two that are left: the fourth absorbs the tail, then the first absorbs the
    ; fourth, and one block covers the arena again. A request of 260000 bytes is more than
    ; any fragment could hold, so it succeeds only if that happened
    mov rdi, r12
    call kfree
    mov rdi, r15
    call kfree

    mov edi, NEARLY_ALL
    call kmalloc
    xor ecx, ecx
    test rax, rax
    jz .whole_done
    mov ecx, 1
.whole_done:
    mov [rel demo_kfree_report + R_WHOLE], rcx

    mov qword [rel demo_kfree_report + R_CLEAN], 1

    ; ---- the report, one line per number
    lea rbx, [rel print_pairs]
    mov r13d, print_count
    lea r14, [rel demo_kfree_report]
.print:
    mov rdi, [rbx]
    call serial_write
    mov rax, [rbx + 8]
    mov rdi, [r14 + rax]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write
    add rbx, 16
    dec r13d
    jnz .print

    add rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

section .rodata
msg_sz1:   db "sz1 ", 0
msg_f1:    db "f1 ", 0
msg_sz2:   db "sz2 ", 0
msg_link:  db "link ", 0
msg_reuse: db "reuse ", 0
msg_nul:   db "nul ", 0
msg_whole: db "whole ", 0
msg_clean: db "clean ", 0
msg_nl:    db 0x0D, 0x0A, 0

align 8
print_pairs:
    dq msg_sz1,   R_SZ1
    dq msg_f1,    R_F1
    dq msg_sz2,   R_SZ2
    dq msg_link,  R_LINK
    dq msg_reuse, R_REUSE
    dq msg_nul,   R_NUL
    dq msg_whole, R_WHOLE
    dq msg_clean, R_CLEAN
print_count equ ($ - print_pairs) / 16

section .data
align 8
demo_kfree_report: times 8 dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
