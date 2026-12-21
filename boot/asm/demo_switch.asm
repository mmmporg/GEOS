; GEOS switch_to harness, test scaffolding only, never part of a real image.
; F-011 has nothing to switch between yet: no thread exists (F-0xx), no scheduler.
; This harness fabricates the smallest possible pair of contexts, hands the CPU to
; a first thread, lets it yield to a second one, and lets the second one come back.
; Everything it proves is proved by the values the threads leave in memory.

%ifdef SWITCH_DEMO

%include "boot/asm/mem.inc"

CTX_R15 equ 0
CTX_R14 equ 8
CTX_R13 equ 16
CTX_R12 equ 24
CTX_RBP equ 32
CTX_RBX equ 40
CTX_RSP equ 48
CTX_RIP equ 56
CTX_SIZE equ 64

; two distinguishable values per register, so a lost or crossed save is visible
A_R15   equ 0xA1A1A1A1A1A1A1A1
A_R14   equ 0xA2A2A2A2A2A2A2A2
B_R15   equ 0xB1B1B1B1B1B1B1B1
B_R14   equ 0xB2B2B2B2B2B2B2B2
SW_MAGIC equ 0x600D5117

global demo_switch_run
global sw_mark_a1
global sw_mark_a2
global sw_mark_b1
global sw_magic

extern switch_to

section .bss
; markers first, then the contexts, then the stacks. A stack top is an address the
; switch writes to, so nothing else may live there: ordering the block this way
; keeps every write inside the stack that owns it.
align 8
sw_mark_a1:   resq 1
sw_mark_a2:   resq 1
sw_mark_b1:   resq 1
sw_magic:     resq 1

align 16
sw_ctx_boot:  resb CTX_SIZE
sw_ctx_a:     resb CTX_SIZE
sw_ctx_b:     resb CTX_SIZE

align 16
sw_stack_a:   resb 4096
sw_stack_a_top:
align 16
sw_stack_b:   resb 4096
sw_stack_b_top:

section .text
bits 64

; first thread. Reads the registers its context claims to hand over, then yields
; to the second thread and checks, on the way back, that nothing moved.
thread_a:
    mov [rel sw_mark_a1], r15
    ; r14 is loaded here and must survive a thread that clobbers its own r14
    mov r14, A_R14
    lea rdi, [rel sw_ctx_a]
    lea rsi, [rel sw_ctx_b]
    call switch_to

    ; resumed by the second thread's switch back: same stack, same register file
    mov [rel sw_mark_a2], r14
    mov rdx, A_R15
    cmp r15, rdx
    jne .hang

    mov qword [rel sw_magic], SW_MAGIC
.hang:
    cli
    hlt
    jmp .hang

; second thread. Pollutes the callee-saved file on purpose, then goes back to the
; first thread with the context it saved at its own entry.
thread_b:
    mov [rel sw_mark_b1], r15
    mov r14, B_R14
    mov r15, B_R15
    lea rdi, [rel sw_ctx_b]
    lea rsi, [rel sw_ctx_a]
    call switch_to

    ; unreachable, the first thread never yields again
.hang:
    cli
    hlt
    jmp .hang

; void demo_switch_run(void)
demo_switch_run:
    sub rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    ; a hand built context is nothing but a stack top and an entry point, the rest
    ; of the structure is what a later unit (thread_create) will fill
    ; the topmost word of the stack is reserved: switch_to writes the entry point
    ; there before its ret, so RSP must point at it and not above it
    lea rax, [rel sw_stack_a_top]
    sub rax, 8
    lea rdx, [rel sw_ctx_a]
    mov [rdx + CTX_RSP], rax
    lea rax, [rel thread_a]
    mov [rdx + CTX_RIP], rax
    mov rax, A_R15
    mov [rdx + CTX_R15], rax

    lea rax, [rel sw_stack_b_top]
    sub rax, 8
    lea rdx, [rel sw_ctx_b]
    mov [rdx + CTX_RSP], rax
    lea rax, [rel thread_b]
    mov [rdx + CTX_RIP], rax
    mov rax, B_R15
    mov [rdx + CTX_R15], rax

    ; the boot context is saved and never resumed, it only has to be writable
    lea rdi, [rel sw_ctx_boot]
    lea rsi, [rel sw_ctx_a]
    call switch_to

    ; control only comes back here if the first thread never yielded
.hang:
    cli
    hlt
    jmp .hang

%endif

section .note.GNU-stack noalloc noexec nowrite progbits