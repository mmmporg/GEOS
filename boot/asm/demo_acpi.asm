; F-036 demo. Finds the root pointer the firmware left, validates it, and reads the
; root table it names.
;
; Two things are shown and they are different in kind. The first is that a real
; pointer is found on a real machine and accepted: address, revision, root table,
; entry count. The second is that the checks are checks and not decoration: the same
; call on an address that holds no pointer is refused with the error the contract
; names, so an accepting parser is distinguishable from one that returns success
; unconditionally.

%include "boot/asm/mem.inc"

    global demo_acpi_run
    global demo_acpi_report

    extern serial_init
    extern serial_write
    extern serial_write_hex
    extern cpu_local_init
    extern gdt_init
    extern tss_init
    extern idt_init
    extern acpi_find_rsdp
    extern acpi_parse_rsdp
    extern acpi_root_table
    extern acpi_root_entries
    extern acpi_entry_size
    extern acpi_revision
    extern acpi_uses_xsdt

section .text
demo_acpi_run:
    push rbp
    mov rbp, rsp
    push rbx
    sub rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8

    mov edi, 0x3F8
    call serial_init

    ; the tables are read through pages the boot tables mapped, but a fault on a
    ; firmware address is exactly the case an IDT exists for
    xor edi, edi
    call cpu_local_init
    call gdt_init
    xor edi, edi
    call tss_init
    call idt_init

    call acpi_find_rsdp
    mov [rel demo_acpi_report + 0], rax

    ; the finder validated what it found; this is the same call made again so that
    ; its status is the one reported rather than inferred
    mov rdi, rax
    call acpi_parse_rsdp
    movsxd rax, eax
    mov [rel demo_acpi_report + 8], rax

    call acpi_revision
    mov [rel demo_acpi_report + 16], rax
    call acpi_uses_xsdt
    mov [rel demo_acpi_report + 24], rax
    call acpi_root_table
    mov [rel demo_acpi_report + 32], rax
    call acpi_root_entries
    mov [rel demo_acpi_report + 40], rax
    call acpi_entry_size
    mov [rel demo_acpi_report + 48], rax

    ; and the refusal: nothing at zero
    xor edi, edi
    call acpi_parse_rsdp
    movsxd rax, eax
    mov [rel demo_acpi_report + 56], rax

    ; ---- a revision 2 pointer, built here ----
    ; The machine under QEMU reports revision 0, so the XSDT branch above is never
    ; taken and would go out of this unit untested. This builds a pointer of the
    ; shape revision 2 defines -- extended sum, 64-bit root, a root table with one
    ; entry -- and the parser has to choose the XSDT, count one entry at eight bytes
    ; each, and read the root address as 64 bits. The 32-bit address carried in the
    ; same structure points at nothing and must be ignored.
    xor eax, eax
    mov rcx, 36
    lea rdi, [rel fake_rsdp]
    rep stosb
    mov rcx, 44
    lea rdi, [rel fake_xsdt]
    rep stosb

    lea rdi, [rel fake_rsdp]
    mov byte [rdi + 0], 'R'
    mov byte [rdi + 1], 'S'
    mov byte [rdi + 2], 'D'
    mov byte [rdi + 3], ' '
    mov byte [rdi + 4], 'P'
    mov byte [rdi + 5], 'T'
    mov byte [rdi + 6], 'R'
    mov byte [rdi + 7], ' '
    mov byte [rdi + 15], 2          ; revision: everything below is 2.0 shape
    mov dword [rdi + 20], 36        ; length of the pointer itself
    mov rax, fake_xsdt              ; the structure records physical addresses, and
    mov rcx, KERNEL_VIRT_BASE       ; every symbol here is a window address now
    sub rax, rcx
    mov [rdi + 24], rax             ; the 64-bit root table
    mov dword [rdi + 16], 0x0BAD0000 ; a 32-bit root that must not be chosen

    mov rsi, 20
    call acpi_demo_sum
    neg eax
    and eax, 0xFF
    mov [rdi + 8], al               ; 1.0 checksum over the first twenty bytes

    mov rsi, 36
    call acpi_demo_sum
    neg eax
    and eax, 0xFF
    mov [rdi + 32], al              ; extended checksum over the whole structure

    lea rdi, [rel fake_xsdt]
    mov byte [rdi + 0], 'X'
    mov byte [rdi + 1], 'S'
    mov byte [rdi + 2], 'D'
    mov byte [rdi + 3], 'T'
    mov dword [rdi + 4], 44         ; header plus one eight-byte entry
    mov byte [rdi + 8], 1
    mov rsi, 44
    call acpi_demo_sum
    neg eax
    and eax, 0xFF
    mov [rdi + 9], al

    mov rdi, fake_rsdp              ; the parser takes a physical address: the image
    mov rcx, KERNEL_VIRT_BASE       ; is linked in the window, so the symbol minus
    sub rdi, rcx                    ; that base is where the bytes really are
    call acpi_parse_rsdp
    movsxd rax, eax
    mov [rel demo_acpi_report + 64], rax

    call acpi_revision
    mov [rel demo_acpi_report + 72], rax
    call acpi_uses_xsdt
    mov [rel demo_acpi_report + 80], rax
    call acpi_root_table
    mov [rel demo_acpi_report + 88], rax
    call acpi_root_entries
    mov [rel demo_acpi_report + 96], rax
    call acpi_entry_size
    mov [rel demo_acpi_report + 104], rax
    mov rax, fake_xsdt
    mov rcx, KERNEL_VIRT_BASE
    sub rax, rcx
    mov [rel demo_acpi_report + 112], rax

    ; ---- and the two sums are both load bearing ----
    ; Breaking one byte of a checksum and expecting acceptance is the only way to know
    ; a check runs at all. The 1.0 sum is broken first, then repaired; then the
    ; extended sum alone is broken, which the 1.0 sum cannot catch because it stops
    ; at byte twenty.
    xor byte [rel fake_rsdp + 8], 0xFF
    mov rdi, fake_rsdp
    mov rcx, KERNEL_VIRT_BASE
    sub rdi, rcx
    call acpi_parse_rsdp
    movsxd rax, eax
    mov [rel demo_acpi_report + 120], rax
    xor byte [rel fake_rsdp + 8], 0xFF

    xor byte [rel fake_rsdp + 32], 0xFF
    mov rdi, fake_rsdp
    mov rcx, KERNEL_VIRT_BASE
    sub rdi, rcx
    call acpi_parse_rsdp
    movsxd rax, eax
    mov [rel demo_acpi_report + 128], rax

    lea rdi, [rel msg_rsdp]
    call serial_write
    mov rdi, [rel demo_acpi_report + 0]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_status]
    call serial_write
    mov rdi, [rel demo_acpi_report + 8]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_revision]
    call serial_write
    mov rdi, [rel demo_acpi_report + 16]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_xsdt]
    call serial_write
    mov rdi, [rel demo_acpi_report + 24]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_root]
    call serial_write
    mov rdi, [rel demo_acpi_report + 32]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_entries]
    call serial_write
    mov rdi, [rel demo_acpi_report + 40]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_esize]
    call serial_write
    mov rdi, [rel demo_acpi_report + 48]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_refused]
    call serial_write
    mov rdi, [rel demo_acpi_report + 56]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_synth]
    call serial_write
    mov rdi, [rel demo_acpi_report + 64]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_synth_rev]
    call serial_write
    mov rdi, [rel demo_acpi_report + 72]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_synth_xsdt]
    call serial_write
    mov rdi, [rel demo_acpi_report + 80]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_synth_root]
    call serial_write
    mov rdi, [rel demo_acpi_report + 88]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_synth_entries]
    call serial_write
    mov rdi, [rel demo_acpi_report + 96]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_synth_esize]
    call serial_write
    mov rdi, [rel demo_acpi_report + 104]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_bad_v1]
    call serial_write
    mov rdi, [rel demo_acpi_report + 120]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_bad_ext]
    call serial_write
    mov rdi, [rel demo_acpi_report + 128]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_synth_want]
    call serial_write
    mov rdi, [rel demo_acpi_report + 112]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    add rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    pop rbx
    pop rbp
    ret

; sum of `rsi` bytes at `rdi`, folded to eight bits; rdi is preserved
acpi_demo_sum:
    xor eax, eax
    xor ecx, ecx
.loop:
    cmp rcx, rsi
    jae .done
    movzx edx, byte [rdi + rcx]
    add eax, edx
    inc rcx
    jmp .loop
.done:
    and eax, 0xFF
    ret

section .rodata
msg_rsdp:    db "rsdp ", 0
msg_status:  db "status ", 0
msg_revision: db "revision ", 0
msg_xsdt:    db "xsdt ", 0
msg_root:    db "root ", 0
msg_entries: db "entries ", 0
msg_esize:   db "esize ", 0
msg_refused: db "refused ", 0
msg_synth:    db "synth_status ", 0
msg_synth_rev: db "synth_revision ", 0
msg_synth_xsdt: db "synth_xsdt ", 0
msg_synth_root: db "synth_root ", 0
msg_synth_entries: db "synth_entries ", 0
msg_synth_esize: db "synth_esize ", 0
msg_synth_want: db "synth_want ", 0
msg_bad_v1:   db "bad_v1 ", 0
msg_bad_ext:  db "bad_ext ", 0
msg_nl:      db 0x0D, 0x0A, 0

section .data
align 8
demo_acpi_report: dq 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0

section .bss
align 64
fake_rsdp: resb 64
fake_xsdt: resb 64

section .note.GNU-stack noalloc noexec nowrite progbits
