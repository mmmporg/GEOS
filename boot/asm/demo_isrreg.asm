; F-027 demo. Claims two vectors, asks for one of them again, asks twice with a
; null handler, then walks the whole table to count what is actually non-zero. The
; count is the assertion that matters: a registry that answers correctly and
; scribbles elsewhere is the failure mode a return value cannot show.

    global demo_isrreg_run
    global demo_isrreg_a
    global demo_isrreg_b
    global demo_isrreg_rc_first
    global demo_isrreg_rc_busy
    global demo_isrreg_rc_other
    global demo_isrreg_rc_null_busy
    global demo_isrreg_rc_null_free
    global demo_isrreg_slot41
    global demo_isrreg_slot42
    global demo_isrreg_nonzero
    global demo_isrreg_magic

    extern isr_register
    extern g_irq_handlers

section .text
demo_isrreg_run:
    push rbp
    mov rbp, rsp
    push rbx
    sub rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8

    mov edi, 0x41
    lea rsi, [rel demo_isrreg_a]
    call isr_register
    movsxd rax, eax
    mov [rel demo_isrreg_rc_first], rax

    ; the same vector again, with different code: must be refused
    mov edi, 0x41
    lea rsi, [rel demo_isrreg_b]
    call isr_register
    movsxd rax, eax
    mov [rel demo_isrreg_rc_busy], rax

    ; and a free vector still works afterwards: a refusal must not close the table
    mov edi, 0x42
    lea rsi, [rel demo_isrreg_b]
    call isr_register
    movsxd rax, eax
    mov [rel demo_isrreg_rc_other], rax

    ; null on a claimed vector, then null on a free one: both invalid, in that order
    mov edi, 0x41
    xor esi, esi
    call isr_register
    movsxd rax, eax
    mov [rel demo_isrreg_rc_null_busy], rax

    mov edi, 0x20
    xor esi, esi
    call isr_register
    movsxd rax, eax
    mov [rel demo_isrreg_rc_null_free], rax

    ; what was stored, read back from the table itself
    mov rbx, [rel g_irq_handlers + 0x41 * 8]
    mov [rel demo_isrreg_slot41], rbx
    mov rbx, [rel g_irq_handlers + 0x42 * 8]
    mov [rel demo_isrreg_slot42], rbx

    ; 256 slots, and only two may be non-null. lea, not mov: the walk starts at the
    ; table's address, and both ends must be taken through the same alias or the
    ; unsigned compare never ends
    lea rbx, [rel g_irq_handlers]
    lea rcx, [rel g_irq_handlers + 256 * 8]
    xor edx, edx
.count:
    cmp qword [rbx], 0
    je .next
    inc edx
.next:
    add rbx, 8
    cmp rbx, rcx
    jb .count
    mov [rel demo_isrreg_nonzero], rdx

    mov rax, 0x600D27E1
    mov [rel demo_isrreg_magic], rax

.hang:
    hlt
    jmp .hang

; two distinct addresses, never called in this unit: F-028 is what enters them
demo_isrreg_a:
    ret

demo_isrreg_b:
    ret

section .data
align 8
demo_isrreg_rc_first:     dq 0
demo_isrreg_rc_busy:      dq 0
demo_isrreg_rc_other:     dq 0
demo_isrreg_rc_null_busy: dq 0
demo_isrreg_rc_null_free: dq 0
demo_isrreg_slot41:       dq 0
demo_isrreg_slot42:       dq 0
demo_isrreg_nonzero:      dq 0
demo_isrreg_magic:        dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
