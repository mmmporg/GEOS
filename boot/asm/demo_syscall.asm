; GEOS syscall demo, test scaffolding only, never part of a real image.
; F-010 cannot be exercised from a real user program yet: there is no user address
; space (F-045) and no IDT (F-025). This harness therefore builds the smallest
; environment in which the gate is real: one user accessible page, one user stack,
; the MSRs of F-082 and a cpu_local block, then it drops to CPL 3 and lets the user
; stub issue SYSCALL. Everything the harness does lives here and is compiled only
; when SYSCALL_DEMO is defined.

%ifdef SYSCALL_DEMO

%include "boot/asm/gdt_selectors.inc"
%include "boot/asm/mem.inc"
%include "boot/asm/cpu_offsets.inc"

USER_PAGE_ADDR  equ 0x10000000          ; 256 MiB, free RAM, identity mapped
USER_STACK_TOP  equ 0x10080000          ; same 2 MiB page as the code
USER_MAGIC_ADDR equ 0x10000F00
USER_MAGIC      equ 0x600DCAFE
PAGE_USER       equ 1 << 2

global demo_syscall_run

extern boot_pml4
extern boot_pdpt_identity
extern boot_pd_identity
extern demo_user_stub_start
extern demo_user_stub_len
extern enter_ring3_iretq
extern syscall_entry_asm

; value in a 64-bit register, MSR number as the first argument
%macro WRMSR64 2
    mov rax, %2
    mov rdx, rax
    shr rdx, 32
    mov ecx, %1
    wrmsr
%endmacro

section .bss
align 64
global demo_cpu_local
demo_cpu_local:
    resb 64

align 16
demo_kernel_stack:
    resb 4096
demo_kernel_stack_top:

section .text
bits 64
demo_syscall_run:
    sub rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    ; r15 keeps the kernel window base across every macro below
    mov r15, KERNEL_VIRT_BASE

    ; U/S must be set on the whole path, PML4 then PDPT then PDE, otherwise the
    ; CPU stops at the first level that denies it. Only one 2 MiB page is opened,
    ; the 128th of the identity window.
    or dword [boot_pml4], PAGE_USER
    or dword [boot_pdpt_identity], PAGE_USER
    or dword [boot_pd_identity + (USER_PAGE_ADDR >> 21) * 8], PAGE_USER
    mov rax, USER_PAGE_ADDR
    invlpg [rax]

    ; single CPU, so a single cpu_local. It lives in .bss of this file and the
    ; syscall gate reaches it through GS only
    mov rax, demo_cpu_local
    add rax, r15
    mov rdx, demo_kernel_stack_top
    add rdx, r15
    mov [rax + CPU_KERNEL_RSP], rdx
    mov [rax + CPU_SELF], rax

    ; GS bases are set for the double swap of the round trip: enter_ring3_iretq
    ; swaps once, which must leave the user base at 0 and cpu_local in
    ; KERNEL_GS_BASE, then syscall_entry_asm swaps back to cpu_local on GS. So the
    ; values here are the mirror of what a steady state kernel would carry.
    WRMSR64 0xC0000101, rax

    xor eax, eax
    WRMSR64 0xC0000102, rax

    ; STAR bits 47:32 are the syscall CS/SS (0x08 / 0x10), bits 63:48 the one
    ; sysret adds 16 and 8 to (0x10 gives CS 0x23 and SS 0x1B at RPL 3)
    mov rax, (0x10 << 48) | (0x08 << 32)
    WRMSR64 0xC0000081, rax

    mov rax, syscall_entry_asm
    add rax, r15
    WRMSR64 0xC0000082, rax

    ; IF and DF are cleared on entry: the gate must not run with the user flags
    mov eax, 0x600
    WRMSR64 0xC0000084, rax

    ; EFER.SCE, without it SYSCALL and SYSRET are both undefined instructions
    mov ecx, 0xC0000080
    rdmsr
    or eax, 1
    wrmsr

    ; the CPL 3 stub is copied into the page that was just opened
    mov rsi, demo_user_stub_start
    add rsi, r15
    mov rdi, USER_PAGE_ADDR
    mov rcx, demo_user_stub_len
    cld
    rep movsb

    ; and the machine leaves the kernel; nothing below this line ever runs
    mov rdi, USER_PAGE_ADDR
    mov rsi, USER_STACK_TOP
    call enter_ring3_iretq
    hlt

%endif

section .note.GNU-stack noalloc noexec nowrite progbits