; F-052 demo. Maps runs of pages, then asks for the refusals.
;
; A range mapping is where a loop bug stops being visible: the first page is always
; right, and the mistake is the last one -- one page too many, or a huge leaf that
; covered the tail as well. So the demo reads back the leaf that must exist, the leaf
; just past the run that must not, and the region list the run left behind.

    global demo_maprange_run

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
%define FL_HUGE  128

%define PTE_ADDR 0x000FFFFFFFFFF000
%define DIRECT_BASE 0xFFFF800000000000

%define R_STATUS    0
%define R_ZERO      8
%define R_NULL      16
%define R_SMALL     24
%define R_LEAF0     32
%define R_LEAF1     40
%define R_LEAF2     48
%define R_LEAF3     56
%define R_REG1      64
%define R_HUGE      72
%define R_LEAFH     80
%define R_MIXED     88
%define R_LEAFM0    96
%define R_LEAFM1    104
%define R_LEAFM2    112
%define R_LEAFM3    120
%define R_REG2      128
%define R_LASTS     136
%define R_LASTE     144
%define R_UNALIGNED 152
%define R_KERNEL    160
%define R_FRAMES    168
%define R_MAPFRAMES 176
%define R_NET       184
%define R_VMA       192
%define R_CLEAN     200

section .text

; rdi = virtual address, r12 = the space. Returns the leaf entry of that address, or
; zero when the walk meets an entry that is not present. r9, r10, rcx and rax are dead
; after it, which is why the caller keeps everything it needs in r12..r15.
demo_maprange_leaf:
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
    test rax, 0x80              ; a huge leaf ends the walk here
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

demo_maprange_run:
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
    mov [rel demo_maprange_report + R_STATUS], rax

    mov r15, [rel g_pmm + P_FREE]

    call vmm_new_space
    mov r12, rax
    mov r14, [rel g_pmm + P_FREE]
    test rax, rax
    jz .no_space

    ; ---- three 4 KiB pages, no hint: the run must stop exactly at three
    mov qword [rel demo_mr + MR_VIRT], 0x10000
    mov qword [rel demo_mr + MR_PHYS], 0x200000
    mov dword [rel demo_mr + MR_PAGES], 3
    mov dword [rel demo_mr + MR_FLAGS], FL_READ | FL_WRITE
    mov rdi, r12
    lea rsi, [rel demo_mr]
    call vmm_map_range
    movsxd rax, eax
    mov [rel demo_maprange_report + R_SMALL], rax

    mov rdi, 0x10000
    call demo_maprange_leaf
    mov [rel demo_maprange_report + R_LEAF0], rax
    mov rdi, 0x11000
    call demo_maprange_leaf
    mov [rel demo_maprange_report + R_LEAF1], rax
    mov rdi, 0x12000
    call demo_maprange_leaf
    mov [rel demo_maprange_report + R_LEAF2], rax
    mov rdi, 0x13000
    call demo_maprange_leaf
    mov [rel demo_maprange_report + R_LEAF3], rax

    mov rcx, [r12 + A_VMA]
    xor r8d, r8d
.reg1:
    test rcx, rcx
    jz .reg1_done
    inc r8d
    mov rcx, [rcx + V_NEXT]
    jmp .reg1
.reg1_done:
    mov [rel demo_maprange_report + R_REG1], r8

    ; ---- 512 pages with the hint, both sides on a 2 MiB boundary: one leaf
    mov qword [rel demo_mr + MR_VIRT], 0x200000
    mov qword [rel demo_mr + MR_PHYS], 0x400000
    mov dword [rel demo_mr + MR_PAGES], 512
    mov dword [rel demo_mr + MR_FLAGS], FL_READ | FL_WRITE | FL_HUGE
    mov rdi, r12
    lea rsi, [rel demo_mr]
    call vmm_map_range
    movsxd rax, eax
    mov [rel demo_maprange_report + R_HUGE], rax

    mov rdi, 0x200000
    call demo_maprange_leaf
    mov [rel demo_maprange_report + R_LEAFH], rax

    ; ---- 514 pages: 512 of them a leaf, the last two a page table
    mov qword [rel demo_mr + MR_VIRT], 0x400000
    mov qword [rel demo_mr + MR_PHYS], 0x600000
    mov dword [rel demo_mr + MR_PAGES], 514
    mov dword [rel demo_mr + MR_FLAGS], FL_READ | FL_WRITE | FL_HUGE
    mov rdi, r12
    lea rsi, [rel demo_mr]
    call vmm_map_range
    movsxd rax, eax
    mov [rel demo_maprange_report + R_MIXED], rax

    mov rdi, 0x400000
    call demo_maprange_leaf
    mov [rel demo_maprange_report + R_LEAFM0], rax
    mov rdi, 0x600000
    call demo_maprange_leaf
    mov [rel demo_maprange_report + R_LEAFM1], rax
    mov rdi, 0x601000
    call demo_maprange_leaf
    mov [rel demo_maprange_report + R_LEAFM2], rax
    mov rdi, 0x602000
    call demo_maprange_leaf
    mov [rel demo_maprange_report + R_LEAFM3], rax

    ; the regions the two runs left: the small one, and the 0x200000 one the second run
    ; continued, the tail included because the rights are the same
    mov rcx, [r12 + A_VMA]
    xor r8d, r8d
    xor r13d, r13d                 ; the last node of the list
.reg2:
    test rcx, rcx
    jz .reg2_done
    inc r8d
    mov r13, rcx
    mov rcx, [rcx + V_NEXT]
    jmp .reg2
.reg2_done:
    mov [rel demo_maprange_report + R_REG2], r8
    test r13, r13
    jz .refusals
    mov rax, [r13 + V_START]
    mov [rel demo_maprange_report + R_LASTS], rax
    mov rax, [r13 + V_END]
    mov [rel demo_maprange_report + R_LASTE], rax

.refusals:
    ; ---- zero pages
    mov qword [rel demo_mr + MR_VIRT], 0x30000
    mov qword [rel demo_mr + MR_PHYS], 0x300000
    mov dword [rel demo_mr + MR_PAGES], 0
    mov dword [rel demo_mr + MR_FLAGS], FL_READ
    mov rdi, r12
    lea rsi, [rel demo_mr]
    call vmm_map_range
    movsxd rax, eax
    mov [rel demo_maprange_report + R_ZERO], rax

    ; ---- no request at all
    mov rdi, r12
    xor esi, esi
    call vmm_map_range
    movsxd rax, eax
    mov [rel demo_maprange_report + R_NULL], rax

    ; ---- a base off the page boundary: the run fails on its first page
    mov qword [rel demo_mr + MR_VIRT], 0x30001
    mov qword [rel demo_mr + MR_PHYS], 0x300000
    mov dword [rel demo_mr + MR_PAGES], 2
    mov dword [rel demo_mr + MR_FLAGS], FL_READ
    mov rdi, r12
    lea rsi, [rel demo_mr]
    call vmm_map_range
    movsxd rax, eax
    mov [rel demo_maprange_report + R_UNALIGNED], rax

    ; ---- the kernel's own space
    mov qword [rel demo_mr + MR_VIRT], 0x30000
    mov qword [rel demo_mr + MR_PHYS], 0x300000
    mov dword [rel demo_mr + MR_PAGES], 1
    mov dword [rel demo_mr + MR_FLAGS], FL_READ
    xor edi, edi
    lea rsi, [rel demo_mr]
    call vmm_map_range
    movsxd rax, eax
    mov [rel demo_maprange_report + R_KERNEL], rax

    ; ---- frames: the space itself, then the tables the three runs needed
    mov rax, r15
    sub rax, [rel g_pmm + P_FREE]
    mov [rel demo_maprange_report + R_FRAMES], rax

    mov rax, r14
    sub rax, [rel g_pmm + P_FREE]
    mov [rel demo_maprange_report + R_MAPFRAMES], rax

    mov rdi, r12
    call vmm_destroy_space

    mov rax, [rel g_pmm + P_FREE]
    sub rax, r15
    mov [rel demo_maprange_report + R_NET], rax

    mov eax, [rel g_vma_live]
    mov [rel demo_maprange_report + R_VMA], rax

    xor r8d, r8d
    test eax, eax
    jnz .clean_done
    mov r8d, 1
.clean_done:
    mov [rel demo_maprange_report + R_CLEAN], r8
    jmp .print

.no_space:
    mov qword [rel demo_maprange_report + R_SMALL], 0

.print:
    lea rdi, [rel msg_status]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_STATUS]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_small]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_SMALL]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_leaf0]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_LEAF0]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_leaf1]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_LEAF1]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_leaf2]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_LEAF2]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_leaf3]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_LEAF3]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_reg1]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_REG1]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_huge]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_HUGE]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_leafh]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_LEAFH]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_mixed]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_MIXED]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_leafm0]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_LEAFM0]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_leafm1]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_LEAFM1]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_leafm2]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_LEAFM2]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_leafm3]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_LEAFM3]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_reg2]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_REG2]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_last]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_LASTS]
    call serial_write_hex
    lea rdi, [rel msg_space]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_LASTE]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_zero]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_ZERO]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_null]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_NULL]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_unaligned]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_UNALIGNED]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_kernel]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_KERNEL]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_frames]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_FRAMES]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_mapframes]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_MAPFRAMES]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_net]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_NET]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_vma]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_VMA]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_clean]
    call serial_write
    mov rdi, [rel demo_maprange_report + R_CLEAN]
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
msg_small:     db "small ", 0
msg_leaf0:     db "leaf0 ", 0
msg_leaf1:     db "leaf1 ", 0
msg_leaf2:     db "leaf2 ", 0
msg_leaf3:     db "leaf3 ", 0
msg_reg1:      db "regions1 ", 0
msg_huge:      db "huge ", 0
msg_leafh:     db "leafh ", 0
msg_mixed:     db "mixed ", 0
msg_leafm0:    db "leafm0 ", 0
msg_leafm1:    db "leafm1 ", 0
msg_leafm2:    db "leafm2 ", 0
msg_leafm3:    db "leafm3 ", 0
msg_reg2:      db "regions2 ", 0
msg_last:      db "last ", 0
msg_space:     db " ", 0
msg_zero:      db "zero ", 0
msg_null:      db "null ", 0
msg_unaligned: db "unaligned ", 0
msg_kernel:    db "kernel ", 0
msg_frames:    db "frames ", 0
msg_mapframes: db "map_frames ", 0
msg_net:       db "net ", 0
msg_vma:       db "vma_live ", 0
msg_clean:     db "clean ", 0
msg_nl:        db 0x0D, 0x0A, 0

section .data
align 8
demo_mr: times 4 dq 0
demo_maprange_report: times 32 dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
