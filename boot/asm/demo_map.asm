; F-049 demo. Maps three pages into a space and then asks for the refusals.
;
; Mapping is where a kernel quietly loses its own security: a page that ends up
; writable and executable because the entry bits were built once and reused, a user
; page behind a supervisor pointer table, a refusal that still wrote the entry. So the
; demo reads the leaf entry back through the direct map and compares it to the bits the
; caller asked for, and it checks that every refused call left the tables untouched.

    global demo_map_run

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

section .text
demo_map_run:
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
    mov [rel demo_map_report + 0], rax

    mov r15, [rel g_pmm + P_FREE]

    call vmm_new_space
    mov r12, rax
    mov r14, [rel g_pmm + P_FREE]
    test rax, rax
    jz .no_space

    ; a writable user data page: present, write, user, and no execute
    mov rdi, r12
    mov esi, 0x1000
    mov edx, 0x200000
    mov ecx, FL_READ | FL_WRITE | FL_USER
    call vmm_map
    movsxd rax, eax
    mov [rel demo_map_report + 8], rax

    ; a read and execute user page: no write, and the no execute bit clear
    mov rdi, r12
    mov esi, 0x2000
    mov edx, 0x201000
    mov ecx, FL_READ | FL_EXEC | FL_USER
    call vmm_map
    movsxd rax, eax
    mov [rel demo_map_report + 24], rax

    ; a second one with the same rights, which must merge into the region before it
    mov rdi, r12
    mov esi, 0x3000
    mov edx, 0x202000
    mov ecx, FL_READ | FL_EXEC | FL_USER
    call vmm_map
    movsxd rax, eax
    mov [rel demo_map_report + 40], rax

    ; read the two leaves back through the direct map
    mov r10, DIRECT_BASE
    mov r9, PTE_ADDR               ; and r64, imm64 does not exist: the mask goes in a register
    mov rax, [r12 + A_ROOT]
    add rax, r10
    mov rax, [rax]                 ; pml4 entry 0
    and rax, r9
    add rax, r10
    mov rax, [rax]                 ; pdpt entry 0
    and rax, r9
    add rax, r10
    mov rax, [rax]                 ; pd entry 0
    and rax, r9
    add rax, r10
    mov r13, rax                   ; the page table itself

    mov rbx, [r13 + 1 * 8]
    mov [rel demo_map_report + 16], rbx
    mov rax, [r13 + 2 * 8]
    mov [rel demo_map_report + 32], rax

    ; the region list: two regions, because the rights differ between page one and two,
    ; and the second and third pages merged into the second region
    mov rax, [r12 + A_VMA]
    mov [rel demo_map_report + 56], rax
    test rax, rax
    jz .count
    mov rbx, [rax + V_START]
    mov [rel demo_map_report + 64], rbx
    mov rbx, [rax + V_END]
    mov [rel demo_map_report + 72], rbx

    mov rax, [rax + V_NEXT]
    mov [rel demo_map_report + 80], rax
    test rax, rax
    jz .count
    mov rbx, [rax + V_START]
    mov [rel demo_map_report + 88], rbx
    mov rbx, [rax + V_END]
    mov [rel demo_map_report + 96], rbx
    mov rax, [rax + V_NEXT]
    mov [rel demo_map_report + 104], rax

.count:
    ; walk the list and count the nodes
    mov rcx, [r12 + A_VMA]
    xor r8d, r8d
.count_loop:
    test rcx, rcx
    jz .count_done
    inc r8d
    mov rcx, [rcx + V_NEXT]
    jmp .count_loop
.count_done:
    mov [rel demo_map_report + 48], r8

    ; an unaligned virtual address
    mov rdi, r12
    mov esi, 0x4001
    mov edx, 0x203000
    mov ecx, FL_READ | FL_USER
    call vmm_map
    movsxd rax, eax
    mov [rel demo_map_report + 112], rax

    ; an address whose high bits are not a copy of bit 47
    mov rdi, r12
    mov rsi, 0x0000800000000000
    mov edx, 0x204000
    mov ecx, FL_READ | FL_USER
    call vmm_map
    movsxd rax, eax
    mov [rel demo_map_report + 120], rax

    ; write without read
    mov rdi, r12
    mov esi, 0x5000
    mov edx, 0x205000
    mov ecx, FL_WRITE
    call vmm_map
    movsxd rax, eax
    mov [rel demo_map_report + 128], rax

    ; a page already mapped
    mov rdi, r12
    mov esi, 0x1000
    mov edx, 0x206000
    mov ecx, FL_READ | FL_USER
    call vmm_map
    movsxd rax, eax
    mov [rel demo_map_report + 136], rax

    ; the leaf of the refused page, which must still be the first mapping
    mov rax, [r13 + 1 * 8]
    mov [rel demo_map_report + 144], rax

    ; an address in the kernel window
    mov rdi, r12
    mov rsi, 0xFFFFFFFF80000000
    mov edx, 0x207000
    mov ecx, FL_READ
    call vmm_map
    movsxd rax, eax
    mov [rel demo_map_report + 152], rax

    ; five frames from the space allocation: the root table, the descriptor, and then
    ; the pointer table, the directory and the page table that mapping built
    mov rax, r15
    sub rax, [rel g_pmm + P_FREE]
    mov [rel demo_map_report + 160], rax
    mov [rel demo_map_report + 208], r15

    ; the mapping alone, counted from the fresh space
    mov rax, r14
    sub rax, [rel g_pmm + P_FREE]
    mov [rel demo_map_report + 192], rax

    mov rdi, r12
    call vmm_destroy_space

    mov rax, [rel g_pmm + P_FREE]
    mov [rel demo_map_report + 168], rax
    sub rax, r15
    mov [rel demo_map_report + 200], rax

    mov eax, [rel g_vma_live]
    mov [rel demo_map_report + 176], rax

    xor r8d, r8d
    test eax, eax
    jnz .clean_done
    mov r8d, 1
.clean_done:
    mov [rel demo_map_report + 184], r8
    jmp .print

.no_space:
    mov qword [rel demo_map_report + 8], 0

.print:
    lea rdi, [rel msg_status]
    call serial_write
    mov rdi, [rel demo_map_report + 0]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_map1]
    call serial_write
    mov rdi, [rel demo_map_report + 8]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_leaf1]
    call serial_write
    mov rdi, [rel demo_map_report + 16]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_map2]
    call serial_write
    mov rdi, [rel demo_map_report + 24]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_leaf2]
    call serial_write
    mov rdi, [rel demo_map_report + 32]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_map3]
    call serial_write
    mov rdi, [rel demo_map_report + 40]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_regions]
    call serial_write
    mov rdi, [rel demo_map_report + 48]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_region1]
    call serial_write
    mov rdi, [rel demo_map_report + 64]
    call serial_write_hex
    lea rdi, [rel msg_space]
    call serial_write
    mov rdi, [rel demo_map_report + 72]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_region2]
    call serial_write
    mov rdi, [rel demo_map_report + 88]
    call serial_write_hex
    lea rdi, [rel msg_space]
    call serial_write
    mov rdi, [rel demo_map_report + 96]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_misaligned]
    call serial_write
    mov rdi, [rel demo_map_report + 112]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_noncanon]
    call serial_write
    mov rdi, [rel demo_map_report + 120]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_w_no_r]
    call serial_write
    mov rdi, [rel demo_map_report + 128]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_overlap]
    call serial_write
    mov rdi, [rel demo_map_report + 136]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_leaf_after]
    call serial_write
    mov rdi, [rel demo_map_report + 144]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_kernel]
    call serial_write
    mov rdi, [rel demo_map_report + 152]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_frames]
    call serial_write
    mov rdi, [rel demo_map_report + 160]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_frames_after]
    call serial_write
    mov rdi, [rel demo_map_report + 168]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_vma_live]
    call serial_write
    mov rdi, [rel demo_map_report + 176]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_map_frames]
    call serial_write
    mov rdi, [rel demo_map_report + 192]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_net]
    call serial_write
    mov rdi, [rel demo_map_report + 200]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_clean]
    call serial_write
    mov rdi, [rel demo_map_report + 184]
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
msg_map1:         db "map1 ", 0
msg_leaf1:        db "leaf1 ", 0
msg_map2:         db "map2 ", 0
msg_leaf2:        db "leaf2 ", 0
msg_map3:         db "map3 ", 0
msg_regions:      db "regions ", 0
msg_region1:      db "region1 ", 0
msg_region2:      db "region2 ", 0
msg_space:        db " ", 0
msg_misaligned:   db "misaligned ", 0
msg_noncanon:     db "noncanon ", 0
msg_w_no_r:       db "w_no_r ", 0
msg_overlap:      db "overlap ", 0
msg_leaf_after:   db "leaf_after ", 0
msg_kernel:       db "kernel ", 0
msg_frames:       db "frames ", 0
msg_frames_after: db "frames_after ", 0
msg_vma_live:     db "vma_live ", 0
msg_map_frames:   db "map_frames ", 0
msg_net:          db "net ", 0
msg_clean:        db "clean ", 0
msg_nl:           db 0x0D, 0x0A, 0

section .data
align 8
demo_map_report: times 32 dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
