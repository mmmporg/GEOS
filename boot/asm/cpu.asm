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

global read_tsc
; uint64_t read_tsc(void)
; F-032. rdtsc is not serialising, so a caller that needs the value ordered against
; a preceding store uses a barrier around it; the deadline path does not, because a
; deadline is absolute and being a few cycles out changes nothing.
read_tsc:
    rdtsc
    shl rdx, 32
    or  rax, rdx
    ret

global read_cr2
; uint64_t read_cr2(void)
; F-029 needs it and nothing else does yet: CR2 holds the linear address of the last
; page fault, written by the processor at the moment the fault is raised. It is
; read in the panic path, where the frame already holds the vector and this
; register says which address was not there.
read_cr2:
    mov rax, cr2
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

; F-013 flush_tlb
; INVPCID needs both CR4.PCIDE and the CPUID feature bit, and the pair is checked
; in that order: PCIDE is a register read, CPUID costs hundreds of cycles, so the
; feature bit is resolved once and kept. 0 means unknown, 1 supported, 2 absent.

section .bss
align 4
tlb_invpcid_support: resb 1

section .text
bits 64

global flush_tlb
; void flush_tlb(uint16_t asid)
; Invalidate every translation of one address space. With PCIDE the tag is part of
; CR3, so a single-context INVPCID touches exactly that space and leaves the others
; alone; without it there is no tag to name, and reloading CR3 is both the correct
; and the only answer. Reloading CR3 keeps global entries, which is what the kernel
; window wants.
flush_tlb:
    and edi, 0x0FFF                     ; PCID is twelve bits

    mov rax, cr4
    bt rax, 17                          ; CR4.PCIDE
    jnc .reload

    cmp byte [rel tlb_invpcid_support], 0
    jne .known
    call .detect
.known:
    cmp byte [rel tlb_invpcid_support], 1
    jne .reload

    ; descriptor in the frame, PCID then linear address, zero means the whole space
    sub rsp, 16
    mov qword [rsp], rdi
    mov qword [rsp + 8], 0
    mov eax, 1                          ; 1 = single context
    invpcid rax, [rsp]
    add rsp, 16
    ret

.reload:
    ; a write of CR3 with a value that differs only in the tag still drops the non
    ; global entries of the old tag, so reading and writing back is enough
    mov rax, cr3
    mov cr3, rax
    ret

.detect:
    ; CPUID.07H:EBX[10], and only if leaf 7 exists at all
    push rbx
    xor eax, eax
    cpuid
    cmp eax, 7
    jb .absent

    mov eax, 7
    xor ecx, ecx
    cpuid
    bt ebx, 10
    jnc .absent

    mov byte [rel tlb_invpcid_support], 1
    pop rbx
    ret

.absent:
    mov byte [rel tlb_invpcid_support], 2
    pop rbx
    ret

; F-019 msr_read / msr_write.
; Model specific registers are 64 bits wide but the instructions are not: rdmsr
; leaves the low half in EAX and the high half in EDX, wrmsr expects the same
; split. Both are privileged and both are serialising enough for a boot path that
; is not in a hurry.

global msr_read
; uint64_t msr_read(uint32_t msr)
msr_read:
    mov ecx, edi
    rdmsr
    shl rdx, 32
    or rax, rdx
    ret

global msr_write
; void msr_write(uint32_t msr, uint64_t value)
msr_write:
    mov ecx, edi
    mov rax, rsi
    mov rdx, rsi
    shr rdx, 32
    wrmsr
    ret

section .note.GNU-stack noalloc noexec nowrite progbits