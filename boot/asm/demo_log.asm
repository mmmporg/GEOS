; F-039 demo. Writes into the trace ring and dumps it.
;
; The ring has existed since the storage was declared, and serial_panic_dump has been
; able to read it since F-018, but until now nothing ever put a byte in it: the dump
; printed an empty ring in every panic and that was the honest state. This demo is the
; two halves meeting, and it is the only test of the dump that can exist.
;
; The second half fills the ring exactly once more than it can hold. That is the case
; the whole design is about: the oldest bytes have to disappear, the newest have to be
; the ones dumped, and the head has to keep counting rather than restart.

    global demo_log_run
    global demo_log_report

    extern serial_init
    extern serial_write
    extern serial_write_hex
    extern serial_write_dec
    extern serial_tap_begin
    extern serial_tap_end
    extern g_serial_tap_hash
    extern g_serial_tap_bytes
    extern log_push
    extern serial_panic_dump

section .text
demo_log_run:
    push rbp
    mov rbp, rsp

    mov edi, 0x3F8
    call serial_init

    ; ---- first: two short lines, nothing wrapped ----
    lea rdi, [rel line_one]
    call log_push
    mov [rel demo_log_report + 8], rax          ; bytes written by the first call

    lea rdi, [rel line_two]
    call log_push
    add [rel demo_log_report + 16], rax

    mov rdi, [rel g_log_head_dummy]             ; silence nothing; head is read below
    extern g_log_head
    mov rdi, [rel g_log_head]
    mov [rel demo_log_report + 0], rdi          ; head after the two lines

    lea rdi, [rel msg_dump1]
    call serial_write
    call serial_panic_dump
    lea rdi, [rel msg_end1]
    call serial_write

    ; ---- then: exactly one ring's worth, so everything older is gone ----
    lea rdi, [rel filler]
    call log_push
    mov [rel demo_log_report + 24], rax         ; bytes written by the filler

    mov rdi, [rel g_log_head]
    mov [rel demo_log_report + 32], rdi

    lea rdi, [rel msg_dump2]
    call serial_write
    ; the second dump is one full ring, 64 KiB, which costs a minute through the
    ; emulated UART. The tap folds the bytes into an FNV-1a 64 instead, and the
    ; test recomputes the same fold over the 65536 W's it asked for: the dump
    ; still runs unchanged, only its destination is not the wire
    call serial_tap_begin
    call serial_panic_dump
    call serial_tap_end
    lea rdi, [rel msg_end2]
    call serial_write

    ; the numbers come after the dumps so that the two are separable on the wire
    lea rdi, [rel msg_head1]
    call serial_write
    mov rdi, [rel demo_log_report + 0]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_wrote1]
    call serial_write
    mov rdi, [rel demo_log_report + 8]
    add rdi, [rel demo_log_report + 16]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_wrote2]
    call serial_write
    mov rdi, [rel demo_log_report + 24]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_head2]
    call serial_write
    mov rdi, [rel demo_log_report + 32]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    ; what the second dump produced, and how many bytes it produced it from
    lea rdi, [rel msg_hash2]
    call serial_write
    mov rdi, [rel g_serial_tap_hash]
    call serial_write_hex
    lea rdi, [rel msg_count2]
    call serial_write
    mov rdi, [rel g_serial_tap_bytes]
    call serial_write_dec
    lea rdi, [rel msg_nl]
    call serial_write

    ; the last line on the wire, so the harness can stop waiting for a timeout
    lea rdi, [rel msg_done]
    call serial_write

    pop rbp
    ret

section .rodata
line_one:   db "first line", 0x0D, 0x0A, 0
line_two:   db "second line", 0x0D, 0x0A, 0
msg_dump1:  db "== dump1 ==", 0x0D, 0x0A, 0
msg_end1:   db "== end1 ==", 0x0D, 0x0A, 0
msg_dump2:  db "== dump2 ==", 0x0D, 0x0A, 0
msg_end2:   db 0x0D, 0x0A, "== end2 ==", 0x0D, 0x0A, 0
msg_head1:  db "head1 ", 0
msg_wrote1: db "wrote1 ", 0
msg_wrote2: db "wrote2 ", 0
msg_head2:  db "head2 ", 0
msg_hash2:  db "hash2 ", 0
msg_count2: db 0x0D, 0x0A, "count2 ", 0
msg_done:   db "F039-DONE", 0x0D, 0x0A, 0
msg_nl:     db 0x0D, 0x0A, 0

; exactly LOG_RING_SIZE bytes, and no terminator inside them
filler: times 65536 db 'W'
        db 0

section .data
align 8
demo_log_report: times 8 dq 0
g_log_head_dummy: dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
