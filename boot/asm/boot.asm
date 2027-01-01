; GEOS boot entry.
; F-001 _start, 32-bit protected mode entry handed over by GRUB2 with a multiboot2
; information block whose physical address is in EBX.

MB2_BOOT_MAGIC equ 0x36D76289

; Where the information block is copied, and how much of it. GRUB2 places the block
; after the bytes it loaded, which for this image is inside the kernel's own .bss:
; boot_stack, the page tables of F-003 and the log ring all live there, so the block
; is overwritten before any kernel code could read it. Copying it to conventional
; memory, before anything writes anywhere, is what makes the pointer usable.
; 448 KiB is free, below the EBDA and above everything the kernel owns; 8 KiB covers
; a block with a dozen tags and two module names.
MB2_COPY_PHYS equ 0x70000
MB2_COPY_MAX  equ 8192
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
%ifdef FB_DEMO
%define FB_MODE_REQUEST
%endif
%ifdef CONSOLE_DEMO
%define FB_MODE_REQUEST
%endif
%ifdef BOOT_SCREEN
%define FB_MODE_REQUEST
%endif
%ifdef CONSOLE_PANIC_DEMO
%define FB_MODE_REQUEST
%endif
%ifdef FB_MODE_REQUEST
; Optional header tag type 5, the framebuffer request: 1024x768 at 32 bits. Without it GRUB2
; never enters a graphics mode and never emits tag type 8, so the framebuffer unit would have
; nothing to read -- and that is exactly the state of every other image here, which is why the
; request is behind a demo switch instead of being always on. Flags bit 0 clear means optional:
; a machine whose firmware cannot set the mode still boots, in text mode, and the kernel answers
; GEO_E_NODEV instead of failing the boot.
align 8
    dw 5                                                ; framebuffer tag
    dw 0                                                ; optional, not required
    dd 20                                               ; size of this tag
    dd 1024                                             ; width
    dd 768                                              ; height
    dd 32                                               ; depth
%endif
align 8
    dw 0                                                ; end tag
    dw 0
    dd 8
mb2_header_end:

; temporary boot stack, the stack GRUB2 leaves behind is not owned by the kernel.
; It is in a .boot section because _start uses it before paging: the only address that
; exists then is the physical one, and the .boot sections are linked at it.
section .boot.bss
align 16
global boot_stack_top
boot_stack_bottom:
    resb BOOT_STACK_SIZE
boot_stack_top:

section .boot.text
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

    ; The block is copied before the tables are built, because building them is the
    ; first thing that writes over it. Only the header is trusted here: a size that
    ; does not fit the copy window is left alone, and the unit that reads the block
    ; rejects it with a status code instead of this entry point faulting on it.
    mov esi, ebx
    mov ecx, [esi]                                      ; total_size
    cmp ecx, MB2_COPY_MAX
    jbe .mb2_copy
    xor ecx, ecx
.mb2_copy:
    mov edi, MB2_COPY_PHYS
    shr ecx, 2                                          ; dwords, the block is 4 byte aligned
    rep movsd
    mov eax, [ebx]                                      ; the header, always, size or not
    mov [MB2_COPY_PHYS], eax

    ; FPU and SSE must be usable before any generated code can use them, MMX and SSE
    ; instructions are legal from here and faults stay precise
    call enable_sse

    ; the four level tables are ready but not yet active, CR3 takes them in F-004
    call build_page_tables

    ; build_page_tables walks the tables with EDI as its cursor, and EDI is what
    ; kernel_entry expects as its argument, so it is set again from the copy rather
    ; than carried across the call
    mov edi, MB2_COPY_PHYS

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
