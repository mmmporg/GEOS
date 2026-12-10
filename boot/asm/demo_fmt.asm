; F-017 demo. Prints a fixed set of numbers through the two formatters, with
; every value chosen to cross a boundary: zero, the digit roll-overs, the
; 32-bit edge and the top of the 64-bit range.

    global demo_fmt_run
    global demo_fmt_magic

    extern serial_init
    extern serial_write
    extern serial_write_hex
    extern serial_write_dec

%macro PSTR 1
    lea rdi, [rel %1]
    call serial_write
%endmacro

%macro PDEC 1
    PSTR fmt_space
    mov rdi, %1
    call serial_write_dec
%endmacro

%macro PHEX 1
    PSTR fmt_space
    mov rdi, %1
    call serial_write_hex
%endmacro

section .text
demo_fmt_run:
    push rbp
    mov rbp, rsp

    mov rdi, 0x3F8
    call serial_init

    PSTR fmt_dec_head
    PDEC 0
    PDEC 7
    PDEC 10
    PDEC 99
    PDEC 100
    PDEC 255
    PDEC 1000
    PDEC 4294967295
    PDEC 4294967296
    PDEC 18446744073709551615
    PSTR fmt_eol

    PSTR fmt_hex_head
    PHEX 0
    PHEX 1
    PHEX 15
    PHEX 16
    PHEX 0x1234abcd
    PHEX 0x7fffffffffffffff
    PHEX 0xffffffffffffffff
    PSTR fmt_eol

    mov rax, 0x600D17FA
    mov [rel demo_fmt_magic], rax

    pop rbp
    ret

section .rodata
fmt_dec_head: db "dec:", 0
fmt_hex_head: db "hex:", 0
fmt_space:    db " ", 0
fmt_eol:      db 13, 10, 0

section .data
demo_fmt_magic: dq 0

section .note.GNU-stack noalloc noexec nowrite progbits