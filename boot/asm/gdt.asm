; GEOS descriptor table.
; F-005 load_gdt, the table used from Long Mode onwards, and the reload of every
; segment register from it.
; F-008 load_tr, plus the TSS the task register points at.

%include "boot/asm/gdt_selectors.inc"
%include "boot/asm/mem.inc"

; The five shared descriptors, emitted twice. The kernel runs on gdt64, which the link
; places in the window and which is therefore unreachable by its physical address; the
; 32-bit half of the boot loads a table before paging exists, when the only address that
; means anything is the physical one, so it gets its own copy in a .boot section, linked
; at its load address. Same bytes, same selectors, same indices: the far transfer into
; long mode works with either, and kernel_entry reloads gdt64 right after.
%macro GDT_SHARED_ENTRIES 0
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
%endmacro

; the table lives in .data and not in .rodata: F-008 writes the TSS descriptor
; into slots 5 and 6 at boot, and F-021 rebuilds the whole table in C. With
; CR0.WP set, a read only page would fault on that first store.
section .data
align 8
global gdt64
gdt64:
    GDT_SHARED_ENTRIES
    ; index 5 and 6, the 16 byte TSS descriptor. Its base only exists at link
    ; time and NASM cannot shift a relocatable symbol, so the slot is written at
    ; boot by kernel_entry right before ltr. tss_init (F-022) owns the C version.
    dq 0x0000000000000000
    dq 0x0000000000000000
global gdt64_end
gdt64_end:

; the copy the 32-bit boot path loads, physical address only
section .boot.data
align 8
global boot_gdt32
boot_gdt32:
    GDT_SHARED_ENTRIES
global boot_gdt32_end
boot_gdt32_end:

section .boot.rodata
align 8
; six byte pointer, read by the 32-bit lgdt of enable_long_mode where a 64-bit
; base does not fit. It names the low copy, which is the table the 32-bit code can
; address at all
global boot_gdt_pointer32
boot_gdt_pointer32:
    dw boot_gdt32_end - boot_gdt32 - 1
    dd boot_gdt32

section .rodata
align 8
; ten byte descriptor, the gdtr_t layout of the reference sheet: limit then base,
; read by load_gdt once the code lives in the higher half, so the base is the window
; address the link gave gdt64
global boot_gdt_descriptor
boot_gdt_descriptor:
    dw gdt64_end - gdt64 - 1
    dq gdt64

; F-022 owns the TSS now: the 104-byte structure per CPU lives in gdt_tss.c, and
; the descriptor is written there through the field layout of section 2.1. The
; boot path still needs the symbol, because it writes the CPU 0 descriptor before
; any C runs and then loads the task register.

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