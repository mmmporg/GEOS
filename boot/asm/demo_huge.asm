; F-050 demo. Maps one 2 MiB page and one 1 GiB page into a space, reads both entries
; back through the direct map, and then asks for the requests that must be refused.
;
; A large page is one entry where a 4 KiB mapping would be a whole table, so the two
; mistakes it invites are invisible in the entry itself: an unaligned physical frame
; is stored with its low bits gone, and a user bit on a 2 MiB page promises the process
; a region the unmap path cannot halve. The demo checks the entry bits it can read and
; the refusals it can provoke, and it counts the table frames so that a large page is
; seen to cost a table only when the walk has to build one.

    global demo_huge_run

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
    extern vmm_map_huge
    extern kernel_boot_info

    extern g_pmm
    extern g_vma_live

%define P_FREE 16
%define A_ROOT 0
%define A_VMA  16
%define V_START 0
%define V_END   8
%define V_NEXT  24

%define FL_READ  1
%define FL_WRITE 2
%define FL_EXEC  4
%define FL_USER  8

%define PTE_ADDR 0x000FFFFFFFFFF000
%define DIRECT_BASE 0xFFFF800000000000

%define R_STATUS      0
%define R_HUGE2       8
%define R_LEAF2      16
%define R_HUGE3      24
%define R_LEAF3      32
%define R_LINK       40
%define R_REGIONS    48
%define R_R1S        56
%define R_R1E        64
%define R_R2S        72
%define R_R2E        80
%define R_LEVEL1     88
%define R_LEVEL4     96
%define R_MISV      104
%define R_MISP      112
%define R_USER      120
%define R_OVERLAP   128
%define R_KERNEL    136
%define R_NONCANON  144
%define R_MAP4K     152
%define R_LEAF2B    160
%define R_FRAMES    168
%define R_MAPFR     176
%define R_NET       184
%define R_VMA       192
%define R_CLEAN     200
%define R_BASE      208
%define R_MIDA      216

; the two pages: a 2 MiB one in the first gibibyte, a 1 GiB one in the second
%define V2 0x20000000
%define P2 0x20000000
%define V3 0x40000000
%define P3 0x40000000

section .text
demo_huge_run:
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
    mov [rel demo_huge_report + R_STATUS], rax

    mov r15, [rel g_pmm + P_FREE]

    call vmm_new_space
    mov r12, rax
    test rax, rax
    jz .no_space

    ; the free count with the space made and nothing mapped: the second baseline the
    ; frame accounting needs to tell the space's own frames from the mapping's
    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_huge_report + R_BASE], rax

    ; 2 MiB: a writable kernel page, so present, write, huge and no execute
    mov rdi, r12
    mov rsi, V2
    mov rdx, P2
    mov ecx, FL_READ | FL_WRITE
    mov r8d, 2
    call vmm_map_huge
    movsxd rax, eax
    mov [rel demo_huge_report + R_HUGE2], rax

    ; 1 GiB in the second gibibyte of the same top level slot: the pointer table is
    ; already there, so this one costs an entry and no table at all
    mov rdi, r12
    mov rsi, V3
    mov rdx, P3
    mov ecx, FL_READ | FL_EXEC
    mov r8d, 3
    call vmm_map_huge
    movsxd rax, eax
    mov [rel demo_huge_report + R_HUGE3], rax

    ; read both leaves back: pml4[0] is the pointer table, its entry 0 the directory
    ; the 2 MiB page sits in at index 256, its entry 1 the 1 GiB page itself
    mov r10, DIRECT_BASE
    mov r9, PTE_ADDR
    mov rax, [r12 + A_ROOT]
    add rax, r10
    mov rax, [rax]
    and rax, r9
    add rax, r10
    mov r13, rax                   ; the pointer table

    mov rbx, [r13 + 0 * 8]
    mov rcx, rbx
    and rcx, 0xFF
    mov [rel demo_huge_report + R_LINK], rcx

    and rbx, r9
    add rbx, r10
    mov r14, rbx                   ; the directory

    mov rax, [r14 + 256 * 8]
    mov [rel demo_huge_report + R_LEAF2], rax

    mov rax, [r13 + 1 * 8]
    mov [rel demo_huge_report + R_LEAF3], rax

    ; a level this unit does not have: a 4 KiB mapping is vmm_map's, anything above
    ; three is not a page the CPU can name
    mov rdi, r12
    mov rsi, 0x60000000
    mov rdx, 0x60000000
    mov ecx, FL_READ
    mov r8d, 1
    call vmm_map_huge
    movsxd rax, eax
    mov [rel demo_huge_report + R_LEVEL1], rax

    mov rdi, r12
    mov rsi, 0x60000000
    mov rdx, 0x60000000
    mov ecx, FL_READ
    mov r8d, 4
    call vmm_map_huge
    movsxd rax, eax
    mov [rel demo_huge_report + R_LEVEL4], rax

    ; 2 MiB page, virtual address one 4 KiB page in
    mov rdi, r12
    mov rsi, V2 + 0x1000
    mov rdx, 0x60000000
    mov ecx, FL_READ
    mov r8d, 2
    call vmm_map_huge
    movsxd rax, eax
    mov [rel demo_huge_report + R_MISV], rax

    ; 1 GiB page, physical address one 2 MiB page in: the entry would store the
    ; rounded frame and map memory nobody asked for
    mov rdi, r12
    mov rsi, 0x80000000
    mov rdx, 0x60000000 + 0x200000
    mov ecx, FL_READ
    mov r8d, 3
    call vmm_map_huge
    movsxd rax, eax
    mov [rel demo_huge_report + R_MISP], rax

    ; a user bit on a large page, which v1 refuses
    mov rdi, r12
    mov rsi, 0x80000000
    mov rdx, 0x60000000
    mov ecx, FL_READ | FL_USER
    mov r8d, 3
    call vmm_map_huge
    movsxd rax, eax
    mov [rel demo_huge_report + R_USER], rax

    ; the same 2 MiB page twice
    mov rdi, r12
    mov rsi, V2
    mov rdx, 0x60000000
    mov ecx, FL_READ
    mov r8d, 2
    call vmm_map_huge
    movsxd rax, eax
    mov [rel demo_huge_report + R_OVERLAP], rax

    ; the kernel window
    mov rdi, r12
    mov rsi, 0xFFFFFFFF80000000
    mov rdx, 0x60000000
    mov ecx, FL_READ
    mov r8d, 2
    call vmm_map_huge
    movsxd rax, eax
    mov [rel demo_huge_report + R_KERNEL], rax

    ; high bits that are not a copy of bit 47
    mov rdi, r12
    mov rsi, 0x0000800000000000
    mov rdx, 0x60000000
    mov ecx, FL_READ
    mov r8d, 2
    call vmm_map_huge
    movsxd rax, eax
    mov [rel demo_huge_report + R_NONCANON], rax

    ; a 4 KiB mapping inside the 2 MiB page: the region list is what refuses it
    mov rdi, r12
    mov rsi, V2 + 0x1000
    mov rdx, 0x60000000
    mov ecx, FL_READ
    call vmm_map
    movsxd rax, eax
    mov [rel demo_huge_report + R_MAP4K], rax

    ; the refused calls must have left the leaf alone
    mov rax, [r14 + 256 * 8]
    mov [rel demo_huge_report + R_LEAF2B], rax

    ; two regions: 2 MiB then 1 GiB, in ascending start
    mov rax, [r12 + A_VMA]
    mov rcx, 0
    test rax, rax
    jz .regions_done
    mov rbx, [rax + V_START]
    mov [rel demo_huge_report + R_R1S], rbx
    mov rbx, [rax + V_END]
    mov [rel demo_huge_report + R_R1E], rbx
    inc rcx
    mov rax, [rax + V_NEXT]
    test rax, rax
    jz .regions_done
    mov rbx, [rax + V_START]
    mov [rel demo_huge_report + R_R2S], rbx
    mov rbx, [rax + V_END]
    mov [rel demo_huge_report + R_R2E], rbx
    inc rcx
.regions_done:
    mov [rel demo_huge_report + R_REGIONS], rcx

    ; four frames from the empty machine: the root and the descriptor of the space,
    ; then the pointer table and the directory the 2 MiB page hung off. The 1 GiB page
    ; shares that pointer table and costs nothing.
    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_huge_report + R_MIDA], rax

    mov rax, r15
    sub rax, [rel demo_huge_report + R_MIDA]
    mov [rel demo_huge_report + R_FRAMES], rax

    ; the two pages alone, counted from the freshly made space
    mov rax, [rel demo_huge_report + R_BASE]
    sub rax, [rel demo_huge_report + R_MIDA]
    mov [rel demo_huge_report + R_MAPFR], rax

    mov rdi, r12
    call vmm_destroy_space

    mov rax, [rel g_pmm + P_FREE]
    sub rax, r15
    mov [rel demo_huge_report + R_NET], rax

    mov eax, [rel g_vma_live]
    mov [rel demo_huge_report + R_VMA], rax
    test eax, eax
    jnz .clean_zero
    mov qword [rel demo_huge_report + R_CLEAN], 1
    jmp .print
.clean_zero:
    mov qword [rel demo_huge_report + R_CLEAN], 0
    jmp .print

.no_space:
    mov qword [rel demo_huge_report + R_HUGE2], 0

.print:
    lea rdi, [rel msg_status]
    call serial_write
    mov rdi, [rel demo_huge_report + R_STATUS]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_huge2]
    call serial_write
    mov rdi, [rel demo_huge_report + R_HUGE2]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_huge3]
    call serial_write
    mov rdi, [rel demo_huge_report + R_HUGE3]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_leaf2]
    call serial_write
    mov rdi, [rel demo_huge_report + R_LEAF2]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_leaf3]
    call serial_write
    mov rdi, [rel demo_huge_report + R_LEAF3]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_link]
    call serial_write
    mov rdi, [rel demo_huge_report + R_LINK]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_regions]
    call serial_write
    mov rdi, [rel demo_huge_report + R_REGIONS]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_region1]
    call serial_write
    mov rdi, [rel demo_huge_report + R_R1S]
    call serial_write_hex
    lea rdi, [rel msg_space]
    call serial_write
    mov rdi, [rel demo_huge_report + R_R1E]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_region2]
    call serial_write
    mov rdi, [rel demo_huge_report + R_R2S]
    call serial_write_hex
    lea rdi, [rel msg_space]
    call serial_write
    mov rdi, [rel demo_huge_report + R_R2E]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_level1]
    call serial_write
    mov rdi, [rel demo_huge_report + R_LEVEL1]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_level4]
    call serial_write
    mov rdi, [rel demo_huge_report + R_LEVEL4]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_misaligned_v]
    call serial_write
    mov rdi, [rel demo_huge_report + R_MISV]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_misaligned_p]
    call serial_write
    mov rdi, [rel demo_huge_report + R_MISP]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_user]
    call serial_write
    mov rdi, [rel demo_huge_report + R_USER]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_overlap]
    call serial_write
    mov rdi, [rel demo_huge_report + R_OVERLAP]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_kernel]
    call serial_write
    mov rdi, [rel demo_huge_report + R_KERNEL]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_noncanon]
    call serial_write
    mov rdi, [rel demo_huge_report + R_NONCANON]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_map4k]
    call serial_write
    mov rdi, [rel demo_huge_report + R_MAP4K]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_leaf_after]
    call serial_write
    mov rdi, [rel demo_huge_report + R_LEAF2B]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_frames]
    call serial_write
    mov rdi, [rel demo_huge_report + R_FRAMES]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_map_frames]
    call serial_write
    mov rdi, [rel demo_huge_report + R_MAPFR]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_net]
    call serial_write
    mov rdi, [rel demo_huge_report + R_NET]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_vma_live]
    call serial_write
    mov rdi, [rel demo_huge_report + R_VMA]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_clean]
    call serial_write
    mov rdi, [rel demo_huge_report + R_CLEAN]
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
msg_status:       db "status ", 0
msg_huge2:        db "huge2 ", 0
msg_huge3:        db "huge3 ", 0
msg_leaf2:        db "leaf2 ", 0
msg_leaf3:        db "leaf3 ", 0
msg_link:         db "link ", 0
msg_regions:      db "regions ", 0
msg_region1:      db "region1 ", 0
msg_region2:      db "region2 ", 0
msg_space:        db " ", 0
msg_level1:       db "level1 ", 0
msg_level4:       db "level4 ", 0
msg_misaligned_v: db "misaligned_v ", 0
msg_misaligned_p: db "misaligned_p ", 0
msg_user:         db "user ", 0
msg_overlap:      db "overlap ", 0
msg_kernel:       db "kernel ", 0
msg_noncanon:     db "noncanon ", 0
msg_map4k:        db "map4k ", 0
msg_leaf_after:   db "leaf_after ", 0
msg_frames:       db "frames ", 0
msg_map_frames:   db "map_frames ", 0
msg_net:          db "net ", 0
msg_vma_live:     db "vma_live ", 0
msg_clean:        db "clean ", 0
msg_nl:           db 0x0D, 0x0A, 0

section .data
align 8
demo_huge_report: times 32 dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
