; GEOS CR3 harness, test scaffolding only, never part of a real image.
; F-012 has nothing that needs a second address space yet: vmm_switch is F-054.
; The harness only proves that the two accessors really reach the hardware, by
; toggling CR3.PCD and reading the result back, then restoring the original value.
; Unlike the other harnesses this one returns, so kernel_entry keeps going.

%ifdef CR3_DEMO

global demo_cr3_run
global cr3_before
global cr3_tagged
global cr3_restored
global cr3_magic

extern read_cr3
extern write_cr3

CR3_PCD   equ 1 << 4
CR3_MAGIC equ 0x600DC213

section .bss
align 8
cr3_before:   resq 1
cr3_tagged:   resq 1
cr3_restored: resq 1
cr3_magic:    resq 1

section .text
bits 64
demo_cr3_run:
    sub rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    ; exactly what the CPU holds, before anything is touched
    call read_cr3
    mov [rel cr3_before], rax

    ; PCD is the one bit of CR3 that can be flipped without PCIDE and without
    ; changing which tree is walked, so it is a safe probe
    mov rdx, rax
    or rdx, CR3_PCD
    mov rdi, rdx
    call write_cr3

    ; a real load is the only way this can report the bit back
    call read_cr3
    mov [rel cr3_tagged], rax

    ; put the machine back the way it was found
    mov rdi, [rel cr3_before]
    call write_cr3
    call read_cr3
    mov [rel cr3_restored], rax

    ; only claim success if the tag is really present and really gone
    mov rdx, [rel cr3_before]
    or rdx, CR3_PCD
    cmp rdx, [rel cr3_tagged]
    jne .done

    mov rdx, [rel cr3_before]
    cmp rdx, [rel cr3_restored]
    jne .done

    mov qword [rel cr3_magic], CR3_MAGIC
.done:
    add rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    ret

%endif

section .note.GNU-stack noalloc noexec nowrite progbits