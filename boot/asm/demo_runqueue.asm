; F-060, F-061, F-062 demo. The queue, its bitmap, and the order it hands threads back.
;
; The interesting property is not that a push and a pop are inverses -- that is the easy
; half -- but that the bitmap and the sixty four lists never disagree, and that the order
; inside one priority is the order the threads arrived. So the demo pushes three threads
; on two priorities, pops them one by one, and reads the bitmap after each step: 0xa0 for
; priorities 5 and 7, 0x20 once the urgent one is gone, 0 once the last thread of the last
; priority leaves.

    global demo_runqueue_run

    extern serial_init
    extern serial_write
    extern serial_write_hex
    extern kmalloc
    extern runqueue_init
    extern runqueue_push
    extern runqueue_pop_highest

; field offsets, each one asserted in the header that declares it
%define RQ_BITMAP 0
%define RQ_COUNT  520
%define TH_TID    0
%define TH_PRIO   8

%define THREAD_BYTES 192

%define R_BM0    0
%define R_CNT0   8
%define R_BM     16
%define R_BM_MID 24
%define R_CNT    32
%define R_P1     40
%define R_P2     48
%define R_P3     56
%define R_EMPTY  64
%define R_BM_END 72
%define R_CNT_END 80
%define R_CLEAN  88

section .text

demo_runqueue_run:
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

    lea rdi, [rel rq]
    call runqueue_init

    mov rax, [rel rq + RQ_BITMAP]
    mov [rel demo_runqueue_report + R_BM0], rax

    mov eax, [rel rq + RQ_COUNT]
    mov [rel demo_runqueue_report + R_CNT0], rax

    ; three threads: two at priority 5, one at priority 7
    mov edi, THREAD_BYTES
    call kmalloc
    mov r12, rax
    mov qword [r12 + TH_TID], 1
    mov byte [r12 + TH_PRIO], 5

    mov edi, THREAD_BYTES
    call kmalloc
    mov r13, rax
    mov qword [r13 + TH_TID], 2
    mov byte [r13 + TH_PRIO], 5

    mov edi, THREAD_BYTES
    call kmalloc
    mov r14, rax
    mov qword [r14 + TH_TID], 3
    mov byte [r14 + TH_PRIO], 7

    lea rdi, [rel rq]
    mov rsi, r12
    call runqueue_push
    lea rdi, [rel rq]
    mov rsi, r13
    call runqueue_push
    lea rdi, [rel rq]
    mov rsi, r14
    call runqueue_push

    ; priorities 5 and 7 are not empty, so bits 5 and 7 are set: 0xa0
    mov rax, [rel rq + RQ_BITMAP]
    mov [rel demo_runqueue_report + R_BM], rax

    mov eax, [rel rq + RQ_COUNT]
    mov [rel demo_runqueue_report + R_CNT], rax

    ; the most urgent thread first, and its own tid says so
    lea rdi, [rel rq]
    call runqueue_pop_highest
    mov r15, rax
    mov rax, [r15 + TH_TID]
    mov [rel demo_runqueue_report + R_P1], rax

    ; priority 7 is gone from the bitmap, priority 5 is untouched: 0x20
    mov rax, [rel rq + RQ_BITMAP]
    mov [rel demo_runqueue_report + R_BM_MID], rax

    ; within priority 5, first in is first out
    lea rdi, [rel rq]
    call runqueue_pop_highest
    mov rax, [rax + TH_TID]
    mov [rel demo_runqueue_report + R_P2], rax

    lea rdi, [rel rq]
    call runqueue_pop_highest
    mov rax, [rax + TH_TID]
    mov [rel demo_runqueue_report + R_P3], rax

    ; one more pop on an empty queue answers null rather than a stale thread
    lea rdi, [rel rq]
    call runqueue_pop_highest
    mov [rel demo_runqueue_report + R_EMPTY], rax

    mov rax, [rel rq + RQ_BITMAP]
    mov [rel demo_runqueue_report + R_BM_END], rax

    mov eax, [rel rq + RQ_COUNT]
    mov [rel demo_runqueue_report + R_CNT_END], rax

    mov qword [rel demo_runqueue_report + R_CLEAN], 1

    ; ---- the report, one line per number
    lea rbx, [rel print_pairs]
    mov r15d, print_count
    lea r14, [rel demo_runqueue_report]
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
msg_bm0:     db "bm0 ", 0
msg_cnt0:    db "cnt0 ", 0
msg_bm:      db "bm ", 0
msg_bm_mid:  db "bm_mid ", 0
msg_cnt:     db "cnt ", 0
msg_p1:      db "p1 ", 0
msg_p2:      db "p2 ", 0
msg_p3:      db "p3 ", 0
msg_empty:   db "empty ", 0
msg_bm_end:  db "bm_end ", 0
msg_cnt_end: db "cnt_end ", 0
msg_clean:   db "clean ", 0
msg_nl:      db 0x0D, 0x0A, 0

align 8
print_pairs:
    dq msg_bm0,     R_BM0
    dq msg_cnt0,    R_CNT0
    dq msg_bm,      R_BM
    dq msg_bm_mid,  R_BM_MID
    dq msg_cnt,     R_CNT
    dq msg_p1,      R_P1
    dq msg_p2,      R_P2
    dq msg_p3,      R_P3
    dq msg_empty,   R_EMPTY
    dq msg_bm_end,  R_BM_END
    dq msg_cnt_end, R_CNT_END
    dq msg_clean,   R_CLEAN
print_count equ ($ - print_pairs) / 16

section .bss
align 64
rq: resb 576

section .data
align 8
demo_runqueue_report: times 12 dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
