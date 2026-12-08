; GEOS privilege transition.
; F-009 enter_ring3_iretq, the only way down to Ring 3. iretq is the only
; instruction that can lower the privilege level and reload CS in one step; a far
; return or a jump cannot, so every later entry to user space ends up here.

%include "boot/asm/gdt_selectors.inc"

; the frame iretq expects, from the lowest address: RIP, CS, RFLAGS, RSP, SS
USER_RFLAGS equ 0x202                   ; IF=1, IOPL=0, reserved bit 1 set

section .text
bits 64
global enter_ring3_iretq
; void enter_ring3_iretq(uint64_t entry, uint64_t user_rsp)
; RDI carries the user entry point, RSI the user stack top, System V. Never
; returns: the kernel frame is abandoned with the segment registers it had.
enter_ring3_iretq:
    ; SS and CS are pushed with RPL 3: a selector without it is refused by the
    ; CPU at the iretq itself (#GP), which is exactly the failure we want early
    push USER_DS | RPL_USER
    push rsi
    push USER_RFLAGS
    push USER_CS | RPL_USER
    push rdi

    ; from Ring 3, GS must not expose the kernel base. Both GS bases are still
    ; zero here, so the swap is a no-op until cpu_local_init (F-019) gives them a
    ; meaning; doing it now keeps the eventual convention in one place.
    swapgs

    ; all five slots are already on the stack, so the transfer is atomic from the
    ; caller point of view: either Ring 3 runs or the CPU faults here
    iretq

section .note.GNU-stack noalloc noexec nowrite progbits