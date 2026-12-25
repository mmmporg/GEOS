; F-070, F-071, F-072 demo. A capacity that is not a power of two, a full ring that says
; so instead of waiting, and a ring that wraps.
;
; A ring is only correct if the wrap is invisible, so the demo fills it, empties half of
; it, refills past the end of the buffer, and then pops everything: the values have to come
; back in the order they went in, across the boundary. The full case is checked the way an
; interrupt handler needs it -- a refusal, not a spin.

    global demo_ringq_run

    extern serial_init
    extern serial_write
    extern serial_write_hex
    extern ring_queue_init
    extern ring_queue_push
    extern ring_queue_pop

; offsets asserted in ring_queue.h
%define RQ_CAPACITY 8
%define RQ_MASK     12

%define R_BAD_CAP 0
%define R_EMPTY_INIT 8
%define R_OK      16
%define R_MASK    24
%define R_PUSHED  32
%define R_FULL    40
%define R_P1      48
%define R_P2      56
%define R_REFILL  64
%define R_P3      72
%define R_P4      80
%define R_P5      88
%define R_P6      96
%define R_EMPTY   104
%define R_CLEAN   112

section .text

demo_ringq_run:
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

    ; three is not a power of two, and the mask is the whole indexing scheme
    lea rdi, [rel rq]
    lea rsi, [rel slots]
    mov edx, 3
    mov ecx, 4
    call ring_queue_init
    movsx rax, eax
    mov [rel demo_ringq_report + R_BAD_CAP], rax

    ; zero elements is refused too, so nothing is initialised with a mask of -1
    lea rdi, [rel rq]
    lea rsi, [rel slots]
    xor edx, edx
    mov ecx, 4
    call ring_queue_init
    movsx rax, eax
    mov [rel demo_ringq_report + R_EMPTY_INIT], rax

    ; four slots of four bytes
    lea rdi, [rel rq]
    lea rsi, [rel slots]
    mov edx, 4
    mov ecx, 4
    call ring_queue_init
    movsx rax, eax
    mov [rel demo_ringq_report + R_OK], rax

    mov eax, [rel rq + RQ_MASK]
    mov [rel demo_ringq_report + R_MASK], rax

    ; four pushes fill it, the fifth is refused: 1 then 0
    lea rdi, [rel rq]
    lea rsi, [rel item_a1]
    call ring_queue_push
    movzx eax, al
    mov [rel demo_ringq_report + R_PUSHED], rax

    lea rdi, [rel rq]
    lea rsi, [rel item_a2]
    call ring_queue_push
    lea rdi, [rel rq]
    lea rsi, [rel item_a3]
    call ring_queue_push
    lea rdi, [rel rq]
    lea rsi, [rel item_a4]
    call ring_queue_push

    lea rdi, [rel rq]
    lea rsi, [rel item_b0]
    call ring_queue_push
    movzx eax, al
    mov [rel demo_ringq_report + R_FULL], rax

    ; two out, in order
    lea rdi, [rel rq]
    lea rsi, [rel out]
    call ring_queue_pop
    mov eax, [rel out]
    mov [rel demo_ringq_report + R_P1], rax

    lea rdi, [rel rq]
    lea rsi, [rel out]
    call ring_queue_pop
    mov eax, [rel out]
    mov [rel demo_ringq_report + R_P2], rax

    ; two more in, past the end of the buffer: the wrap
    lea rdi, [rel rq]
    lea rsi, [rel item_b1]
    call ring_queue_push
    lea rdi, [rel rq]
    lea rsi, [rel item_b2]
    call ring_queue_push
    movzx eax, al
    mov [rel demo_ringq_report + R_REFILL], rax

    ; and the four that are left come out in the order they went in
    lea rdi, [rel rq]
    lea rsi, [rel out]
    call ring_queue_pop
    mov eax, [rel out]
    mov [rel demo_ringq_report + R_P3], rax

    lea rdi, [rel rq]
    lea rsi, [rel out]
    call ring_queue_pop
    mov eax, [rel out]
    mov [rel demo_ringq_report + R_P4], rax

    lea rdi, [rel rq]
    lea rsi, [rel out]
    call ring_queue_pop
    mov eax, [rel out]
    mov [rel demo_ringq_report + R_P5], rax

    lea rdi, [rel rq]
    lea rsi, [rel out]
    call ring_queue_pop
    mov eax, [rel out]
    mov [rel demo_ringq_report + R_P6], rax

    ; empty again, and a pop says so
    lea rdi, [rel rq]
    lea rsi, [rel out]
    call ring_queue_pop
    movzx eax, al
    mov [rel demo_ringq_report + R_EMPTY], rax

    mov qword [rel demo_ringq_report + R_CLEAN], 1

    ; ---- the report, one line per number
    lea rbx, [rel print_pairs]
    mov r15d, print_count
    lea r14, [rel demo_ringq_report]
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
item_a1: dd 0x000000a1
item_a2: dd 0x000000a2
item_a3: dd 0x000000a3
item_a4: dd 0x000000a4
item_b0: dd 0x000000b0
item_b1: dd 0x000000b1
item_b2: dd 0x000000b2

msg_bad_cap:  db "bad_cap ", 0
msg_empty_init: db "empty_init ", 0
msg_ok:       db "ok ", 0
msg_mask:     db "mask ", 0
msg_pushed:   db "pushed ", 0
msg_full:     db "full ", 0
msg_p1:       db "p1 ", 0
msg_p2:       db "p2 ", 0
msg_refill:   db "refill ", 0
msg_p3:       db "p3 ", 0
msg_p4:       db "p4 ", 0
msg_p5:       db "p5 ", 0
msg_p6:       db "p6 ", 0
msg_empty:    db "empty ", 0
msg_clean:    db "clean ", 0
msg_nl:       db 0x0D, 0x0A, 0

align 8
print_pairs:
    dq msg_bad_cap,    R_BAD_CAP
    dq msg_empty_init, R_EMPTY_INIT
    dq msg_ok,         R_OK
    dq msg_mask,       R_MASK
    dq msg_pushed,     R_PUSHED
    dq msg_full,       R_FULL
    dq msg_p1,         R_P1
    dq msg_p2,         R_P2
    dq msg_refill,     R_REFILL
    dq msg_p3,         R_P3
    dq msg_p4,         R_P4
    dq msg_p5,         R_P5
    dq msg_p6,         R_P6
    dq msg_empty,      R_EMPTY
    dq msg_clean,      R_CLEAN
print_count equ ($ - print_pairs) / 16

section .bss
align 64
rq: resb 128
out: resd 1
align 8
slots: resb 64

section .data
align 8
demo_ringq_report: times 15 dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
