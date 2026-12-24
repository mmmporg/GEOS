; F-055 demo. Drops the translations of a run and checks what the processor does next.
;
; An invalidation is invisible while it is right: the entry is already what the tables
; say, and the only way to see the instruction work is to make it necessary first. So the
; demo rewrites a leaf behind the processor's back -- the same address, another frame, no
; invalidation -- reads the stale frame back, and only then asks for the range to be
; dropped and reads again. A count of zero has to leave the stale translation alone, an
; unaligned base has to cover the page the caller's byte is in, and a run that leaves the
; canonical space has to stop at the edge rather than fault.

    global demo_inval_run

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
    extern vmm_switch
    extern vmm_invalidate
    extern pmm_alloc_frame
    extern kernel_boot_info

    extern g_kernel_space
    extern g_vma_live

%define A_ROOT 0
%define PTE_ADDR    0x000FFFFFFFFFF000
%define DIRECT_BASE 0xFFFF800000000000
%define PML4E_MASK  511

; the page the space owns, and the tags the two frames carry
%define PROBE_VIRT 0x40000
%define MARK_ONE   0x5a5a5a5a5a5a5a5a
%define MARK_TWO   0xcafebabecafebabe
%define PTE_RW     0x3

%define R_STATUS  0
%define R_MAP     8
%define R_FIRST   16
%define R_STALE   24
%define R_FRESH   32
%define R_ZERO    40
%define R_UNAL    48
%define R_AFTER   56
%define R_WRAP    64
%define R_NC      72
%define R_BULK    80
%define R_CLEAN   88

section .text

; slot of the 4 KiB leaf that maps RAX, walked from the root at RDX.
; Leaves the address of the entry in R9, and clobbers the scratch registers only.
; The direct map base goes through a register: "add r64, imm64" is silently cut to
; thirty two bits by the assembler, and the truncated base is zero.
walk_entry:
    mov r11, DIRECT_BASE
    mov rcx, r11
    add rcx, rdx

    mov r8, rax
    shr r8, 39
    and r8, PML4E_MASK
    mov r9, [rcx + r8 * 8]

    mov r10, PTE_ADDR
    and r9, r10
    add r9, r11

    mov r8, rax
    shr r8, 30
    and r8, PML4E_MASK
    mov r9, [r9 + r8 * 8]
    and r9, r10
    add r9, r11

    mov r8, rax
    shr r8, 21
    and r8, PML4E_MASK
    mov r9, [r9 + r8 * 8]
    and r9, r10
    add r9, r11

    mov r8, rax
    shr r8, 12
    and r8, PML4E_MASK
    lea r9, [r9 + r8 * 8]

    ret

demo_inval_run:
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
    mov [rel demo_inval_report + R_STATUS], rax

    ; two frames, a marker in each, written through the direct map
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
    mov ecx, PTE_RW
    call vmm_map
    movsxd rax, eax
    mov [rel demo_inval_report + R_MAP], rax

    mov rdi, r12
    call vmm_switch

    ; the page through the mapping the space built
    mov rax, [abs PROBE_VIRT]
    mov [rel demo_inval_report + R_FIRST], rax

    ; now the leaf changes without a word to the processor: same address, other frame
    mov rax, PROBE_VIRT
    mov rdx, [r12 + A_ROOT]
    call walk_entry
    mov rbx, r9

    mov rax, r14
    or rax, PTE_RW
    mov [rbx], rax

    mov rax, [abs PROBE_VIRT]
    mov [rel demo_inval_report + R_STALE], rax

    ; one page, one invalidation: the leaf is what the next read sees
    mov edi, PROBE_VIRT
    mov esi, 1
    call vmm_invalidate

    mov rax, [abs PROBE_VIRT]
    mov [rel demo_inval_report + R_FRESH], rax

    ; back to the first frame, still silently, and then nothing is asked for: a count of
    ; zero is not an invalidation, and the stale frame has to survive it
    mov rax, r13
    or rax, PTE_RW
    mov [rbx], rax

    mov edi, PROBE_VIRT
    xor esi, esi
    call vmm_invalidate

    mov rax, [abs PROBE_VIRT]
    mov [rel demo_inval_report + R_ZERO], rax

    ; a base inside the page instead of at its start still covers that page
    mov edi, PROBE_VIRT + 0x10
    mov esi, 1
    call vmm_invalidate

    mov rax, [abs PROBE_VIRT]
    mov [rel demo_inval_report + R_UNAL], rax

    ; a run that walks off the canonical space stops at the edge: one page, then nothing
    mov rdi, -4096
    mov esi, 4096
    call vmm_invalidate
    mov qword [rel demo_inval_report + R_WRAP], 1

    ; an address that cannot be named at all is not an error either
    mov rax, 0x0000800000000000
    mov rdi, rax
    mov esi, 1
    call vmm_invalidate
    mov qword [rel demo_inval_report + R_NC], 1

    ; long enough for the bulk form. Tag zero is exempt, so this is the page by page
    ; path with nothing mapped under it, which is the point: the walk alone must not fault
    mov edi, PROBE_VIRT
    mov esi, 300
    call vmm_invalidate
    mov qword [rel demo_inval_report + R_BULK], 1

    ; the page that counted is still where the last invalidation left it
    mov rax, [abs PROBE_VIRT]
    mov [rel demo_inval_report + R_AFTER], rax

    ; ---- home, then the space goes away
    mov rdi, [rel g_kernel_space]
    call vmm_switch

    mov rdi, r12
    call vmm_destroy_space

    mov rcx, [rel g_vma_live]
    xor eax, eax
    test rcx, rcx
    jnz .clean_done
    mov eax, 1
.clean_done:
    mov [rel demo_inval_report + R_CLEAN], rax

    ; ---- the report, one line per number
    lea rbx, [rel print_pairs]
    mov r13d, print_count
    lea r14, [rel demo_inval_report]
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
msg_map:    db "map ", 0
msg_first:  db "first ", 0
msg_stale:  db "stale ", 0
msg_fresh:  db "fresh ", 0
msg_zero:   db "zero ", 0
msg_unal:   db "unal ", 0
msg_after:  db "after ", 0
msg_wrap:   db "wrap_ok ", 0
msg_nc:     db "nc_ok ", 0
msg_bulk:   db "bulk_ok ", 0
msg_clean:  db "clean ", 0
msg_nl:     db 0x0D, 0x0A, 0

align 8
print_pairs:
    dq msg_status, R_STATUS
    dq msg_map,    R_MAP
    dq msg_first,  R_FIRST
    dq msg_stale,  R_STALE
    dq msg_fresh,  R_FRESH
    dq msg_zero,   R_ZERO
    dq msg_unal,   R_UNAL
    dq msg_after,  R_AFTER
    dq msg_wrap,   R_WRAP
    dq msg_nc,     R_NC
    dq msg_bulk,   R_BULK
    dq msg_clean,  R_CLEAN
print_count equ ($ - print_pairs) / 16

section .data
align 8
demo_inval_report: times 12 dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
