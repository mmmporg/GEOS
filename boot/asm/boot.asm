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
global boot_stack_top
boot_stack_bottom:
    resb BOOT_STACK_SIZE
boot_stack_top:

section .text
bits 32
extern build_page_tables
extern enable_long_mode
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

    ; keep the information block address in EDI for the next unit, F-003 build_page_tables
    mov edi, ebx

    ; FPU and SSE must be usable before any generated code can use them, MMX and SSE
    ; instructions are legal from here and faults stay precise
    call enable_sse

    ; the four level tables are ready but not yet active, CR3 takes them in F-004
    call build_page_tables

    ; paging on, Long Mode armed, execution continues in 64-bit code in the
    ; higher half: enable_long_mode does not return
    call enable_long_mode

.entry_done:
    ; deliberate halt: every later initialisation belongs to its own unit
    hlt
    jmp .entry_done

.no_multiboot2:
    ; unknown entry state, a fault is the only honest signal, a silent halt would lie
    xor eax, eax
    jmp eax

; F-002 enable_sse
; Turns the FPU on for real and opens the SSE exception path to the kernel, so that a
; bad SSE access raises #XM instead of being silently ignored or emulated.
; Called once, from 32-bit protected mode, before Long Mode.
enable_sse:
    ; clear EM, set MP and NE: no FPU emulation, a real FPU, numeric errors reported
    ; by exception and not by the legacy FERR pin
    mov eax, cr0
    and eax, ~(1 << 2)
    or  eax, (1 << 1) | (1 << 5)
    mov cr0, eax

    ; OSFXSR tells the CPU the kernel saves FPU and XMM state itself, OSXMMEXCPT
    ; makes unmasked SSE faults reach the IDT, both are required before any SSE use
    mov eax, cr4
    or  eax, (1 << 9) | (1 << 10)
    mov cr4, eax
    ret

section .note.GNU-stack noalloc noexec nowrite progbits
