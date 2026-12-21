; F-045 demo. Adopts the boot tables and reads back what the adoption did.
;
; Three things are worth looking at, and none of them can be judged from the status
; alone. That the two windows exist and that the direct map starts at frame zero --
; because a direct map offset by one frame passes every later test and corrupts
; memory quietly. That the device pages ended up uncached, read back from the leaf
; entry itself and not from the field this unit just wrote. And that the CR4 bits the
; kernel wanted are the ones it got, given that a machine without SMAP must be
; reported as such instead of looking like a failed enable.
;
; The bits are compared against the CPUID mask the unit published, so this demo
; passes on a processor without SMEP as well as on one with it.

    global demo_vmm_run

    extern serial_init
    extern serial_write
    extern serial_write_hex
    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern idt_init
    extern vmm_init

    extern g_vmm

%define V_PML4   0
%define V_UC     8
%define V_CPU    12

%define DIRECT_BASE 0xFFFF800000000000
%define KERNEL_BASE 0xFFFFFFFF80000000

%define PTE_ADDR 0x000FFFFFFFFFF000
%define PTE_PS   0x80
%define PTE_PCD  0x10
%define PTE_PWT  0x08

section .text
; rax = the leaf entry for DIRECT_BASE + rdi, 0 when the walk hits a hole.
; Only the shapes the boot tables use are followed: 4 KiB pages and 2 MiB frames.
demo_vmm_leaf:
    ; the indices come from the address the CPU sees, so the window base is added
    ; before the first shift
    mov r10, DIRECT_BASE
    add rdi, r10

    mov r10, DIRECT_BASE
    mov r8, [rel g_vmm + V_PML4]
    add r8, r10

    mov rcx, rdi
    shr rcx, 39
    and rcx, 511
    mov r9, [r8 + rcx * 8]
    test r9, 1
    jz .none
    mov rcx, PTE_ADDR
    and r9, rcx
    add r9, r10

    mov rcx, rdi
    shr rcx, 30
    and rcx, 511
    mov r9, [r9 + rcx * 8]
    test r9, 1
    jz .none
    test r9, PTE_PS
    jnz .huge
    mov rcx, PTE_ADDR
    and r9, rcx
    add r9, r10

    mov rcx, rdi
    shr rcx, 21
    and rcx, 511
    mov r9, [r9 + rcx * 8]
    test r9, 1
    jz .none
    test r9, PTE_PS
    jnz .huge
    mov rcx, PTE_ADDR
    and r9, rcx
    add r9, r10

    mov rcx, rdi
    shr rcx, 12
    and rcx, 511
    mov rax, [r9 + rcx * 8]
    test rax, 1
    jz .none
    ret

.huge:
    mov rax, r9
    ret
.none:
    xor eax, eax
    ret

demo_vmm_run:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8

    mov edi, 0x3F8
    call serial_init

    xor edi, edi
    call cpu_local_init
    call gdt_init
    xor edi, edi
    call tss_init
    call idt_init

    call vmm_init
    movsxd rax, eax
    mov [rel demo_vmm_report + 0], rax

    ; what the unit admitted to: the root it adopted, the device pages it settled,
    ; and what the processor says it has
    mov rax, [rel g_vmm + V_PML4]
    mov [rel demo_vmm_report + 8], rax
    mov eax, [rel g_vmm + V_UC]
    mov [rel demo_vmm_report + 16], rax
    mov eax, [rel g_vmm + V_CPU]
    mov [rel demo_vmm_report + 24], rax

    ; CR0.WP and the three CR4 bits, read from the registers rather than from the
    ; structure, so that "written" and "in effect" cannot be confused
    mov rax, cr0
    shr rax, 16
    and rax, 1
    mov [rel demo_vmm_report + 32], rax

    mov rax, cr4
    mov rcx, rax
    shr rcx, 20
    and rcx, 1
    mov [rel demo_vmm_report + 40], rcx

    mov rcx, rax
    shr rcx, 21
    and rcx, 1
    mov [rel demo_vmm_report + 48], rcx

    mov rcx, rax
    shr rcx, 11
    and rcx, 1
    mov [rel demo_vmm_report + 56], rcx

    ; each bit is on exactly when CPUID offered it, and off otherwise
    mov eax, [rel g_vmm + V_CPU]
    and eax, 1
    mov rcx, [rel demo_vmm_report + 40]
    cmp eax, ecx
    sete al
    movzx rax, al
    mov [rel demo_vmm_report + 64], rax

    mov eax, [rel g_vmm + V_CPU]
    shr eax, 1
    and eax, 1
    mov rcx, [rel demo_vmm_report + 48]
    cmp eax, ecx
    sete al
    movzx rax, al
    mov [rel demo_vmm_report + 72], rax

    mov eax, [rel g_vmm + V_CPU]
    shr eax, 2
    and eax, 1
    mov rcx, [rel demo_vmm_report + 56]
    cmp eax, ecx
    sete al
    movzx rax, al
    mov [rel demo_vmm_report + 80], rax

    ; the first frame of the direct map is physical frame zero: entry 256 of the top
    ; table, then the first pointer, then the first directory entry, huge or not
    mov r10, DIRECT_BASE
    mov r8, [rel g_vmm + V_PML4]
    add r8, r10
    mov r9, [r8 + 256 * 8]
    test r9, 1
    jz .no_direct
    mov rcx, PTE_ADDR
    and r9, rcx
    add r9, r10
    mov r9, [r9]
    test r9, 1
    jz .no_direct
    mov rcx, PTE_ADDR
    and r9, rcx
    add r9, r10
    mov r9, [r9]
    mov rax, r9
    mov rcx, PTE_ADDR
    and rax, rcx
    test r9, 1
    jz .no_direct
    test rax, rax
    jnz .no_direct
    mov qword [rel demo_vmm_report + 88], 1
    jmp .direct_done
.no_direct:
    mov qword [rel demo_vmm_report + 88], 0
.direct_done:

    ; the kernel window occupies the last slot of the top table
    mov r10, DIRECT_BASE
    mov r8, [rel g_vmm + V_PML4]
    add r8, r10
    mov r9, [r8 + 511 * 8]
    and r9, 1
    mov [rel demo_vmm_report + 96], r9

    ; the local APIC page through the direct map carries PCD and PWT, both of them
    mov rdi, 0xFEE00000
    call demo_vmm_leaf
    mov rbx, rax
    mov rcx, rax
    and rcx, PTE_PCD | PTE_PWT
    cmp rcx, PTE_PCD | PTE_PWT
    sete dl
    test rbx, rbx
    setne al
    and al, dl
    movzx rax, al
    mov [rel demo_vmm_report + 104], rax

    ; the same frame reached through the two windows: the byte at 1 MiB, which is in
    ; the image and mapped by both, must be the same one
    mov r8, DIRECT_BASE + 0x100000
    mov r9, KERNEL_BASE + 0x100000
    mov al, [r8]
    cmp al, [r9]
    sete al
    movzx rax, al
    mov [rel demo_vmm_report + 112], rax

    ; and the direct map is writable from the kernel: write and read back a byte in a
    ; frame the boot allocator left alone, then restore it
    mov r8, DIRECT_BASE + 0x700000
    mov r9b, [r8]
    mov byte [r8], 0xA5
    cmp byte [r8], 0xA5
    sete al
    movzx rax, al
    mov [r8], r9b
    mov [rel demo_vmm_report + 120], rax

    ; print
    lea rdi, [rel msg_status]
    call serial_write
    mov rdi, [rel demo_vmm_report + 0]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_pml4]
    call serial_write
    mov rdi, [rel demo_vmm_report + 8]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_uc]
    call serial_write
    mov rdi, [rel demo_vmm_report + 16]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_cpu]
    call serial_write
    mov rdi, [rel demo_vmm_report + 24]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_cr0_wp]
    call serial_write
    mov rdi, [rel demo_vmm_report + 32]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_cr4_smep]
    call serial_write
    mov rdi, [rel demo_vmm_report + 40]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_cr4_smap]
    call serial_write
    mov rdi, [rel demo_vmm_report + 48]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_cr4_umip]
    call serial_write
    mov rdi, [rel demo_vmm_report + 56]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_smep_ok]
    call serial_write
    mov rdi, [rel demo_vmm_report + 64]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_smap_ok]
    call serial_write
    mov rdi, [rel demo_vmm_report + 72]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_umip_ok]
    call serial_write
    mov rdi, [rel demo_vmm_report + 80]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_direct_zero]
    call serial_write
    mov rdi, [rel demo_vmm_report + 88]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_kernel_slot]
    call serial_write
    mov rdi, [rel demo_vmm_report + 96]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_lapic_uc]
    call serial_write
    mov rdi, [rel demo_vmm_report + 104]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_same_byte]
    call serial_write
    mov rdi, [rel demo_vmm_report + 112]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_direct_write]
    call serial_write
    mov rdi, [rel demo_vmm_report + 120]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    add rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

section .rodata
msg_status:      db "status ", 0
msg_pml4:        db "pml4 ", 0
msg_uc:          db "uc ", 0
msg_cpu:         db "cpu ", 0
msg_cr0_wp:      db "cr0_wp ", 0
msg_cr4_smep:    db "cr4_smep ", 0
msg_cr4_smap:    db "cr4_smap ", 0
msg_cr4_umip:    db "cr4_umip ", 0
msg_smep_ok:     db "smep_ok ", 0
msg_smap_ok:     db "smap_ok ", 0
msg_umip_ok:     db "umip_ok ", 0
msg_direct_zero: db "direct_zero ", 0
msg_kernel_slot: db "kernel_slot ", 0
msg_lapic_uc:    db "lapic_uc ", 0
msg_same_byte:   db "same_byte ", 0
msg_direct_write: db "direct_write ", 0
msg_nl:          db 0x0D, 0x0A, 0

section .data
align 8
demo_vmm_report: times 16 dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
