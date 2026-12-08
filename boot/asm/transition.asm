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

section .note.GNU-stack noalloc noexec nowrite progbits