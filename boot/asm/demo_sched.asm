; F-063, F-064, F-065 demo. An idle thread that exists before any thread does, four
; threads placed by affinity, and the order they come back in.
;
; The two properties worth measuring: after scheduler_init the CPU already has something
; to run -- the idle thread is current, the queue is empty, preemption is open -- and a
; thread that names a CPU which does not exist is adopted by the caller rather than
; dropped, because a thread that exists and never runs is a deadlock with no trace. The
; picks then read the priority order (60 before 48) and the FIFO inside one priority.

    global demo_sched_run

    extern serial_init
    extern serial_write
    extern serial_write_hex
    extern kmalloc
    extern cpu_local_init
    extern g_cpu_locals
    extern g_runqueues
    extern scheduler_init
    extern scheduler_enqueue
    extern scheduler_pick_next

; offsets asserted in cpu_local.h, runqueue.h and thread.h
%define CPU_CURRENT     24
%define CPU_IDLE        40
%define CPU_PREEMPT     56
%define RQ_COUNT        520
%define TH_TID          0
%define TH_PRIO         8
%define TH_CPU          16

%define THREAD_BYTES    192
%define PRIO_NORMAL     48
%define PRIO_URGENT     60
%define CPU_ABSENT      9

%define R_ST       0
%define R_IDLE_NZ  8
%define R_CUR_IDLE 16
%define R_Q0       24
%define R_PC       32
%define R_CNT      40
%define R_H1       48
%define R_N1       56
%define R_N2       64
%define R_N3       72
%define R_BACK     80
%define R_CLEAN    88

section .text

demo_sched_run:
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

    ; GS has to point at the block before anything reads cpu_current
    xor edi, edi
    call cpu_local_init

    xor edi, edi
    call scheduler_init
    movsx rax, eax
    mov [rel demo_sched_report + R_ST], rax

    lea rbx, [rel g_cpu_locals]

    ; the idle thread exists, and it is already the current thread
    mov rax, [rbx + CPU_IDLE]
    xor ecx, ecx
    test rax, rax
    jz .idle_done
    mov ecx, 1
.idle_done:
    mov [rel demo_sched_report + R_IDLE_NZ], rcx

    mov rax, [rbx + CPU_IDLE]
    xor ecx, ecx
    cmp rax, [rbx + CPU_CURRENT]
    jne .cur_done
    mov ecx, 1
.cur_done:
    mov [rel demo_sched_report + R_CUR_IDLE], rcx

    ; its queue is empty and preemption is open
    lea r11, [rel g_runqueues]
    mov eax, [r11 + RQ_COUNT]
    mov [rel demo_sched_report + R_Q0], rax

    mov eax, [rbx + CPU_PREEMPT]
    mov [rel demo_sched_report + R_PC], rax

    ; four threads: two normal, one more urgent than both, and one that names a CPU
    ; which does not exist
    mov edi, THREAD_BYTES
    call kmalloc
    mov r12, rax
    mov qword [r12 + TH_TID], 11
    mov byte [r12 + TH_PRIO], PRIO_NORMAL
    mov byte [r12 + TH_CPU], 0

    mov edi, THREAD_BYTES
    call kmalloc
    mov r13, rax
    mov qword [r13 + TH_TID], 12
    mov byte [r13 + TH_PRIO], PRIO_NORMAL
    mov byte [r13 + TH_CPU], 0

    mov edi, THREAD_BYTES
    call kmalloc
    mov r14, rax
    mov qword [r14 + TH_TID], 13
    mov byte [r14 + TH_PRIO], PRIO_URGENT
    mov byte [r14 + TH_CPU], 0

    mov edi, THREAD_BYTES
    call kmalloc
    mov r15, rax
    mov qword [r15 + TH_TID], 14
    mov byte [r15 + TH_PRIO], PRIO_NORMAL
    mov byte [r15 + TH_CPU], CPU_ABSENT

    mov rdi, r12
    call scheduler_enqueue
    mov rdi, r13
    call scheduler_enqueue
    mov rdi, r14
    call scheduler_enqueue
    mov rdi, r15
    call scheduler_enqueue

    lea r11, [rel g_runqueues]
    mov eax, [r11 + RQ_COUNT]
    mov [rel demo_sched_report + R_CNT], rax

    ; 60 before 48, then the two 48s in the order they arrived, then the adopted one
    call scheduler_pick_next
    mov rax, [rax + TH_TID]
    mov [rel demo_sched_report + R_H1], rax

    call scheduler_pick_next
    mov rax, [rax + TH_TID]
    mov [rel demo_sched_report + R_N1], rax

    call scheduler_pick_next
    mov rax, [rax + TH_TID]
    mov [rel demo_sched_report + R_N2], rax

    call scheduler_pick_next
    mov rax, [rax + TH_TID]
    mov [rel demo_sched_report + R_N3], rax

    ; nothing runnable left: the answer is the idle thread, tid 0
    call scheduler_pick_next
    mov rax, [rax + TH_TID]
    mov [rel demo_sched_report + R_BACK], rax

    mov qword [rel demo_sched_report + R_CLEAN], 1

    ; ---- the report, one line per number
    lea rbx, [rel print_pairs]
    mov r15d, print_count
    lea r14, [rel demo_sched_report]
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
msg_st:       db "st ", 0
msg_idle_nz:  db "idle_nz ", 0
msg_cur_idle: db "cur_idle ", 0
msg_q0:       db "q0 ", 0
msg_pc:       db "pc ", 0
msg_cnt:      db "cnt ", 0
msg_h1:       db "h1 ", 0
msg_n1:       db "n1 ", 0
msg_n2:       db "n2 ", 0
msg_n3:       db "n3 ", 0
msg_back:     db "back ", 0
msg_clean:    db "clean ", 0
msg_nl:       db 0x0D, 0x0A, 0

align 8
print_pairs:
    dq msg_st,       R_ST
    dq msg_idle_nz,  R_IDLE_NZ
    dq msg_cur_idle, R_CUR_IDLE
    dq msg_q0,       R_Q0
    dq msg_pc,       R_PC
    dq msg_cnt,      R_CNT
    dq msg_h1,       R_H1
    dq msg_n1,       R_N1
    dq msg_n2,       R_N2
    dq msg_n3,       R_N3
    dq msg_back,     R_BACK
    dq msg_clean,    R_CLEAN
print_count equ ($ - print_pairs) / 16

section .data
align 8
demo_sched_report: times 12 dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
