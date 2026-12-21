; F-026 demo. Installs the 256 gates, then replaces two of them through
; idt_set_gate and takes an interrupt on the one that belongs to no vector the
; architecture defines. The handler increments a counter and returns, so the demo
; carries on afterwards: a gate that points at the wrong code cannot fake that,
; because the resume only happens if the frame was the frame the CPU pushed.

    global demo_setgate_run
    global demo_setgate_target
    global demo_setgate_magic
    global demo_setgate_hits
    global demo_setgate_off
    global demo_setgate_sel
    global demo_setgate_type
    global demo_setgate_ist
    global demo_setgate_ist2
    global demo_setgate_neighbours
    global demo_setgate_g0_off
    global demo_setgate_g0_type

    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern idt_init
    extern idt_set_gate
    extern idt64
    extern isr_stub_table

; reassemble the target of one gate the way the processor reads it. The first
; qword holds offset_low, selector, ist and type_attr, with offset_mid above the
; selector at bits 48:63 -- a gate is not a GDT descriptor.
%macro GATE_OFFSET 2
    mov rcx, [%1 + %2]
    mov rax, rcx
    and rax, 0xFFFF
    mov rdx, rcx
    shr rdx, 48
    shl rdx, 16
    or rax, rdx
    mov edx, [%1 + %2 + 8]
    shl rdx, 32
    or rax, rdx
%endmacro

section .text
demo_setgate_run:
    push rbp
    mov rbp, rsp
    push rbx
    sub rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8

    xor edi, edi
    call cpu_local_init
    call gdt_init
    xor edi, edi
    call tss_init
    call idt_init

    mov rbx, idt64

    ; what the 256-gate pass left behind, read through the same reader: this unit
    ; moved the write out of idt_init, so the first gate has to look unchanged
    GATE_OFFSET rbx, 0
    mov [rel demo_setgate_g0_off], rax
    movzx rax, byte [rbx + 5]
    mov [rel demo_setgate_g0_type], rax

    ; 0x41 carries our own code, DPL 0, on the current stack; 0x42 gets IST2 and
    ; is only read back, never fired, because no slot is filled in this demo
    mov edi, 0x41
    lea rsi, [rel demo_setgate_target]
    xor edx, edx
    xor ecx, ecx
    call idt_set_gate

    mov edi, 0x42
    lea rsi, [rel demo_setgate_target]
    xor edx, edx
    mov ecx, 2
    call idt_set_gate

    GATE_OFFSET rbx, (0x41 * 16)
    mov [rel demo_setgate_off], rax
    movzx rax, word [rbx + 0x41 * 16 + 2]
    mov [rel demo_setgate_sel], rax
    movzx rax, byte [rbx + 0x41 * 16 + 5]
    mov [rel demo_setgate_type], rax
    movzx rax, byte [rbx + 0x41 * 16 + 4]
    mov [rel demo_setgate_ist], rax
    movzx rax, byte [rbx + 0x42 * 16 + 4]
    mov [rel demo_setgate_ist2], rax

    ; the neighbours on either side are what matters: a writer that moved the base
    ; pointer instead of computing an index damages them, not the gate it set
    GATE_OFFSET rbx, (0x40 * 16)
    mov rcx, [rel isr_stub_table + 0x40 * 8]
    cmp rax, rcx
    jne .neighbours_off
    GATE_OFFSET rbx, (0x43 * 16)
    mov rcx, [rel isr_stub_table + 0x43 * 8]
    cmp rax, rcx
    jne .neighbours_off
    mov rax, 1
    jmp .neighbours_done
.neighbours_off:
    xor eax, eax
.neighbours_done:
    mov [rel demo_setgate_neighbours], rax

    mov rsi, 0x600D26E1
    mov [rel demo_setgate_magic], rsi

    ; if this reached a stub, isr_common parks and the two markers stay as they are
    mov eax, 0x41
    int 0x41

    ; only reached if the handler returned through its own iretq
    mov rax, 0x600D26E2
    mov [rel demo_setgate_magic], rax

.hang:
    hlt
    jmp .hang

; what a driver's own vector looks like: no frame to build yet (F-028), just a
; count and the return the processor expects
demo_setgate_target:
    inc qword [rel demo_setgate_hits]
    iretq

section .data
align 8
demo_setgate_magic:      dq 0
demo_setgate_hits:       dq 0
demo_setgate_off:        dq 0
demo_setgate_sel:        dq 0
demo_setgate_type:       dq 0
demo_setgate_ist:        dq 0
demo_setgate_ist2:       dq 0
demo_setgate_neighbours: dq 0
demo_setgate_g0_off:     dq 0
demo_setgate_g0_type:    dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
