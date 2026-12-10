; GEOS descriptor table.
; F-005 load_gdt, the table used from Long Mode onwards, and the reload of every
; segment register from it.
; F-008 load_tr, plus the TSS the task register points at.

%include "boot/asm/gdt_selectors.inc"
%include "boot/asm/mem.inc"

; the table lives in .data and not in .rodata: F-008 writes the TSS descriptor
; into slots 5 and 6 at boot, and F-021 rebuilds the whole table in C. With
; CR0.WP set, a read only page would fault on that first store.
section .data
align 8
global gdt64
gdt64:
    ; index 0, null. The CPU rejects the whole table without it.
    dq 0x0000000000000000
    ; index 1 KERNEL_CS, ring 0 code, access 0x9a, granularity 0x20: L=1, so 64-bit
    dq 0x00A09A000000FFFF
    ; index 2 KERNEL_DS, ring 0 data, access 0x92, granularity 0xc0: G=1, D=1
    dq 0x00C092000000FFFF
    ; index 3 USER_DS, ring 3 data, access 0xf2, granularity 0xc0
    dq 0x00C0F2000000FFFF
    ; index 4 USER_CS, ring 3 code, access 0xfa, granularity 0x20: L=1
    dq 0x00A0FA000000FFFF
    ; index 5 and 6, the 16 byte TSS descriptor. Its base only exists at link
    ; time and NASM cannot shift a relocatable symbol, so the slot is written at
    ; boot by kernel_entry right before ltr. tss_init (F-022) owns the C version.
    dq 0x0000000000000000
    dq 0x0000000000000000
global gdt64_end
gdt64_end:

section .rodata
align 8
; six byte pointer, read by the 32-bit lgdt of enable_long_mode where a 64-bit
; base does not fit
global boot_gdt_pointer32
boot_gdt_pointer32:
    dw gdt64_end - gdt64 - 1
    dd gdt64

; ten byte descriptor, the gdtr_t layout of the reference sheet: limit then base,
; read by load_gdt once the code lives in the higher half
global boot_gdt_descriptor
boot_gdt_descriptor:
    dw gdt64_end - gdt64 - 1
    dq gdt64 + KERNEL_VIRT_BASE

section .data
; F-008 TSS, 104 bytes exactly. iopb_offset = 104 means there is no I/O bitmap,
; so in/out are refused to Ring 3 instead of being granted by a zeroed field that
; would point the bitmap at the start of the structure. rsp0 and the IST slots
; stay zero until tss_init (F-022) fills them per CPU.
align 16
global tss64
tss64:
    times 102 db 0
    dw 104

section .text
bits 64
global load_gdt
; void load_gdt(const gdtr_t *descriptor)
; RDI carries the descriptor, System V. No other register is touched, the caller
; keeps its own state across the reload.
load_gdt:
    lgdt [rdi]

    ; CS is only writable by a far transfer. The far return also revalidates the
    ; descriptor just loaded, so a wrong selector faults here and not later.
    lea rax, [rel .reloaded]
    push KERNEL_CS
    push rax
    retfq

.reloaded:
    ; the data segments are loaded one by one, a null or stale base would make
    ; every later memory access wrong without any fault.
    ;
    ; FS and GS are deliberately not touched. In 64-bit mode their bases come
    ; from IA32_FS_BASE and IA32_GS_BASE, but loading the selector still rewrites
    ; the hidden base from the descriptor, which is zero: one "mov gs, ax" here
    ; and the per-CPU block of F-019 is gone, silently, for every later syscall.
    ; The reference sheet asks for DS/ES/SS and that is what this reloads.
    mov ax, KERNEL_DS
    mov ds, ax
    mov es, ax
    mov ss, ax
    ret

global load_tr
; void load_tr(void)
; F-008. ltr is only legal at CPL 0 and needs a present descriptor of type 0x9
; already in the slots the selector names, so a mismatch faults here, at boot,
; instead of on the first Ring 3 entry.
load_tr:
    mov ax, TSS_SEL
    ltr ax
    ret

section .note.GNU-stack noalloc noexec nowrite progbits