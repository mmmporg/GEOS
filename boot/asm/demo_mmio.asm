; F-051 demo. Maps device memory into the kernel's own tables with the two cache
; policies ET-06 names, reads every leaf and the pattern table back, and then asks for
; the requests that must be refused.
;
; A BAR is the one mapping whose cost of being wrong is invisible: it works, and then
; the registers are read from a cache line that never reaches the device. So the demo
; never trusts the request it made -- it walks to the leaf it built and compares the
; bits, and it reads MSR_PAT before and after the write combining call.

    global demo_mmio_run

    extern serial_init
    extern serial_write
    extern serial_write_hex
    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern idt_init
    extern pmm_init
    extern vmm_init
    extern vmm_map_mmio
    extern msr_read
    extern kernel_boot_info

    extern g_pmm
    extern g_vmm
    extern g_mmio_pages

%define P_FREE 16
%define MSR_PAT_NUM 0x277

%define PTE_ADDR 0x000FFFFFFFFFF000
%define DIRECT_BASE 0xFFFF800000000000

; a free top level slot: 256 is the direct map, 511 the image, and 288 is nobody's
%define MM_BASE 0xFFFF900000000000
%define MM_PML4_IDX 288
%define BAR_PHYS 0xFEE00000
%define FB_PHYS  0xE0000000

%define R_STATUS    0
%define R_UC        8
%define R_LEAF_UC  16
%define R_WC       24
%define R_LEAF_WC  32
%define R_PAT_PRE  40
%define R_PAT_POST 48
%define R_LEN0     56
%define R_MISV     64
%define R_MISP     72
%define R_USER     80
%define R_NONCANON 88
%define R_AGAIN    96
%define R_IMAGE   104
%define R_FRAMES  112
%define R_PAGES   120
%define R_LEAF_AFTER 128

section .text
demo_mmio_run:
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
    mov [rel demo_mmio_report + R_STATUS], rax

    ; the pattern table as the processor reset it, before anything is programmed
    mov edi, MSR_PAT_NUM
    call msr_read
    mov [rel demo_mmio_report + R_PAT_PRE], rax

    mov r15, [rel g_pmm + P_FREE]

    ; three uncached pages: a BAR of the kind the IOAPIC is one page of
    mov rdi, MM_BASE
    mov rsi, BAR_PHYS
    mov rdx, 3 * 4096
    xor ecx, ecx
    call vmm_map_mmio
    movsxd rax, eax
    mov [rel demo_mmio_report + R_UC], rax

    ; one write combining page: a framebuffer
    mov rdi, MM_BASE + 3 * 4096
    mov rsi, FB_PHYS
    mov rdx, 4096
    mov ecx, 1
    call vmm_map_mmio
    movsxd rax, eax
    mov [rel demo_mmio_report + R_WC], rax

    ; and the pattern table again, which must now name PA4 as write combining
    mov edi, MSR_PAT_NUM
    call msr_read
    mov [rel demo_mmio_report + R_PAT_POST], rax

    ; walk to the page table the calls built: pml4 slot 288, then the first pointer
    ; table and the first directory entry, both index zero for this base
    mov r10, DIRECT_BASE
    mov r9, PTE_ADDR
    mov rax, [rel g_vmm]
    add rax, r10
    mov rax, [rax + MM_PML4_IDX * 8]
    and rax, r9
    add rax, r10
    mov rax, [rax]
    and rax, r9
    add rax, r10
    mov rax, [rax]
    and rax, r9
    add rax, r10
    mov r12, rax                   ; the page table

    mov rbx, [r12 + 0 * 8]
    mov [rel demo_mmio_report + R_LEAF_UC], rbx
    mov rbx, [r12 + 3 * 8]
    mov [rel demo_mmio_report + R_LEAF_WC], rbx

    ; a zero length
    mov rdi, MM_BASE + 0x10000
    mov rsi, 0x60000000
    xor edx, edx
    xor ecx, ecx
    call vmm_map_mmio
    movsxd rax, eax
    mov [rel demo_mmio_report + R_LEN0], rax

    ; a virtual address one byte in
    mov rdi, MM_BASE + 0x10001
    mov rsi, 0x60000000
    mov edx, 4096
    xor ecx, ecx
    call vmm_map_mmio
    movsxd rax, eax
    mov [rel demo_mmio_report + R_MISV], rax

    ; a physical address one byte in
    mov rdi, MM_BASE + 0x10000
    mov rsi, 0x60000001
    mov edx, 4096
    xor ecx, ecx
    call vmm_map_mmio
    movsxd rax, eax
    mov [rel demo_mmio_report + R_MISP], rax

    ; a page in the half a process can name
    mov rdi, 0x1000
    mov rsi, 0x60000000
    mov edx, 4096
    xor ecx, ecx
    call vmm_map_mmio
    movsxd rax, eax
    mov [rel demo_mmio_report + R_USER], rax

    ; high bits that are not a copy of bit 47
    mov rdi, 0x0000800000000000
    mov rsi, 0x60000000
    mov edx, 4096
    xor ecx, ecx
    call vmm_map_mmio
    movsxd rax, eax
    mov [rel demo_mmio_report + R_NONCANON], rax

    ; the first BAR page again: a mapping already there is not re-attributed
    mov rdi, MM_BASE
    mov rsi, BAR_PHYS
    mov edx, 4096
    xor ecx, ecx
    call vmm_map_mmio
    movsxd rax, eax
    mov [rel demo_mmio_report + R_AGAIN], rax

    ; the image itself, which is present and therefore refused by the same rule
    mov rdi, 0xFFFFFFFF80000000
    mov rsi, 0x60000000
    mov edx, 4096
    xor ecx, ecx
    call vmm_map_mmio
    movsxd rax, eax
    mov [rel demo_mmio_report + R_IMAGE], rax

    ; three tables for a slot nobody had touched: a pointer table, a directory and a
    ; page table, however many pages the range holds
    mov rax, r15
    sub rax, [rel g_pmm + P_FREE]
    mov [rel demo_mmio_report + R_FRAMES], rax

    mov eax, [rel g_mmio_pages]
    mov [rel demo_mmio_report + R_PAGES], rax

    ; the leaves must still be the ones the two successful calls wrote
    mov rbx, [r12 + 0 * 8]
    mov [rel demo_mmio_report + R_LEAF_AFTER], rbx

.print:
    lea rdi, [rel msg_status]
    call serial_write
    mov rdi, [rel demo_mmio_report + R_STATUS]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_uc]
    call serial_write
    mov rdi, [rel demo_mmio_report + R_UC]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_leaf_uc]
    call serial_write
    mov rdi, [rel demo_mmio_report + R_LEAF_UC]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_wc]
    call serial_write
    mov rdi, [rel demo_mmio_report + R_WC]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_leaf_wc]
    call serial_write
    mov rdi, [rel demo_mmio_report + R_LEAF_WC]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_pat_pre]
    call serial_write
    mov rdi, [rel demo_mmio_report + R_PAT_PRE]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_pat_post]
    call serial_write
    mov rdi, [rel demo_mmio_report + R_PAT_POST]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_len0]
    call serial_write
    mov rdi, [rel demo_mmio_report + R_LEN0]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_misv]
    call serial_write
    mov rdi, [rel demo_mmio_report + R_MISV]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_misp]
    call serial_write
    mov rdi, [rel demo_mmio_report + R_MISP]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_user]
    call serial_write
    mov rdi, [rel demo_mmio_report + R_USER]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_noncanon]
    call serial_write
    mov rdi, [rel demo_mmio_report + R_NONCANON]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_again]
    call serial_write
    mov rdi, [rel demo_mmio_report + R_AGAIN]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_image]
    call serial_write
    mov rdi, [rel demo_mmio_report + R_IMAGE]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_frames]
    call serial_write
    mov rdi, [rel demo_mmio_report + R_FRAMES]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_pages]
    call serial_write
    mov rdi, [rel demo_mmio_report + R_PAGES]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_clean]
    call serial_write
    mov rdi, [rel demo_mmio_report + R_LEAF_AFTER]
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
msg_status:   db "status ", 0
msg_uc:       db "uc ", 0
msg_leaf_uc:  db "leaf_uc ", 0
msg_wc:       db "wc ", 0
msg_leaf_wc:  db "leaf_wc ", 0
msg_pat_pre:  db "pat_before ", 0
msg_pat_post: db "pat_after ", 0
msg_len0:     db "len_zero ", 0
msg_misv:     db "misaligned_v ", 0
msg_misp:     db "misaligned_p ", 0
msg_user:     db "user_half ", 0
msg_noncanon: db "noncanon ", 0
msg_again:    db "again ", 0
msg_image:    db "image ", 0
msg_frames:   db "frames ", 0
msg_pages:    db "mmio_pages ", 0
msg_clean:    db "leaf_after ", 0
msg_nl:       db 0x0D, 0x0A, 0

section .data
align 8
demo_mmio_report: times 24 dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
