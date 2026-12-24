; F-054 demo. Loads address spaces into CR3 and checks what the switch leaves behind.
;
; A switch is invisible when it works and catastrophic when it does not, so the demo
; asks the processor rather than the bookkeeping: the CR3 it reads back holds the root
; of the space and, where the CPU has tags, that space's tag; a page that exists in the
; new space and nowhere else is readable only after the switch; and a page remapped
; while the space was away is read through its new frame, which is the one thing a
; stale translation would get wrong.

    global demo_vspace_run

    extern serial_init
    extern serial_write
    extern serial_write_hex
    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern idt_init
    extern pmm_init
    extern vmm_init
    extern vmm_new_space
    extern vmm_destroy_space
    extern vmm_map
    extern vmm_unmap
    extern vmm_switch
    extern pmm_alloc_frame
    extern read_cr3
    extern kernel_boot_info

    extern g_pmm
    extern g_vmm
    extern g_kernel_space
    extern g_vma_live

%define A_ROOT 0
%define A_ASID 8

%define VMM_CPU_PCID 0x10
%define OFF_CPU_FEATURES 12
%define SLOT_DIRECT 256
%define SLOT_KERNEL 511

%define PTE_ADDR    0x000FFFFFFFFFF000
%define DIRECT_BASE 0xFFFF800000000000
%define CR3_TAG     0x0FFF

; the page the space owns, and the two markers its frames carry
%define PROBE_VIRT 0x40000
%define MARK_ONE   0x5a5a5a5a5a5a5a5a
%define MARK_TWO   0xcafebabecafebabe

%define R_STATUS   0
%define R_PCID     8
%define R_PCIDE    16
%define R_PGE      24
%define R_ASID     32
%define R_TAG      40
%define R_ROOT_OK  48
%define R_TAG_OK   56
%define R_PROBE    64
%define R_SHARED   72
%define R_KBACK    80
%define R_M1       88
%define R_U1       96
%define R_M2       104
%define R_STALE    112
%define R_CLEAN    120

section .text
demo_vspace_run:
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

    mov rdi, [rel kernel_boot_info]
    call pmm_init

    call vmm_init
    movsxd rax, eax
    mov [rel demo_vspace_report + R_STATUS], rax

    ; the root the boot path left in CR3, to compare every return against
    call read_cr3
    mov rcx, PTE_ADDR
    and rax, rcx
    mov [rel demo_vspace_kroot], rax

    ; two frames with a marker each, written through the direct map: the space maps the
    ; first one, and later the second one at the same virtual address
    call pmm_alloc_frame
    mov r13, rax
    call pmm_alloc_frame
    mov r14, rax

    mov rcx, DIRECT_BASE
    mov rdx, MARK_ONE
    mov [rcx + r13], rdx
    mov rdx, MARK_TWO
    mov [rcx + r14], rdx

    call vmm_new_space
    mov r12, rax

    mov rdi, r12
    mov esi, PROBE_VIRT
    mov rdx, r13
    mov ecx, 3                        ; VMM_READ | VMM_WRITE, supervisor
    call vmm_map
    movsxd rax, eax
    mov [rel demo_vspace_report + R_M1], rax

    ; ---- load the space
    mov rdi, r12
    call vmm_switch

    ; what the processor was told, and what it can do at all
    mov eax, [rel g_vmm + OFF_CPU_FEATURES]
    and eax, VMM_CPU_PCID
    mov [rel demo_vspace_report + R_PCID], rax

    mov rax, cr4
    mov rcx, rax
    shr rcx, 17
    and ecx, 1
    mov [rel demo_vspace_report + R_PCIDE], rcx
    shr rax, 7
    and eax, 1
    mov [rel demo_vspace_report + R_PGE], rax

    movzx eax, word [r12 + A_ASID]
    mov [rel demo_vspace_report + R_ASID], rax

    call read_cr3
    mov r15, rax

    mov rcx, rax
    and rcx, CR3_TAG
    mov [rel demo_vspace_report + R_TAG], rcx

    mov rdx, PTE_ADDR
    and rax, rdx
    cmp rax, [r12 + A_ROOT]
    sete al
    movzx eax, al
    mov [rel demo_vspace_report + R_ROOT_OK], rax

    ; the tag is the space's own number where the processor has PCIDs, and zero where it
    ; does not, because bits 11:0 of CR3 are reserved without PCIDE
    mov rax, [rel demo_vspace_report + R_PCID]
    test rax, rax
    jz .tag_untagged
    mov rax, [rel demo_vspace_report + R_TAG]
    cmp rax, [rel demo_vspace_report + R_ASID]
    jmp .tag_decide
.tag_untagged:
    mov rax, [rel demo_vspace_report + R_TAG]
    test rax, rax
.tag_decide:
    sete al
    movzx eax, al
    mov [rel demo_vspace_report + R_TAG_OK], rax

    ; the two slots every space inherits: the same tables as the kernel's, or the switch
    ; would have moved the kernel out from under itself
    mov rcx, DIRECT_BASE
    mov rax, [rel demo_vspace_kroot]
    add rax, rcx
    mov rdx, [r12 + A_ROOT]
    add rdx, rcx
    mov r8, [rax + SLOT_DIRECT * 8]
    cmp r8, [rdx + SLOT_DIRECT * 8]
    jne .not_shared
    mov r8, [rax + SLOT_KERNEL * 8]
    cmp r8, [rdx + SLOT_KERNEL * 8]
    jne .not_shared
    mov qword [rel demo_vspace_report + R_SHARED], 1
    jmp .shared_done
.not_shared:
    mov qword [rel demo_vspace_report + R_SHARED], 0
.shared_done:

    ; the page the space maps and the kernel does not: readable only now
    mov rax, [abs PROBE_VIRT]
    mov [rel demo_vspace_report + R_PROBE], rax

    ; ---- back to the kernel
    mov rdi, [rel g_kernel_space]
    call vmm_switch

    call read_cr3
    mov rcx, PTE_ADDR
    and rax, rcx
    cmp rax, [rel demo_vspace_kroot]
    sete al
    movzx eax, al
    mov [rel demo_vspace_report + R_KBACK], rax

    ; ---- change the space while it is not the one loaded, then come back
    mov rdi, r12
    mov esi, PROBE_VIRT
    mov edx, 1
    call vmm_unmap
    movsxd rax, eax
    mov [rel demo_vspace_report + R_U1], rax

    mov rdi, r12
    mov esi, PROBE_VIRT
    mov rdx, r14
    mov ecx, 3
    call vmm_map
    movsxd rax, eax
    mov [rel demo_vspace_report + R_M2], rax

    mov rdi, r12
    call vmm_switch

    ; the second marker, not the first: a translation kept from before the switch would
    ; still name the frame that is no longer mapped here
    mov rax, [abs PROBE_VIRT]
    mov [rel demo_vspace_report + R_STALE], rax

    ; ---- and the space goes away, leaving the kernel where the boot path left it
    mov rdi, [rel g_kernel_space]
    call vmm_switch

    mov rdi, r12
    call vmm_destroy_space

    call read_cr3
    mov r15, rax
    mov rcx, PTE_ADDR
    mov rax, r15
    and rax, rcx
    cmp rax, [rel demo_vspace_kroot]
    sete al
    movzx eax, al
    mov rcx, r15
    and rcx, CR3_TAG
    test rcx, rcx
    jz .tag_zero
    xor eax, eax
.tag_zero:
    mov rcx, [rel g_vma_live]
    test rcx, rcx
    jz .clean_done
    xor eax, eax
.clean_done:
    mov [rel demo_vspace_report + R_CLEAN], rax

    ; ---- the report, one line per number
    lea rbx, [rel print_pairs]
    mov r13d, print_count
    lea r14, [rel demo_vspace_report]
.print:
    mov rdi, [rbx]
    call serial_write
    mov rax, [rbx + 8]
    mov rdi, [r14 + rax]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write
    add rbx, 16
    dec r13d
    jnz .print

    add rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

section .rodata
msg_status: db "status ", 0
msg_pcid:   db "pcid ", 0
msg_pcide:  db "pcide ", 0
msg_pge:    db "pge ", 0
msg_asid:   db "asid ", 0
msg_tag:    db "tag ", 0
msg_rootok: db "root_ok ", 0
msg_tagok:  db "tag_ok ", 0
msg_probe:  db "probe ", 0
msg_shared: db "shared ", 0
msg_kback:  db "kback ", 0
msg_m1:     db "m1 ", 0
msg_u1:     db "u1 ", 0
msg_m2:     db "m2 ", 0
msg_stale:  db "stale ", 0
msg_clean:  db "clean ", 0
msg_nl:     db 0x0D, 0x0A, 0

align 8
print_pairs:
    dq msg_status, R_STATUS
    dq msg_pcid,   R_PCID
    dq msg_pcide,  R_PCIDE
    dq msg_pge,    R_PGE
    dq msg_asid,   R_ASID
    dq msg_tag,    R_TAG
    dq msg_rootok, R_ROOT_OK
    dq msg_tagok,  R_TAG_OK
    dq msg_probe,  R_PROBE
    dq msg_shared, R_SHARED
    dq msg_kback,  R_KBACK
    dq msg_m1,     R_M1
    dq msg_u1,     R_U1
    dq msg_m2,     R_M2
    dq msg_stale,  R_STALE
    dq msg_clean,  R_CLEAN
print_count equ ($ - print_pairs) / 16

section .data
align 8
demo_vspace_kroot: dq 0
demo_vspace_report: times 16 dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
