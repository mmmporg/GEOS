; F-025 demo. Installs the 256 gates, reads a few of them back, reads the register
; the CPU actually holds, then takes an interrupt on vector 0x30. The interrupt
; never returns: it parks in isr_common, which records which vector arrived. That
; is the part a table dump cannot prove -- the gates point at code, not at numbers.

    global demo_idt_run
    global demo_idt_magic
    global demo_idt_limit
    global demo_idt_base
    global demo_idt_g0_off
    global demo_idt_g0_sel
    global demo_idt_g0_type
    global demo_idt_g0_ist
    global demo_idt_g2_ist
    global demo_idt_g8_ist
    global demo_idt_g18_ist
    global demo_idt_g255_off
    global demo_idt_g255_type
    global demo_idt_g255_ist

    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern idt_init
    extern idt64
    extern isr_stub_table

section .text
demo_idt_run:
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

    ; vector 0: the target reassembled the way the processor reads it
    ; a gate is not a GDT descriptor: offset_mid sits at byte 6, so in the first
    ; qword it is bits 48:63, while offset_low is bits 0:15 and the selector sits
    ; between them
    mov rcx, [rbx + 0]
    mov rax, rcx
    and rax, 0xFFFF            ; offset bits 15:0
    mov rdx, rcx
    shr rdx, 48
    shl rdx, 16                ; offset bits 31:16
    or rax, rdx
    mov edx, [rbx + 8]         ; offset bits 63:32
    shl rdx, 32
    or rax, rdx
    mov [rel demo_idt_g0_off], rax

    movzx rax, word [rbx + 2]
    mov [rel demo_idt_g0_sel], rax
    movzx rax, byte [rbx + 5]
    mov [rel demo_idt_g0_type], rax
    movzx rax, byte [rbx + 4]
    mov [rel demo_idt_g0_ist], rax

    ; the three vectors that carry an IST index, and one that must not
    movzx rax, byte [rbx + 2 * 16 + 4]
    mov [rel demo_idt_g2_ist], rax
    movzx rax, byte [rbx + 8 * 16 + 4]
    mov [rel demo_idt_g8_ist], rax
    movzx rax, byte [rbx + 18 * 16 + 4]
    mov [rel demo_idt_g18_ist], rax

    ; the last vector, the one a limit computed one byte short would lose
    mov rcx, [rbx + 255 * 16]
    mov rax, rcx
    and rax, 0xFFFF
    mov rdx, rcx
    shr rdx, 48
    shl rdx, 16
    or rax, rdx
    mov edx, [rbx + 255 * 16 + 8]
    shl rdx, 32
    or rax, rdx
    mov [rel demo_idt_g255_off], rax
    movzx rax, byte [rbx + 255 * 16 + 5]
    mov [rel demo_idt_g255_type], rax
    movzx rax, byte [rbx + 255 * 16 + 4]
    mov [rel demo_idt_g255_ist], rax

    ; and the register, not the table: what the CPU will actually walk
    sidt [rel demo_idt_descriptor]
    movzx rax, word [rel demo_idt_descriptor]
    mov [rel demo_idt_limit], rax
    mov rax, [rel demo_idt_descriptor + 2]
    mov [rel demo_idt_base], rax

    mov rax, 0x600D25E1
    mov [rel demo_idt_magic], rax

    ; vector 0x30 is not used by the architecture: nothing pushes it but this
    ; instruction, so whatever is recorded afterwards came from this gate
    mov eax, 0x30
    int 0x30

    ; unreachable: isr_common parks. If execution ever gets here the gate did not
    ; point at the stub, and the witness below says so
    mov rax, 0xBAD00000
    mov [rel demo_idt_magic], rax

    add rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    pop rbx
    pop rbp
    ret

section .bss
align 8
demo_idt_descriptor: resb 10

section .data
align 8
demo_idt_magic:     dq 0
demo_idt_limit:     dq 0
demo_idt_base:      dq 0
demo_idt_g0_off:    dq 0
demo_idt_g0_sel:    dq 0
demo_idt_g0_type:   dq 0
demo_idt_g0_ist:    dq 0
demo_idt_g2_ist:    dq 0
demo_idt_g8_ist:    dq 0
demo_idt_g18_ist:   dq 0
demo_idt_g255_off:  dq 0
demo_idt_g255_type: dq 0
demo_idt_g255_ist:  dq 0

section .note.GNU-stack noalloc noexec nowrite progbits