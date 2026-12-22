; F-018 demo. Fills the trace ring the way a writer would, dumps it twice: once
; while the ring is still shorter than its capacity, once after overflowing it
; so that the oldest bytes are gone and only the last 64 KiB survive.

    global demo_dump_run
    global demo_dump_magic

    extern serial_init
    extern serial_panic_dump
    extern serial_write
    extern serial_write_hex
    extern serial_write_dec
    extern serial_tap_begin
    extern serial_tap_end
    extern g_serial_tap_hash
    extern g_serial_tap_bytes
    extern g_log_ring
    extern g_log_head

section .text
demo_dump_run:
    push rbp
    mov rbp, rsp
    push rbx
    sub rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8

    mov rdi, 0x3F8
    call serial_init

    ; a short trace, then a dump of it: three lines would be the boot path
    lea r8, [rel g_log_ring]
    lea rsi, [rel dump_begin]
    xor ecx, ecx
.copy:
    mov al, [rsi + rcx]
    mov [r8 + rcx], al
    inc ecx
    cmp ecx, 12
    jb .copy

    mov dword [rel g_log_head], 12
    call serial_panic_dump

    ; now overflow the ring: 70000 bytes through a 65536 byte buffer, so the
    ; first 4464 bytes are overwritten and the dump has to start in the middle
    ;
    ; the content is a Knuth generator modulo 65537, a prime larger than the
    ; ring, so no two bytes of the window repeat at a shift a wrong index could
    ; produce. Byte values stay printable.
    lea r8, [rel g_log_ring]
    mov r9d, 65537
    mov esi, 95
    mov r10, 12
    mov r11, 70012
    mov ebx, 1

.gen:
    imul eax, ebx, 75
    add eax, 74
    xor edx, edx
    div r9d
    mov ebx, edx
    mov eax, ebx
    xor edx, edx
    div esi
    add edx, 0x20
    mov rcx, r10
    and rcx, 0xFFFF
    mov [r8 + rcx], dl
    inc r10
    cmp r10, r11
    jb .gen

    mov dword [rel g_log_head], 70012

    ; the second dump is the whole ring. Pushed through the 16550 it costs about a
    ; minute of emulation, and what the test has to know is the exact byte
    ; sequence, which a checksum of all 65536 bytes answers as well as the wire
    ; does. The tap swaps the port for an FNV-1a 64 fold, the dump itself runs
    ; unchanged, and the two numbers below are what the test recomputes on its side
    call serial_tap_begin
    call serial_panic_dump
    call serial_tap_end

    lea rdi, [rel tag_hash]
    call serial_write
    mov rdi, [rel g_serial_tap_hash]
    call serial_write_hex
    lea rdi, [rel tag_count]
    call serial_write
    mov rdi, [rel g_serial_tap_bytes]
    call serial_write_dec
    lea rdi, [rel tag_nl]
    call serial_write

    mov rax, 0x600D18D0
    mov [rel demo_dump_magic], rax

    add rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    pop rbx
    pop rbp
    ret

section .rodata
dump_begin: db "F018-BEGIN", 13, 10, 0, 0, 0, 0
tag_hash:   db 13, 10, "F018-HASH ", 0
tag_count:  db 13, 10, "F018-COUNT ", 0
tag_nl:     db 13, 10, 0

section .data
demo_dump_magic: dq 0

section .note.GNU-stack noalloc noexec nowrite progbits