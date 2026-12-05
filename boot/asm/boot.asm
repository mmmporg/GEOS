; GEOS boot entry.
; F-001 _start, 32-bit protected mode entry handed over by GRUB2 with a multiboot2
; information block whose physical address is in EBX.

MB2_BOOT_MAGIC equ 0x36D76289
PIC1_DATA      equ 0x21
PIC2_DATA      equ 0xA1
BOOT_STACK_SIZE equ 16384

; multiboot2 header, consumed by GRUB2 before any instruction of _start runs
section .multiboot
align 8
mb2_header_start:
    dd 0xE85250D6                                       ; multiboot2 magic
    dd 0                                                ; architecture i386, protected mode
    dd mb2_header_end - mb2_header_start                ; header size
    dd 0x100000000 - (0xE85250D6 + (mb2_header_end - mb2_header_start))
align 8
    dw 0                                                ; end tag
    dw 0
    dd 8
mb2_header_end:

; temporary boot stack, the stack GRUB2 leaves behind is not owned by the kernel
section .bss
align 16
boot_stack_bottom:
    resb BOOT_STACK_SIZE
boot_stack_top:

section .text
bits 32
global _start
_start:
    ; close the interrupt gate and fix the string direction before any memory access
    cli
    cld

    ; a magic other than 0x36D76289 means no usable information block, nothing else is safe
    cmp eax, MB2_BOOT_MAGIC
    jne .no_multiboot2

    ; mask every line of the legacy 8259 pair, the IOAPIC owns the vectors from now on
    mov al, 0xFF
    out PIC2_DATA, al
    out PIC1_DATA, al

    ; switch to the owned stack, 16-byte aligned as the System V convention requires
    mov esp, boot_stack_top
    mov ebp, esp

    ; keep the information block address in EDI for the next unit, F-002 enable_sse
    mov edi, ebx

.entry_done:
    ; deliberate halt: F-001 stops here, every later initialisation is out of its contract
    hlt
    jmp .entry_done

.no_multiboot2:
    ; unknown entry state, a fault is the only honest signal, a silent halt would lie
    xor eax, eax
    jmp eax

section .note.GNU-stack noalloc noexec nowrite progbits