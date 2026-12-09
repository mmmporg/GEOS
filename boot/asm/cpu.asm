; GEOS CPU control registers.
; F-012 read_cr3 / write_cr3. CR3 is the only register the memory subsystem needs
; to touch from outside: it names the root of the translation tree, and with PCID
; enabled its low twelve bits also carry the address space tag.

CR3_PCID_MASK equ 0x0FFF
CR3_ADDR_MASK equ 0x000FFFFFFFFFF000
CR3_PCD       equ 1 << 4
CR3_PWT       equ 1 << 3

section .text
bits 64

global read_cr3
; uint64_t read_cr3(void)
; Returns CR3 exactly as the CPU holds it, tag and PCD/PWT bits included. Masking
; is the caller's business: vmm_switch (F-054) is the only code allowed to build a
; value, and it needs to read the current one back to preserve the global bits.
read_cr3:
    mov rax, cr3
    ret

global write_cr3
; void write_cr3(uint64_t value)
; Value is taken verbatim. Two consequences worth stating: writing a CR3 whose
; bits 11:0 are non zero without CR4.PCIDE raises #GP, and any write that changes
; the value flushes the non global TLB entries, which is why F-013 does not have
; to do it twice.
write_cr3:
    mov cr3, rdi
    ret

section .note.GNU-stack noalloc noexec nowrite progbits