; F-037 demo. Walks the MADT twice: once through the kernel's iterator, which is the
; unit under test, and once here, straight through the table, which is the control.
;
; Two things need proving and they are different. The iterator has to reach the same
; entries in the same order with the same contents -- otherwise the root table was
; resolved wrong or an offset was miscounted. And it has to *filter*: the table on a
; real machine carries types the kernel does not keep, so the control counts every
; entry and the number of callbacks has to be smaller by exactly those. Counting only
; the callbacks would pass just as well for an iterator that kept everything.

    global demo_madt_run
    global demo_madt_report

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
    extern acpi_madt_foreach
    extern acpi_madt_lapic_addr

%define DIRECT_MAP 0xFFFF800000000000

section .text
; void demo_madt_cb(const void *entry, void *user)
; The iterator's callback: sorts by type, and keeps the first of each kind it is
; interested in. Types 0, 1 and 2 are the only ones it can be called with.
demo_madt_cb:
    push rbx
    xor ebx, ebx
    mov bl, [rdi]

    inc qword [rel demo_madt_report + 0]        ; callbacks

    cmp bl, 0
    jne .not_lapic
    mov rax, [rel demo_madt_report + 8]         ; count 0
    inc rax
    mov [rel demo_madt_report + 8], rax
    cmp rax, 1
    jne .done
    movzx eax, byte [rdi + 3]                   ; apic_id
    mov [rel demo_madt_report + 16], rax
    mov eax, [rdi + 4]                          ; flags
    mov [rel demo_madt_report + 24], rax
    jmp .done

.not_lapic:
    cmp bl, 1
    jne .not_ioapic
    mov rax, [rel demo_madt_report + 32]        ; count 1
    inc rax
    mov [rel demo_madt_report + 32], rax
    cmp rax, 1
    jne .done
    movzx eax, byte [rdi + 2]                   ; unit id
    mov [rel demo_madt_report + 40], rax
    mov eax, [rdi + 4]                          ; window
    mov [rel demo_madt_report + 48], rax
    mov eax, [rdi + 8]                          ; gsi base
    mov [rel demo_madt_report + 56], rax
    jmp .done

.not_ioapic:
    cmp bl, 2
    jne .done
    mov rax, [rel demo_madt_report + 64]        ; count 2
    inc rax
    mov [rel demo_madt_report + 64], rax
    cmp rax, 1
    jne .done
    movzx eax, byte [rdi + 2]                   ; bus
    mov [rel demo_madt_report + 72], rax
    movzx eax, byte [rdi + 3]                   ; source line
    mov [rel demo_madt_report + 80], rax
    mov eax, [rdi + 4]                          ; the GSI it really is
    mov [rel demo_madt_report + 88], rax
    movzx eax, word [rdi + 8]                   ; polarity and trigger
    mov [rel demo_madt_report + 96], rax

.done:
    pop rbx
    ret

; The control: the same walk with no filter. Finds the table by signature in the root
; table the kernel resolved and counts every entry by type.
;
; The root table holds addresses; the signature lives at the address, not in the entry.
; The entry width is what the root table implies -- four bytes in an RSDT, eight in an
; XSDT -- so it is read at the width the kernel reported rather than assumed.
demo_madt_control:
    push rbx
    push r12
    push r13
    push r14
    push r15

    call acpi_root_table
    test rax, rax
    jz .out
    mov r12, rax
    call acpi_root_entries
    mov r13, rax
    call acpi_entry_size
    mov r14, rax

    xor r15, r15
.find:
    cmp r15, r13
    jae .out
    mov rax, r15
    imul rax, r14
    lea rax, [rax + r12 + 36]
    cmp r14, 8
    jne .read32
    mov rax, [rax]
    jmp .signature
.read32:
    mov eax, [rax]
.signature:
    test rax, rax
    jz .next
    mov ebx, [rax]
    cmp ebx, 0x43495041                         ; "APIC", little endian
    je .found
.next:
    inc r15
    jmp .find

.found:
    mov r12, rax
    mov r15d, [r12 + 4]                         ; length of the whole table
    mov dword [rel demo_madt_report + 104], r15d
    mov eax, [r12 + 36]                         ; the local unit address it names
    mov [rel demo_madt_report + 112], rax

    mov ebx, 44                                 ; entries start after the header
.walk:
    lea rax, [rbx + 2]
    cmp rax, r15
    ja .out
    movzx eax, byte [r12 + rbx + 1]             ; this entry's length
    test eax, eax
    jz .out
    movzx ecx, byte [r12 + rbx]                 ; this entry's type
    mov edx, ecx
    cmp ecx, 3
    jb .count
    cmp qword [rel demo_madt_report + 208], 0   ; the first type the iterator drops
    jne .count
    mov [rel demo_madt_report + 208], rdx
.count:
    and ecx, 15
    inc qword [rel demo_madt_report + 120]      ; every entry, whatever it is
    lea rdx, [rel demo_madt_report + 128]       ; [base + index*8] must stay relative:
    inc qword [rdx + rcx * 8]                   ; absolute would be a low address here
    add rbx, rax
    jmp .walk

.out:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

demo_madt_run:
    push rbp
    mov rbp, rsp

    mov edi, 0x3F8
    call serial_init

    xor edi, edi
    call cpu_local_init
    call gdt_init
    xor edi, edi
    call tss_init
    call idt_init

    call acpi_find_rsdp
    test rax, rax
    jz .print
    mov rdi, rax
    call acpi_parse_rsdp

    lea rdi, [rel demo_madt_cb]
    xor esi, esi
    call acpi_madt_foreach

    call acpi_madt_lapic_addr
    mov [rel demo_madt_report + 200], rax

    call demo_madt_control

.print:
    lea rdi, [rel msg_cb]
    call serial_write
    mov rdi, [rel demo_madt_report + 0]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_c0]
    call serial_write
    mov rdi, [rel demo_madt_report + 8]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_apic_id]
    call serial_write
    mov rdi, [rel demo_madt_report + 16]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_lapic_flags]
    call serial_write
    mov rdi, [rel demo_madt_report + 24]
    call serial_write_hex

    lea rdi, [rel msg_nl]
    call serial_write
    lea rdi, [rel msg_c1]
    call serial_write
    mov rdi, [rel demo_madt_report + 32]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_ioapic_id]
    call serial_write
    mov rdi, [rel demo_madt_report + 40]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_ioapic_addr]
    call serial_write
    mov rdi, [rel demo_madt_report + 48]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_ioapic_gsi]
    call serial_write
    mov rdi, [rel demo_madt_report + 56]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_c2]
    call serial_write
    mov rdi, [rel demo_madt_report + 64]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_iso_bus]
    call serial_write
    mov rdi, [rel demo_madt_report + 72]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_iso_src]
    call serial_write
    mov rdi, [rel demo_madt_report + 80]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_iso_gsi]
    call serial_write
    mov rdi, [rel demo_madt_report + 88]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_iso_flags]
    call serial_write
    mov rdi, [rel demo_madt_report + 96]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_madt_len]
    call serial_write
    mov rdi, [rel demo_madt_report + 104]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_madt_lapic]
    call serial_write
    mov rdi, [rel demo_madt_report + 112]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_raw]
    call serial_write
    mov rdi, [rel demo_madt_report + 120]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_raw0]
    call serial_write
    mov rdi, [rel demo_madt_report + 128]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_raw1]
    call serial_write
    mov rdi, [rel demo_madt_report + 136]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_raw2]
    call serial_write
    mov rdi, [rel demo_madt_report + 144]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_raw_other]
    call serial_write
    mov rdi, [rel demo_madt_report + 120]
    sub rdi, [rel demo_madt_report + 128]
    sub rdi, [rel demo_madt_report + 136]
    sub rdi, [rel demo_madt_report + 144]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    lea rdi, [rel msg_other_type]
    call serial_write
    mov rdi, [rel demo_madt_report + 208]
    call serial_write_hex
    lea rdi, [rel msg_nl]
    call serial_write

    pop rbp
    ret

section .rodata
msg_cb:       db "callbacks ", 0
msg_c0:       db "c0 ", 0
msg_apic_id:  db "apic_id ", 0
msg_lapic_flags: db "lapic_flags ", 0
msg_c1:       db "c1 ", 0
msg_ioapic_id: db "ioapic_id ", 0
msg_ioapic_addr: db "ioapic_addr ", 0
msg_ioapic_gsi: db "ioapic_gsi ", 0
msg_c2:       db "c2 ", 0
msg_iso_bus:  db "iso_bus ", 0
msg_iso_src:  db "iso_src ", 0
msg_iso_gsi:  db "iso_gsi ", 0
msg_iso_flags: db "iso_flags ", 0
msg_madt_len: db "madt_len ", 0
msg_madt_lapic: db "madt_lapic ", 0
msg_raw:      db "raw ", 0
msg_raw0:     db "raw0 ", 0
msg_raw1:     db "raw1 ", 0
msg_raw2:     db "raw2 ", 0
msg_raw_other: db "raw_other ", 0
msg_other_type: db "other_type ", 0
msg_nl:       db 0x0D, 0x0A, 0

section .data
align 8
demo_madt_report: times 40 dq 0

section .note.GNU-stack noalloc noexec nowrite progbits
