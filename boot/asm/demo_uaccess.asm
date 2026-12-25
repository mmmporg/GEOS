; F-056 and F-057 demo. Copies across the user boundary, and the page fault that does not
; stop the machine.
;
; The interesting cases cannot be staged from ring 0 without help: an unmapped page is
; only interesting when a copy is asked to read it, and the proof that the copy survived
; is that the next line still prints. So the demo maps one page at a user address, fills
; it, and runs both directions against three kinds of address -- one that is there, one
; that is not, and one the kernel must refuse before touching anything. The fault counter
; is printed last, because a recovery that also swallowed a fault nobody expected would
; show up as a count of faults that is too high rather than as a wrong status.

    global demo_uaccess_run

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
    extern pmm_alloc_frame
    extern kernel_boot_info
    extern uaccess_copy_from
    extern uaccess_copy_to

    extern g_kernel_space
    extern g_vma_live
    extern g_uaccess_copies
    extern g_uaccess_faults

%define DIRECT_BASE 0xFFFF800000000000
%define PAGE_SIZE   0x1000

; the address the demo maps, and the one it leaves empty
%define USER_PROBE 0x40000
%define USER_HOLE  0x80000

%define MARK_ONE   0x1122334455667788
%define MARK_TWO   0x99aabbccddeeff00

; VMM_READ | VMM_WRITE | VMM_USER, the rights a page holding a program's data has
%define PROBE_FLAGS 0x0B

%define R_STATUS    0
%define R_MAP       8
%define R_RC1       16
%define R_VAL1      24
%define R_HOLE      32
%define R_CROSS     40
%define R_ZERO      48
%define R_INVAL     56
%define R_WRAP      64
%define R_RC7       72
%define R_VAL7      80
%define R_TOHOLE    88
%define R_TOINVAL   96
%define R_COUNT     104
%define R_COPIES    112
%define R_CLEAN     120

section .text

demo_uaccess_run:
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
    mov [rel demo_uaccess_report + R_STATUS], rax

    ; one frame, a marker in it, written through the direct map
    call pmm_alloc_frame
    mov r13, rax

    mov rcx, DIRECT_BASE
    mov rdx, MARK_ONE
    mov [rcx + r13], rdx

    ; the page goes into a space of its own: vmm_map refuses the kernel's space, which is
    ; what keeps a process from mapping over the image
    call vmm_new_space
    mov r12, rax

    mov rdi, r12
    mov esi, USER_PROBE
    mov rdx, r13
    mov ecx, PROBE_FLAGS
    call vmm_map
    movsxd rax, eax
    mov [rel demo_uaccess_report + R_MAP], rax

    mov rdi, r12
    call vmm_switch

    ; ---- 1: eight bytes out of the page that is there
    lea rdi, [rel demo_uaccess_buf]
    mov esi, USER_PROBE
    mov edx, 8
    call uaccess_copy_from
    mov ecx, eax
    mov [rel demo_uaccess_report + R_RC1], rcx

    mov rax, [rel demo_uaccess_buf]
    mov [rel demo_uaccess_report + R_VAL1], rax

    ; ---- 2: eight bytes out of a page with nothing under it
    lea rdi, [rel demo_uaccess_buf]
    mov esi, USER_HOLE
    mov edx, 8
    call uaccess_copy_from
    mov ecx, eax
    mov [rel demo_uaccess_report + R_HOLE], rcx

    ; ---- 3: four bytes inside the page and four past its end
    lea rdi, [rel demo_uaccess_buf]
    mov esi, USER_PROBE + PAGE_SIZE - 4
    mov edx, 8
    call uaccess_copy_from
    mov ecx, eax
    mov [rel demo_uaccess_report + R_CROSS], rcx

    ; ---- 4: a length of zero is not a question about an address at all
    lea rdi, [rel demo_uaccess_buf]
    mov esi, USER_HOLE
    xor edx, edx
    call uaccess_copy_from
    mov ecx, eax
    mov [rel demo_uaccess_report + R_ZERO], rcx

    ; ---- 5: the kernel window is not a user address, and the copy must not try it
    lea rdi, [rel demo_uaccess_buf]
    mov rsi, 0xFFFFFFFF80100000
    mov edx, 8
    call uaccess_copy_from
    mov ecx, eax
    mov [rel demo_uaccess_report + R_INVAL], rcx

    ; ---- 6: a range the arithmetic itself has to refuse: four bytes left and a length of
    ; eight would carry the base past USER_ADDR_MAX
    lea rdi, [rel demo_uaccess_buf]
    mov rsi, 0x00007FFFFFFFFFFC
    mov edx, 8
    call uaccess_copy_from
    mov ecx, eax
    mov [rel demo_uaccess_report + R_WRAP], rcx

    ; ---- 7: the other direction, into the page that is there
    mov edi, USER_PROBE + 16
    lea rsi, [rel demo_uaccess_mark]
    mov edx, 8
    call uaccess_copy_to
    mov ecx, eax
    mov [rel demo_uaccess_report + R_RC7], rcx

    ; read back through the direct map, not through the user address: what the copy wrote
    ; has to be in the frame the space maps
    mov rcx, DIRECT_BASE
    mov rax, [rcx + r13 + 16]
    mov [rel demo_uaccess_report + R_VAL7], rax

    ; ---- 8: the other direction, into a page with nothing under it
    mov edi, USER_HOLE
    lea rsi, [rel demo_uaccess_mark]
    mov edx, 8
    call uaccess_copy_to
    mov ecx, eax
    mov [rel demo_uaccess_report + R_TOHOLE], rcx

    ; ---- 9: the kernel window as a destination
    mov rdi, 0xFFFFFFFF80100000
    lea rsi, [rel demo_uaccess_mark]
    mov edx, 8
    call uaccess_copy_to
    mov ecx, eax
    mov [rel demo_uaccess_report + R_TOINVAL], rcx

    ; ---- three recoveries, five copies that reached the processor: the four refused calls
    ; never got that far, which is the difference between refusing and recovering
    mov rax, [rel g_uaccess_faults]
    mov [rel demo_uaccess_report + R_COUNT], rax
    mov rax, [rel g_uaccess_copies]
    mov [rel demo_uaccess_report + R_COPIES], rax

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
    mov [rel demo_uaccess_report + R_CLEAN], rax

    ; ---- the report, one line per number
    lea rbx, [rel print_pairs]
    mov r13d, print_count
    lea r14, [rel demo_uaccess_report]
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
msg_status:  db "status ", 0
msg_map:     db "map ", 0
msg_rc1:     db "from ", 0
msg_val1:    db "val ", 0
msg_hole:    db "hole ", 0
msg_cross:   db "cross ", 0
msg_zero:    db "zero ", 0
msg_inval:   db "inval ", 0
msg_wrap:    db "wrap ", 0
msg_rc7:     db "to ", 0
msg_val7:    db "toval ", 0
msg_tohole:  db "tohole ", 0
msg_toinval: db "toinval ", 0
msg_count:   db "faults ", 0
msg_copies:  db "copies ", 0
msg_clean:   db "clean ", 0
msg_nl:      db 0x0D, 0x0A, 0

align 8
print_pairs:
    dq msg_status,  R_STATUS
    dq msg_map,     R_MAP
    dq msg_rc1,     R_RC1
    dq msg_val1,    R_VAL1
    dq msg_hole,    R_HOLE
    dq msg_cross,   R_CROSS
    dq msg_zero,    R_ZERO
    dq msg_inval,   R_INVAL
    dq msg_wrap,    R_WRAP
    dq msg_rc7,     R_RC7
    dq msg_val7,    R_VAL7
    dq msg_tohole,  R_TOHOLE
    dq msg_toinval, R_TOINVAL
    dq msg_count,   R_COUNT
    dq msg_copies,  R_COPIES
    dq msg_clean,   R_CLEAN
print_count equ ($ - print_pairs) / 16

section .data
align 8
demo_uaccess_mark: dq MARK_TWO
demo_uaccess_report: times 16 dq 0

section .bss
align 16
demo_uaccess_buf: resb 4096

section .note.GNU-stack noalloc noexec nowrite progbits
