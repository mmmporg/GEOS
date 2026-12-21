; Test build only, never part of a real image.
; serial_init is idempotent by a guard on the state it keeps, and the only way to
; exercise that guard is to call it again. Two calls here, then the boot path
; calls it a third time from kernel_main: the frame format must survive all
; three, which the unit test reads back from the LCR through the monitor.

bits 64
default rel

global demo_serial_run
extern serial_init

section .data
align 8
demo_serial_magic: dq 0

section .text
demo_serial_run:
    sub rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    mov edi, 0x3F8
    call serial_init
    mov edi, 0x3F8
    call serial_init

    mov rax, 0x600D5E12
    mov [demo_serial_magic], rax
    add rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    ret

section .note.GNU-stack noalloc noexec nowrite progbits