; F-016 demo. Writes one known line through serial_write, then an empty string
; that must produce nothing at all, then hands over to the boot path.

    global demo_write_run
    global demo_write_magic

    extern serial_init
    extern serial_write

section .text
demo_write_run:
    push rbp
    mov rbp, rsp

    mov rdi, 0x3F8
    call serial_init

    lea rdi, [rel demo_write_line]
    call serial_write

    lea rdi, [rel demo_write_empty]
    call serial_write

    mov rax, 0x600D16EE
    mov [rel demo_write_magic], rax

    pop rbp
    ret

section .rodata
demo_write_line:  db "GEOS F-016 serial_write", 13, 10, 0
demo_write_empty: db 0

section .data
demo_write_magic: dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
