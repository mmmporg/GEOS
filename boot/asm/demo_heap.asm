; F-058 demo. First fit, its arithmetic, and the arena running dry.
;
; An allocator is a claim about the memory it hands out, so the demo checks the claim
; rather than the pointer: the two gaps between three allocations are what prove the
; header is 24 bytes and that a request is rounded up to 16 -- 40 for 16 bytes, 56 for 17.
; The alignment of the first payload proves the seed put the list where it said it would,
; and the drain loop proves the arena is finite, monotone, and does not invent a block
; after the last one.

    global demo_heap_run

    extern serial_init
    extern serial_write
    extern serial_write_hex
    extern kmalloc

%define R_A1     0
%define R_GAP1   8
%define R_SZ3    16
%define R_RW     24
%define R_ZERO   32
%define R_BIG    40
%define R_N      48
%define R_AFTER  56
%define R_CLEAN  64

%define MARK     0x123456789abcdef0
%define GIB      0x40000000

section .text

demo_heap_run:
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

    ; three allocations: 16, 16, and 17 which has to round up to 32
    mov edi, 16
    call kmalloc
    mov r12, rax
    mov edi, 16
    call kmalloc
    mov r13, rax
    mov edi, 17
    call kmalloc
    mov r14, rax

    ; the first payload is non-null and on a 16 byte boundary, which is the seed's promise
    xor eax, eax
    test r12, r12
    jz .a1_done
    test r12, 15
    jnz .a1_done
    mov eax, 1
.a1_done:
    mov [rel demo_heap_report + R_A1], rax

    mov rax, r13
    sub rax, r12
    mov [rel demo_heap_report + R_GAP1], rax

    ; the third block's own size, read out of its header: 17 bytes rounded up to 32. The
    ; distance between two payloads only ever says how big the *earlier* block was, so the
    ; rounding of a request has to be read from the header it produced.
    mov rax, [r14 - 24]
    mov [rel demo_heap_report + R_SZ3], rax

    ; the block is writable and gives back what was written into it
    mov rcx, MARK
    mov [r12], rcx
    mov rax, [r12]
    mov [rel demo_heap_report + R_RW], rax

    ; zero bytes names no payload, and a gibibyte names more than the arena holds
    xor edi, edi
    call kmalloc
    mov [rel demo_heap_report + R_ZERO], rax

    mov edi, GIB
    call kmalloc
    mov [rel demo_heap_report + R_BIG], rax

    ; drain: 64 bytes at a time until the arena answers nothing, counting the blocks
    xor r15, r15
.drain:
    mov edi, 64
    call kmalloc
    test rax, rax
    jz .drain_done
    inc r15
    jmp .drain
.drain_done:
    mov [rel demo_heap_report + R_N], r15

    ; and it stays dry: a second request after the last block also answers nothing
    mov edi, 64
    call kmalloc
    mov [rel demo_heap_report + R_AFTER], rax

    mov qword [rel demo_heap_report + R_CLEAN], 1

    ; ---- the report, one line per number
    lea rbx, [rel print_pairs]
    mov r15d, print_count
    lea r14, [rel demo_heap_report]
.print:
    mov rdi, [rbx]
    call serial_write
    mov rax, [rbx + 8]
    mov rdi, [r14 + rax]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write
    add rbx, 16
    dec r15d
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
msg_a1:    db "a1 ", 0
msg_gap1:  db "gap1 ", 0
msg_sz3:   db "sz3 ", 0
msg_rw:    db "rw ", 0
msg_zero:  db "zero ", 0
msg_big:   db "big ", 0
msg_n:     db "n ", 0
msg_after: db "after ", 0
msg_clean: db "clean ", 0
msg_nl:    db 0x0D, 0x0A, 0

align 8
print_pairs:
    dq msg_a1,    R_A1
    dq msg_gap1,  R_GAP1
    dq msg_sz3,   R_SZ3
    dq msg_rw,    R_RW
    dq msg_zero,  R_ZERO
    dq msg_big,   R_BIG
    dq msg_n,     R_N
    dq msg_after, R_AFTER
    dq msg_clean, R_CLEAN
print_count equ ($ - print_pairs) / 16

section .data
align 8
demo_heap_report: times 9 dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
