; GEOS privilege transition.
; F-009 enter_ring3_iretq, the only way down to Ring 3. iretq is the only
; instruction that can lower the privilege level and reload CS in one step; a far
; return or a jump cannot, so every later entry to user space ends up here.

%include "boot/asm/gdt_selectors.inc"
%include "boot/asm/cpu_offsets.inc"

; the frame iretq expects, from the lowest address: RIP, CS, RFLAGS, RSP, SS
USER_RFLAGS equ 0x202                   ; IF=1, IOPL=0, reserved bit 1 set

; byte offsets inside syscall_frame_t, the order the struct is laid out in
FRAME_NUMBER      equ 0
FRAME_USER_RIP    equ 56
FRAME_USER_RFLAGS equ 64
FRAME_SIZE        equ 72

section .text
bits 64
global enter_ring3_iretq
; void enter_ring3_iretq(uint64_t entry, uint64_t user_rsp)
; RDI carries the user entry point, RSI the user stack top, System V. Never
; returns: the kernel frame is abandoned with the segment registers it had.
enter_ring3_iretq:
    ; SS and CS are pushed with RPL 3: a selector without it is refused by the
    ; CPU at the iretq itself (#GP), which is exactly the failure we want early
    push USER_DS | RPL_USER
    push rsi
    push USER_RFLAGS
    push USER_CS | RPL_USER
    push rdi

    ; from Ring 3, GS must not expose the kernel base. Both GS bases are still
    ; zero here, so the swap is a no-op until cpu_local_init (F-019) gives them a
    ; meaning; doing it now keeps the eventual convention in one place.
    swapgs

    ; all five slots are already on the stack, so the transfer is atomic from the
    ; caller point of view: either Ring 3 runs or the CPU faults here
    iretq

; F-010 syscall_entry_asm, the entry point LSTAR points at.
; Pre: SYSCALL has set CS/SS from STAR, cleared the FMASK bits, put the user RIP in
; RCX and the user RFLAGS in R11. Nothing is saved by the CPU except those two, the
; stack is still the user stack and interrupts are off.
global syscall_entry_asm
extern syscall_dispatch
syscall_entry_asm:
    ; GS base is the user one on entry, the kernel one after the swap. This single
    ; instruction is what makes cpu_local reachable without any register
    swapgs

    ; the user stack is parked in cpu_local and the kernel stack takes over, so the
    ; dispatch runs on memory the user cannot name
    mov [gs:CPU_USER_RSP], rsp
    mov rsp, [gs:CPU_KERNEL_RSP]

    ; the kernel stack carries no ABI guarantee, the dispatch is C and is entitled
    ; to a 16-byte aligned frame. One word is reserved below the frame for the out
    ; value, which also leaves RSP 16-byte aligned once the nine pushes are done.
    and rsp, -16
    push qword 0

    ; frame pushed in reverse: memory order must match syscall_frame_t, number
    ; first at the lowest address, user_rflags last
    push r11
    push rcx
    push r9
    push r8
    push r10
    push rdx
    push rsi
    push rdi
    push rax

    ; out value sits just above the frame, on the same kernel stack
    mov rdi, rsp
    lea rsi, [rsp + FRAME_SIZE]
    mov qword [rsp + FRAME_SIZE], 0
    call syscall_dispatch
    mov rax, [rsp + FRAME_SIZE]

    ; sysret takes its return RIP and RFLAGS from RCX and R11, so those two are
    ; reloaded from the frame, then the frame and its out slot are dropped
    mov rcx, [rsp + FRAME_USER_RIP]
    mov r11, [rsp + FRAME_USER_RFLAGS]
    add rsp, FRAME_SIZE + 8

    ; back to the user stack and the user GS base, in that order: after the swapgs
    ; the kernel structure is no longer addressable through GS
    mov rsp, [gs:CPU_USER_RSP]
    swapgs
    o64 sysret

; F-153 thread_enter_ring3, added during development: no version of the sheet has it,
; and thread_create needed it the moment a thread could be born with a user entry point.
; F-009 takes its two arguments in registers, which is fine for a caller that lives in C
; and fatal for a thread, whose first instruction is reached through switch_to's ret and
; which therefore has no registers worth trusting.
;
; thread_create plants the two words at the top of the thread's kernel stack, in this
; order: the Ring 3 entry point, then the Ring 3 stack top. switch_to's ret lands here
; with RSP below them, so the trampoline only has to move them into the two registers
; F-009 expects. jmp and not call: there is no return address to keep, and a call would
; leave RSP eight bytes off the alignment iretq's frame is built on.
global thread_enter_ring3
thread_enter_ring3:
    pop rdi                                 ; the Ring 3 entry point
    pop rsi                                 ; the Ring 3 stack top
    jmp enter_ring3_iretq

%ifdef SYSCALL_DEMO
; test scaffolding for F-010: the smallest user program that reaches the gate and
; comes back. Copied into a user accessible page by demo_syscall.asm, then run at
; CPL 3, so nothing here may depend on a kernel address.
section .rodata
align 16
global demo_user_stub_start
global demo_user_stub_end
global demo_user_stub_len
demo_user_stub_start:
    mov eax, 0                              ; SYS_NULL
    syscall
    mov qword [0x10000F00], 0x600DCAFE      ; proves the return landed here
.hang:
    jmp .hang
demo_user_stub_end:
demo_user_stub_len equ demo_user_stub_end - demo_user_stub_start
%endif

%ifdef THREAD3_DEMO
; test scaffolding for F-153: the smallest user program that proves which ring it was
; started in. It reads a page the process never mapped, so the #PF's frame carries the
; CS the code actually ran with: 0x23 only if the trampoline did its job.
section .rodata
align 16
global demo_ring3_stub_start
global demo_ring3_stub_len
demo_ring3_stub_start:
    mov rax, [0x700000]                     ; not mapped: the fault is the evidence
    hlt                                     ; never reached
demo_ring3_stub_end:
demo_ring3_stub_len equ demo_ring3_stub_end - demo_ring3_stub_start
%endif

%ifdef SCHEDACT_DEMO
; test scaffolding for F-154: two user programs that differ only in how far they get,
; so that the page fault says which translation tables were loaded. A reads a page it
; maps and one it does not; B reads the same first address, which it does not map.
section .rodata
align 16
global demo_act_stub_a_start
global demo_act_stub_a_len
demo_act_stub_a_start:
    mov rax, [0x500000]                     ; mapped in A: loaded, not faulted
    mov [0x510000], rax                     ; the value proves the load happened
    mov rax, [0x520000]                     ; not mapped: rip 0x400014 is the evidence
    hlt
demo_act_stub_a_end:
demo_act_stub_a_len equ demo_act_stub_a_end - demo_act_stub_a_start

global demo_act_stub_b_start
global demo_act_stub_b_len
demo_act_stub_b_start:
    mov rax, [0x500000]                     ; mapped only in A: cr2 0x500000 is the evidence
    hlt
demo_act_stub_b_end:
demo_act_stub_b_len equ demo_act_stub_b_end - demo_act_stub_b_start
%endif

section .note.GNU-stack noalloc noexec nowrite progbits