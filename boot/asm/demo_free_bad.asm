; F-043 demo, the failing half. Hands the same frame back twice.
;
; A bitmap cannot tell a frame that was never handed out from one that was handed out
; and returned, so a double free is invisible in the bits: the second call would just
; clear a bit that is already clear and bump the count, and the machine would later
; hand that page to two owners. This demo proves the check fires.

    global demo_free_bad_run

    extern serial_init
    extern serial_write
    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern idt_init
    extern pmm_init
    extern pmm_alloc_frame
    extern pmm_free_frame
    extern kernel_boot_info

demo_free_bad_run:
    push rbp
    mov rbp, rsp
    push rbx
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

    call pmm_alloc_frame
    mov rbx, rax

    lea rdi, [rel msg_first]
    call serial_write
    mov rdi, rbx
    call pmm_free_frame
    lea rdi, [rel msg_second]
    call serial_write
    mov rdi, rbx
    call pmm_free_frame

    ; only reached if the second free was not refused
    lea rdi, [rel msg_survived]
    call serial_write

    add rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    pop rbx
    pop rbp
    ret

section .rodata
msg_first:    db "first free ok", 0x0D, 0x0A, 0
msg_second:   db "second free", 0x0D, 0x0A, 0
msg_survived: db "survived", 0x0D, 0x0A, 0

section .note.GNU-stack noalloc noexec nowrite progbits
