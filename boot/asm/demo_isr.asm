; F-028 demo. Two frames, both real: a software interrupt on a claimed vector, and
; a genuine #GP raised by loading a selector that does not exist.
;
; The first one proves the frame is saved and restored rather than merely visited:
; the handler overwrites the saved rax, and the interrupted code must continue with
; that overwritten value. The second proves the error-code path: the CPU pushed a
; code before the stub ran, the handler reads it, and returns by rewriting rip --
; which only works if the frame's field positions are the ones the sheet fixes.

    global demo_isr_run
    global demo_isr_magic
    global demo_isr_hits50
    global demo_isr_hits13
    global demo_isr_seen_rax
    global demo_isr_seen_rbx
    global demo_isr_seen_rflags
    global demo_isr_after_rax
    global demo_isr_gp_err
    global demo_isr_gp_rip
    global demo_isr_resume
    global demo_isr_fault_site

    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern idt_init
    extern isr_register

section .text
demo_isr_run:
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

    mov edi, 0x50
    lea rsi, [rel demo_isr_h50]
    call isr_register

    mov edi, 13
    lea rsi, [rel demo_isr_h13]
    call isr_register

    mov rax, 0x1111222233334444
    mov rbx, 0x5555666677778888
    int 0x50
    ; RESTORE_ALL took rax from the frame, and the handler had changed it there
    mov [rel demo_isr_after_rax], rax

    ; a selector whose index is 0x13 and which the GDT does not describe: the CPU
    ; pushes the error code before any of our code runs
    mov ax, 0x99
demo_isr_fault_site:
    mov ds, ax

demo_isr_resume:
    mov rax, 0x600D28E1
    mov [rel demo_isr_magic], rax

.hang:
    hlt
    jmp .hang

; the handler receives the frame in rdi, offsets straight out of section 2.1
demo_isr_h50:
    mov rax, [rdi + 112]        ; rax
    mov [rel demo_isr_seen_rax], rax
    mov rax, [rdi + 104]        ; rbx
    mov [rel demo_isr_seen_rbx], rax
    mov rax, [rdi + 152]        ; rflags as the CPU left them on entry
    mov [rel demo_isr_seen_rflags], rax

    mov qword [rdi + 112], 0xAAAA
    inc qword [rel demo_isr_hits50]
    ret

demo_isr_h13:
    mov rax, [rdi + 128]        ; error code, pushed by the CPU
    mov [rel demo_isr_gp_err], rax
    mov rax, [rdi + 136]        ; rip, the instruction that faulted
    mov [rel demo_isr_gp_rip], rax

    lea rax, [rel demo_isr_resume]
    mov [rdi + 136], rax        ; resume after the fault instead of repeating it
    inc qword [rel demo_isr_hits13]
    ret

section .data
align 8
demo_isr_magic:       dq 0
demo_isr_hits50:      dq 0
demo_isr_hits13:      dq 0
demo_isr_seen_rax:    dq 0
demo_isr_seen_rbx:    dq 0
demo_isr_seen_rflags: dq 0
demo_isr_after_rax:   dq 0
demo_isr_gp_err:      dq 0
demo_isr_gp_rip:      dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
