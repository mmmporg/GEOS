; GEOS TLB harness, test scaffolding only, never part of a real image.
; F-013 is testable without a second address space, and this is the only way to
; test it for real: keep a translation warm in the TLB, change the page directory
; entry underneath it, then read the same address twice, once before and once after
; flush_tlb. A stale first read and a correct second read together prove that the
; flush is what moved the mapping, not the write to the table.
; The harness returns, kernel_entry keeps going.

%ifdef TLB_DEMO

global demo_tlb_run
global tlb_stale_read
global tlb_pre_flush_read
global tlb_post_flush_read
global tlb_restored_read
global tlb_magic

extern flush_tlb
extern boot_pd_identity

PROBE_ADDR     equ 0x10000F00            ; inside the 2 MiB frame of PDE 128
PROBE_SHADOW   equ 0x10200F00            ; same offset, next 2 MiB frame
PROBE_PDE      equ 128 * 8
V1             equ 0x1111AAAA5555BBBB
V2             equ 0x2222CCCC3333DDDD
TLB_MAGIC      equ 0x600D7B13

section .bss
align 8
tlb_stale_read:     resq 1
tlb_pre_flush_read: resq 1
tlb_post_flush_read: resq 1
tlb_restored_read:  resq 1
tlb_magic:          resq 1
tlb_pde_saved:      resq 1

section .text
bits 64
demo_tlb_run:
    sub rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    ; two distinct words in two distinct physical frames, probed through the same
    ; virtual address depending on which frame the PDE points at
    mov rax, V1
    mov [PROBE_ADDR], rax
    mov rax, V2
    mov [PROBE_SHADOW], rax

    ; this read is what plants the translation in the TLB
    mov rax, [PROBE_ADDR]
    mov [rel tlb_stale_read], rax

    ; the entry is rewritten in place, only the frame changes, the flags stay
    lea rdx, [rel boot_pd_identity]
    mov rcx, [rdx + PROBE_PDE]
    mov [rel tlb_pde_saved], rcx
    and rcx, 0xFFF
    mov rax, 0x10200000
    or rax, rcx
    mov [rdx + PROBE_PDE], rax

    ; no flush yet: the CPU must still answer from its cache, that is the point
    mov rax, [PROBE_ADDR]
    mov [rel tlb_pre_flush_read], rax

    xor edi, edi
    call flush_tlb

    ; and now the walk has to happen again, so the second frame shows through
    mov rax, [PROBE_ADDR]
    mov [rel tlb_post_flush_read], rax

    ; everything back the way it was found
    lea rdx, [rel boot_pd_identity]
    mov rax, [rel tlb_pde_saved]
    mov [rdx + PROBE_PDE], rax
    xor edi, edi
    call flush_tlb

    mov rax, [PROBE_ADDR]
    mov [rel tlb_restored_read], rax

    ; the magic only lands if all four reads behaved
    mov rdx, V1
    cmp [rel tlb_stale_read], rdx
    jne .done
    cmp [rel tlb_pre_flush_read], rdx
    jne .done
    mov rdx, V2
    cmp [rel tlb_post_flush_read], rdx
    jne .done
    mov rdx, V1
    cmp [rel tlb_restored_read], rdx
    jne .done
    mov qword [rel tlb_magic], TLB_MAGIC

.done:
    add rsp, 8        ; rsp must be 16-byte aligned at every call: the ABI sets it at entry + 8
    ret

%endif

section .note.GNU-stack noalloc noexec nowrite progbits