; F-066 to F-069 demo. A tick that decides and does not switch, a yield that does, and
; the two functions that decide whether preemption is allowed at all.
;
; The round trip is the part that matters. The demo builds a thread B whose context was
; never saved by a switch -- only a stack top and an entry point, which is exactly what
; switch_to promises a fresh context may be -- yields to it, and B hands the CPU back to
; the idle thread. Everything after the yield runs because B's switch came back, so the
; counter B left in memory and the state it left behind are the proof that a real handover
; happened twice, once in each direction, through scheduler_switch.

    global demo_sched2_run

    extern serial_init
    extern serial_write
    extern serial_write_hex
    extern kmalloc
    extern cpu_local_init
    extern g_cpu_locals
    extern g_ticks
    extern g_runqueues
    extern scheduler_init
    extern scheduler_enqueue
    extern scheduler_yield
    extern scheduler_tick
    extern scheduler_switch
    extern preempt_disable
    extern preempt_enable
    extern demo_sched2_trampoline

; offsets asserted in thread.h, cpu_local.h and scheduler.h
%define TH_TID        0
%define TH_STATE      4
%define TH_PRIO       8
%define TH_QUANTUM    12
%define TH_CPU        16
%define TH_KSTACK     32
%define TH_CTX_RSP    96
%define TH_CTX_RIP    104
%define CPU_CURRENT   24
%define CPU_IDLE      40
%define CPU_PREEMPT   56
%define CPU_FLAGS     60

%define THREAD_BYTES  192
%define KSTACK        16384
%define PRIO_NORMAL   48
%define PRIO_ENGINE   63
%define NEED_RESCHED  8
%define ZOMBIE        3

%define R_Q1      0
%define R_RAN     8
%define R_BACK_TID 16
%define R_B_STATE 24
%define R_TQ      32
%define R_TF      40
%define R_GT      48
%define R_EQ      56
%define R_EF      64
%define R_D2      72
%define R_E1      80
%define R_E0      88
%define R_CLEAN   96

section .text

demo_sched2_run:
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
    lea rdi, [rel msg_start]
    call serial_write

    xor edi, edi
    call cpu_local_init
    xor edi, edi
    call scheduler_init

    ; ---- the thread that has never run: a stack, an entry point, and nothing else
    mov edi, THREAD_BYTES
    call kmalloc
    mov r12, rax

    ; zeroed field by field would be 24 stores, and a stale r12 restored by the switch
    ; into somebody else's frame is exactly the kind of fault this demo is meant to rule
    ; out, so the whole block is cleared first
    mov rdi, r12
    xor eax, eax
    mov ecx, THREAD_BYTES
    rep stosb

    mov edi, KSTACK
    call kmalloc
    mov r13, rax

    mov qword [r12 + TH_TID], 21
    mov dword [r12 + TH_STATE], 0
    mov byte [r12 + TH_PRIO], PRIO_NORMAL
    mov dword [r12 + TH_QUANTUM], 4
    mov byte [r12 + TH_CPU], 0
    mov [r12 + TH_KSTACK], r13

    ; switch_to writes the return address at [rsp] and then pops it, so a fresh context
    ; starts one slot below the top: the ret then leaves RSP at the top, which is the
    ; empty stack convention. Starting at the top itself would write eight bytes past the
    ; end of the stack.
    mov rax, r13
    add rax, KSTACK
    sub rax, 8
    mov [r12 + TH_CTX_RSP], rax

    lea rax, [rel demo_sched2_trampoline]
    mov [r12 + TH_CTX_RIP], rax

    mov rdi, r12
    call scheduler_enqueue

    ; one thread on the queue, and the demo is about to stop being the running one
    lea r11, [rel g_runqueues]
    mov eax, [r11 + 520]
    mov [rel demo_sched2_report + R_Q1], rax

    ; ---- the handover: B runs, B comes back
    mov rdi, r12
    mov [rel b_ptr], rdi
    call scheduler_yield

    ; ---- everything below this line is reached because B switched back
    lea rbx, [rel g_cpu_locals]

    mov rax, [rbx + CPU_CURRENT]
    mov eax, [rax + TH_TID]
    mov [rel demo_sched2_report + R_BACK_TID], rax

    mov eax, [r12 + TH_STATE]
    mov [rel demo_sched2_report + R_B_STATE], rax

    ; ---- the tick: it spends the quantum and raises the flag, and switches nothing
    mov r14, [rbx + CPU_IDLE]
    mov dword [r14 + TH_QUANTUM], 1
    mov dword [rbx + CPU_FLAGS], 0

    call scheduler_tick

    mov eax, [r14 + TH_QUANTUM]
    mov [rel demo_sched2_report + R_TQ], rax

    mov eax, [rbx + CPU_FLAGS]
    mov [rel demo_sched2_report + R_TF], rax

    ; ---- the engine: the same tick, on a thread that is never preempted
    mov edi, THREAD_BYTES
    call kmalloc
    mov r15, rax
    mov rdi, r15
    xor eax, eax
    mov ecx, THREAD_BYTES
    rep stosb
    mov byte [r15 + TH_PRIO], PRIO_ENGINE
    mov dword [r15 + TH_QUANTUM], 5

    lea rbx, [rel g_cpu_locals]
    mov rax, [rbx + CPU_CURRENT]
    mov [rel saved_current], rax
    mov [rbx + CPU_CURRENT], r15
    mov dword [rbx + CPU_FLAGS], 0

    call scheduler_tick

    lea rbx, [rel g_cpu_locals]
    mov eax, [r15 + TH_QUANTUM]
    mov [rel demo_sched2_report + R_EQ], rax

    mov eax, [rbx + CPU_FLAGS]
    mov [rel demo_sched2_report + R_EF], rax

    mov rax, [rel saved_current]
    mov [rbx + CPU_CURRENT], rax

    mov rax, [rel g_ticks]
    mov [rel demo_sched2_report + R_GT], rax

    ; ---- the counter: two disables, then the two enables that spend them
    call preempt_disable
    call preempt_disable

    lea rbx, [rel g_cpu_locals]
    mov eax, [rbx + CPU_PREEMPT]
    mov [rel demo_sched2_report + R_D2], rax

    call preempt_enable
    lea rbx, [rel g_cpu_locals]
    mov eax, [rbx + CPU_PREEMPT]
    mov [rel demo_sched2_report + R_E1], rax

    ; the flag was cleared by the tick test on the engine thread, so this enable reaches
    ; zero without a switch: a count of zero is the only thing that may yield, and the
    ; state of the flag decides whether it does
    call preempt_enable
    lea rbx, [rel g_cpu_locals]
    mov eax, [rbx + CPU_PREEMPT]
    mov [rel demo_sched2_report + R_E0], rax

    mov qword [rel demo_sched2_report + R_CLEAN], 1

    ; ---- the report, one line per number
    lea rbx, [rel print_pairs]
    mov r15d, print_count
    lea r14, [rel demo_sched2_report]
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

; The thread B runs here, on its own stack, with RSP at the top of it. It counts itself,
; marks itself ZOMBIE so that nothing puts it back on the queue, and hands the CPU to the
; idle thread; the switch restores the frame of whoever yielded to it, which is the demo.
demo_sched2_trampoline:
    inc qword [rel demo_sched2_report + R_RAN]

    mov rax, [rel b_ptr]
    mov dword [rax + TH_STATE], ZOMBIE

    lea rax, [rel g_cpu_locals]
    mov rdi, [rax + CPU_IDLE]
    call scheduler_switch

    ; unreachable: the idle thread never yields back here
.halt:
    cli
    hlt
    jmp .halt

section .rodata
msg_start:    db "s2 start", 0x0D, 0x0A, 0
msg_q1:       db "q1 ", 0
msg_ran:      db "ran ", 0
msg_back_tid: db "back_tid ", 0
msg_b_state:  db "b_state ", 0
msg_tq:       db "tq ", 0
msg_tf:       db "tf ", 0
msg_gt:       db "gt ", 0
msg_eq:       db "eq ", 0
msg_ef:       db "ef ", 0
msg_d2:       db "d2 ", 0
msg_e1:       db "e1 ", 0
msg_e0:       db "e0 ", 0
msg_clean:    db "clean ", 0
msg_nl:       db 0x0D, 0x0A, 0

align 8
print_pairs:
    dq msg_q1,       R_Q1
    dq msg_ran,      R_RAN
    dq msg_back_tid, R_BACK_TID
    dq msg_b_state,  R_B_STATE
    dq msg_tq,       R_TQ
    dq msg_tf,       R_TF
    dq msg_gt,       R_GT
    dq msg_eq,       R_EQ
    dq msg_ef,       R_EF
    dq msg_d2,       R_D2
    dq msg_e1,       R_E1
    dq msg_e0,       R_E0
    dq msg_clean,    R_CLEAN
print_count equ ($ - print_pairs) / 16

section .data
align 8
demo_sched2_report: times 13 dq 0
saved_current: dq 0
b_ptr:         dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
