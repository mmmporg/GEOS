; GEOS thread switching.
; F-011 switch_to, the only instruction sequence allowed to move a CPU from one
; kernel stack to another. Everything else in the scheduler decides *who* runs;
; this file decides *how* the hardware is handed over.

; context_t of the reference sheet section 2.3, 64 bytes, 16 byte aligned. The
; eight fields are the callee-saved set plus RSP and RIP, which is exactly the
; state a C function is allowed to assume survives a call.
CTX_R15 equ 0
CTX_R14 equ 8
CTX_R13 equ 16
CTX_R12 equ 24
CTX_RBP equ 32
CTX_RBX equ 40
CTX_RSP equ 48
CTX_RIP equ 56
CTX_SIZE equ 64

section .text
bits 64
global switch_to
; void switch_to(context_t *prev, context_t *next)
; Pre: preemption off, both stacks are kernel stacks, next is either suspended or
; freshly built. Post: the caller of this unit is running on next, prev holds the
; state to resume it later.
switch_to:
    ; the six callee-saved registers, in the order of the structure
    mov [rdi + CTX_R15], r15
    mov [rdi + CTX_R14], r14
    mov [rdi + CTX_R13], r13
    mov [rdi + CTX_R12], r12
    mov [rdi + CTX_RBP], rbp
    mov [rdi + CTX_RBX], rbx

    ; RSP is saved as it stands, pointing at the return address the call pushed,
    ; and RIP is that same word read out. The two fields are therefore redundant
    ; for a suspended thread, and that is what makes a hand built context
    ; possible: a builder only has to give a stack top and an entry point.
    mov [rdi + CTX_RSP], rsp
    mov rax, [rsp]
    mov [rdi + CTX_RIP], rax

    ; restore the other side, registers first: RSP is still valid until the last
    ; moment, and RAX carries the RIP across so no load happens after the switch
    mov r15, [rsi + CTX_R15]
    mov r14, [rsi + CTX_R14]
    mov r13, [rsi + CTX_R13]
    mov r12, [rsi + CTX_R12]
    mov rbp, [rsi + CTX_RBP]
    mov rbx, [rsi + CTX_RBX]
    mov rax, [rsi + CTX_RIP]
    mov rsp, [rsi + CTX_RSP]

    ; the target slot is written back rather than trusted, so a fresh context that
    ; never ran needs nothing more than its entry point in RIP, and a suspended
    ; one gets its own return address rewritten with the same value
    mov [rsp], rax
    ret

section .note.GNU-stack noalloc noexec nowrite progbits