; F-019 demo. Initialises CPU 0, then reads back what the CPU actually holds:
; the two halves of the GS pair from the MSRs, and the fields of the block from
; memory. The monitor reads the markers, so the test compares the CPU's answer
; with the linker's idea of where the block is, not with itself.

    global demo_local_run
    global demo_local_magic
    global demo_gs_base
    global demo_kernel_gs_base
    global demo_self
    global demo_index
    global demo_lapic
    global demo_preempt

    extern cpu_local_init
    extern g_cpu_locals

section .text
demo_local_run:
    push rbp
    mov rbp, rsp
    push rbx
    sub rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8

    xor edi, edi
    call cpu_local_init

    ; GS_BASE, as the hardware reports it
    mov ecx, 0xC0000101
    rdmsr
    shl rdx, 32
    or rax, rdx
    mov [rel demo_gs_base], rax

    ; KERNEL_GS_BASE, the other half of the pair
    mov ecx, 0xC0000102
    rdmsr
    shl rdx, 32
    or rax, rdx
    mov [rel demo_kernel_gs_base], rax

    ; and the block it points at, through its own address rather than through GS
    lea rbx, [rel g_cpu_locals]

    mov rax, [rbx + 16]
    mov [rel demo_self], rax

    mov eax, [rbx + 48]
    mov [rel demo_index], rax

    mov eax, [rbx + 52]
    mov [rel demo_lapic], rax

    mov eax, [rbx + 56]
    mov [rel demo_preempt], rax

    mov rax, 0x600D19C1
    mov [rel demo_local_magic], rax

    add rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    pop rbx
    pop rbp
    ret

section .data
align 8
demo_local_magic:     dq 0
demo_gs_base:         dq 0
demo_kernel_gs_base:  dq 0
demo_self:            dq 0
demo_index:           dq 0
demo_lapic:           dq 0
demo_preempt:         dq 0

section .note.GNU-stack noalloc noexec nowrite progbits