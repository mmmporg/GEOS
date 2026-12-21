; F-021 demo. Initialises the GS block first, then rebuilds and reloads the GDT,
; and reads back everything the reload could have broken: the descriptor as the
; processor reports it through sgdt, the four selectors the reload set, the table
; bytes themselves, and the GS base, which a careless segment reload would have
; flattened to zero.

    global demo_gdt_run
    global demo_gdt_magic
    global demo_gdt_sgdt_limit
    global demo_gdt_sgdt_base
    global demo_gdt_cs
    global demo_gdt_ds
    global demo_gdt_es
    global demo_gdt_ss
    global demo_gdt_tr
    global demo_gdt_e0
    global demo_gdt_e1
    global demo_gdt_e2
    global demo_gdt_e3
    global demo_gdt_e4
    global demo_gdt_tss_access
    global demo_gdt_gs_after

    extern cpu_local_init
    extern gdt_init
    extern gdt64

%include "boot/asm/cpu_offsets.inc"

section .text
demo_gdt_run:
    push rbp
    mov rbp, rsp
    push rbx
    sub rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8

    ; the block first, so that the segment reload has something to destroy
    xor edi, edi
    call cpu_local_init

    call gdt_init

    ; what the processor now believes, not what the code intended
    sgdt [rel demo_gdt_sgdt]
    movzx rax, word [rel demo_gdt_sgdt]
    mov [rel demo_gdt_sgdt_limit], rax
    mov rax, [rel demo_gdt_sgdt + 2]
    mov [rel demo_gdt_sgdt_base], rax

    xor rax, rax
    mov ax, cs
    mov [rel demo_gdt_cs], rax
    mov ax, ds
    mov [rel demo_gdt_ds], rax
    mov ax, es
    mov [rel demo_gdt_es], rax
    mov ax, ss
    mov [rel demo_gdt_ss], rax

    xor rax, rax
    str ax
    mov [rel demo_gdt_tr], rax

    ; the table as it stands, through the alias C uses
    mov rbx, gdt64

    mov rax, [rbx + 0]
    mov [rel demo_gdt_e0], rax
    mov rax, [rbx + 8]
    mov [rel demo_gdt_e1], rax
    mov rax, [rbx + 16]
    mov [rel demo_gdt_e2], rax
    mov rax, [rbx + 24]
    mov [rel demo_gdt_e3], rax
    mov rax, [rbx + 32]
    mov [rel demo_gdt_e4], rax

    ; the type byte of the TSS descriptor, which gdt_init must have left alone
    movzx rax, byte [rbx + 0x2d]
    mov [rel demo_gdt_tss_access], rax

    ; and the GS base, read the way the kernel reads it
    mov rax, [gs:CPU_SELF]
    mov [rel demo_gdt_gs_after], rax

    mov rax, 0x600D21D1
    mov [rel demo_gdt_magic], rax

    add rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    pop rbx
    pop rbp
    ret

section .data
align 8
demo_gdt_sgdt:        times 10 db 0
align 8
demo_gdt_magic:       dq 0
demo_gdt_sgdt_limit:  dq 0
demo_gdt_sgdt_base:   dq 0
demo_gdt_cs:          dq 0
demo_gdt_ds:          dq 0
demo_gdt_es:          dq 0
demo_gdt_ss:          dq 0
demo_gdt_tr:          dq 0
demo_gdt_e0:          dq 0
demo_gdt_e1:          dq 0
demo_gdt_e2:          dq 0
demo_gdt_e3:          dq 0
demo_gdt_e4:          dq 0
demo_gdt_tss_access:  dq 0
demo_gdt_gs_after:    dq 0

section .note.GNU-stack noalloc noexec nowrite progbits