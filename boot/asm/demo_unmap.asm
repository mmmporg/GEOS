; F-053 demo. Unmaps runs of pages and checks what is left behind.
;
; Unmapping is the other half of a range mapping and the easier one to get wrong
; quietly: an entry cleared but a region still claiming the address, a region cut in
; the middle that lost its right half, a table freed under a page still in use. So the
; demo cuts a run from the middle, from the head and from the tail, reading the region
; list back after each cut, and only then takes the last page.

    global demo_unmap_run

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
    extern vmm_map_range
    extern vmm_unmap
    extern entry_to_flags
    extern kernel_boot_info

    extern g_pmm
    extern g_vma_live

%define P_FREE 16
%define A_ROOT 0
%define A_VMA  16
%define V_START 0
%define V_END   8
%define V_NEXT  24

%define MR_VIRT  0
%define MR_PHYS  8
%define MR_PAGES 16
%define MR_FLAGS 20

%define FL_READ  1
%define FL_WRITE 2

%define PTE_ADDR 0x000FFFFFFFFFF000
%define DIRECT_BASE 0xFFFF800000000000

%define R_STATUS    0
%define R_FL        8
%define R_FL0       16
%define R_MID       24
%define R_N1        32
%define R_LM0       40
%define R_LM1       48
%define R_R1S       56
%define R_R1E       64
%define R_R2S       72
%define R_R2E       80
%define R_HEAD      88
%define R_N2        96
%define R_H1S       104
%define R_TAIL      112
%define R_N3        120
%define R_T1S       128
%define R_T1E       136
%define R_LAST      144
%define R_N4        152
%define R_ZERO      160
%define R_FAULT     168
%define R_OWN       176
%define R_UNALIGNED 184
%define R_FRAMES    192
%define R_NET       200
%define R_VMA       208
%define R_CLEAN     216

section .text

; rdi = virtual address, r12 = the space. Returns the leaf entry of that address, or
; zero when the walk meets an entry that is not present.
demo_unmap_leaf:
    mov r9, PTE_ADDR
    mov r10, DIRECT_BASE
    mov rax, [r12 + A_ROOT]
    add rax, r10
    mov rax, [rax]
    test rax, 1
    jz .absent
    and rax, r9
    add rax, r10
    mov rcx, rdi
    shr rcx, 30
    and ecx, 0x1FF
    mov rax, [rax + rcx * 8]
    and rax, r9
    add rax, r10
    mov rcx, rdi
    shr rcx, 21
    and ecx, 0x1FF
    mov rax, [rax + rcx * 8]
    test rax, 0x80
    jnz .done
    and rax, r9
    add rax, r10
    mov rcx, rdi
    shr rcx, 12
    and ecx, 0x1FF
    mov rax, [rax + rcx * 8]
.done:
    ret
.absent:
    xor eax, eax
    ret

; r12 = the space; returns the node count in rax and the last node in r13
demo_unmap_count:
    mov rcx, [r12 + A_VMA]
    xor r8d, r8d
    xor r13d, r13d
.loop:
    test rcx, rcx
    jz .done
    inc r8d
    mov r13, rcx
    mov rcx, [rcx + V_NEXT]
    jmp .loop
.done:
    mov rax, r8
    ret

demo_unmap_run:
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
    mov [rel demo_unmap_report + R_STATUS], rax

    mov r15, [rel g_pmm + P_FREE]

    call vmm_new_space
    mov r12, rax
    test rax, rax
    jz .no_space

    ; ---- eight pages in one run, one region
    mov qword [rel demo_mr + MR_VIRT], 0x10000
    mov qword [rel demo_mr + MR_PHYS], 0x200000
    mov dword [rel demo_mr + MR_PAGES], 8
    mov dword [rel demo_mr + MR_FLAGS], FL_READ | FL_WRITE
    mov rdi, r12
    lea rsi, [rel demo_mr]
    call vmm_map_range

    ; the inverse translator, on a leaf and on nothing
    mov rdi, 0x10000
    call demo_unmap_leaf
    mov rdi, rax
    call entry_to_flags
    mov [rel demo_unmap_report + R_FL], rax

    xor edi, edi
    call entry_to_flags
    mov [rel demo_unmap_report + R_FL0], rax

    ; ---- two pages out of the middle: the region has to become two
    mov rdi, r12
    mov esi, 0x12000
    mov edx, 2
    call vmm_unmap
    movsxd rax, eax
    mov [rel demo_unmap_report + R_MID], rax

    call demo_unmap_count
    mov [rel demo_unmap_report + R_N1], rax
    test r13, r13
    jz .head
    mov rax, [r13 + V_START]
    mov [rel demo_unmap_report + R_R2S], rax
    mov rax, [r13 + V_END]
    mov [rel demo_unmap_report + R_R2E], rax

    mov rdi, 0x12000
    call demo_unmap_leaf
    mov [rel demo_unmap_report + R_LM0], rax
    mov rdi, 0x14000
    call demo_unmap_leaf
    mov [rel demo_unmap_report + R_LM1], rax

    ; the first node of the list, which is the left half
    mov rax, [r12 + A_VMA]
    test rax, rax
    jz .head
    mov rbx, [rax + V_START]
    mov [rel demo_unmap_report + R_R1S], rbx
    mov rbx, [rax + V_END]
    mov [rel demo_unmap_report + R_R1E], rbx

.head:
    ; ---- one page off the head
    mov rdi, r12
    mov esi, 0x10000
    mov edx, 1
    call vmm_unmap
    movsxd rax, eax
    mov [rel demo_unmap_report + R_HEAD], rax

    call demo_unmap_count
    mov [rel demo_unmap_report + R_N2], rax
    ; the first node, which is the one the head cut had to shorten
    mov rax, [r12 + A_VMA]
    test rax, rax
    jz .tail
    mov rax, [rax + V_START]
    mov [rel demo_unmap_report + R_H1S], rax

.tail:
    ; ---- four pages off the tail, which is the whole second region
    mov rdi, r12
    mov esi, 0x14000
    mov edx, 4
    call vmm_unmap
    movsxd rax, eax
    mov [rel demo_unmap_report + R_TAIL], rax

    call demo_unmap_count
    mov [rel demo_unmap_report + R_N3], rax
    test r13, r13
    jz .last
    mov rax, [r13 + V_START]
    mov [rel demo_unmap_report + R_T1S], rax
    mov rax, [r13 + V_END]
    mov [rel demo_unmap_report + R_T1E], rax

.last:
    ; ---- and the one page that is left
    mov rdi, r12
    mov esi, 0x11000
    mov edx, 1
    call vmm_unmap
    movsxd rax, eax
    mov [rel demo_unmap_report + R_LAST], rax

    call demo_unmap_count
    mov [rel demo_unmap_report + R_N4], rax

    ; ---- the refusals
    mov rdi, r12
    mov esi, 0x11000
    xor edx, edx
    call vmm_unmap
    movsxd rax, eax
    mov [rel demo_unmap_report + R_ZERO], rax

    ; a page this space never mapped
    mov rdi, r12
    mov esi, 0x50000
    mov edx, 1
    call vmm_unmap
    movsxd rax, eax
    mov [rel demo_unmap_report + R_FAULT], rax

    ; the kernel's own space
    xor edi, edi
    mov esi, 0x10000
    mov edx, 1
    call vmm_unmap
    movsxd rax, eax
    mov [rel demo_unmap_report + R_OWN], rax

    ; a base off the page boundary
    mov rdi, r12
    mov esi, 0x10001
    mov edx, 1
    call vmm_unmap
    movsxd rax, eax
    mov [rel demo_unmap_report + R_UNALIGNED], rax

    ; ---- the frames: the tables the mapping built are still held by the space, which
    ; is the point of not freeing them here
    mov rax, r15
    sub rax, [rel g_pmm + P_FREE]
    mov [rel demo_unmap_report + R_FRAMES], rax

    mov rdi, r12
    call vmm_destroy_space

    mov rax, [rel g_pmm + P_FREE]
    sub rax, r15
    mov [rel demo_unmap_report + R_NET], rax

    mov eax, [rel g_vma_live]
    mov [rel demo_unmap_report + R_VMA], rax

    xor r8d, r8d
    test eax, eax
    jnz .clean_done
    mov r8d, 1
.clean_done:
    mov [rel demo_unmap_report + R_CLEAN], r8
    jmp .print

.no_space:
    mov qword [rel demo_unmap_report + R_MID], 0

.print:
    lea rdi, [rel msg_status]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_STATUS]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_fl]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_FL]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_fl0]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_FL0]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_mid]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_MID]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_n1]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_N1]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_r1]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_R1S]
    call serial_write_hex
    lea rdi, [rel msg_space]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_R1E]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_r2]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_R2S]
    call serial_write_hex
    lea rdi, [rel msg_space]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_R2E]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_lm0]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_LM0]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_lm1]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_LM1]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_head]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_HEAD]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_n2]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_N2]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_h1s]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_H1S]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_tail]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_TAIL]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_n3]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_N3]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_t1]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_T1S]
    call serial_write_hex
    lea rdi, [rel msg_space]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_T1E]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_last]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_LAST]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_n4]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_N4]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_zero]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_ZERO]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_fault]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_FAULT]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_own]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_OWN]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_unaligned]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_UNALIGNED]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_frames]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_FRAMES]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_net]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_NET]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_vma]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_VMA]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_clean]
    call serial_write
    mov rdi, [rel demo_unmap_report + R_CLEAN]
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
msg_status:    db "status ", 0
msg_fl:        db "flags ", 0
msg_fl0:       db "flags_absent ", 0
msg_mid:       db "mid ", 0
msg_n1:        db "nodes1 ", 0
msg_r1:        db "r1 ", 0
msg_r2:        db "r2 ", 0
msg_lm0:       db "leaf_mid ", 0
msg_lm1:       db "leaf_after ", 0
msg_head:      db "head ", 0
msg_n2:        db "nodes2 ", 0
msg_h1s:       db "h1_start ", 0
msg_tail:      db "tail ", 0
msg_n3:        db "nodes3 ", 0
msg_t1:        db "t1 ", 0
msg_last:      db "last ", 0
msg_n4:        db "nodes4 ", 0
msg_zero:      db "zero ", 0
msg_fault:     db "fault ", 0
msg_own:       db "own ", 0
msg_unaligned: db "unaligned ", 0
msg_frames:    db "frames ", 0
msg_net:       db "net ", 0
msg_vma:       db "vma_live ", 0
msg_clean:     db "clean ", 0
msg_space:     db " ", 0
msg_nl:        db 0x0D, 0x0A, 0

section .data
align 8
demo_mr: times 4 dq 0
demo_unmap_report: times 32 dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
