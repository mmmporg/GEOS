/* F-056, F-057 and the recovery entry they share. The contract is in uaccess.h; what
 * follows is how the copy is made recoverable and what the two error codes mean.
 *
 * The copy is one REP MOVSB, and that is a decision rather than a shortcut. A fault can
 * only be recovered if the page fault path knows where the faulting instruction came
 * from, and a loop written in C gives one such address per iteration, per optimisation
 * level, per compiler version. One instruction gives one window: RIP stays on the REP
 * while it repeats, so every byte it fails on is the same address, and the window is as
 * wide as the instruction. How the bytes are actually moved -- MOVSB or a vectorised
 * block -- is an optimisation this unit does not need and would pay for with a table it
 * cannot check.
 *
 * Register map of the entry point, System V: RDI dst, RSI src, RDX len, and REP wants
 * RSI, RDI, RCX. So the first instruction of the window moves the length into place,
 * and the window opens before it: a C copy loop is corrected by the compiler, this one
 * is corrected by the sheet. DF is cleared before the REP because the direction flag is
 * a caller's to have set: the kernel runs with DF clear (FMASK clears it on every
 * syscall entry, _start clears it at boot), and one CLD inside the window costs nothing
 * and removes the assumption.
 *
 * The fixup is not reached by falling through: it lives after the return of the success
 * path and is entered only by the recovery, one RIP patch away. That is why it may
 * clobber EAX with a value the success path never produces. */

#include "uaccess.h"

#include "vmm.h"

/* the vector the sheet calls #PF, section 3.5: the exception table gives it the number,
 * and this unit is the only reader that needs it by name today. */
#define UACCESS_PF_VECTOR 14U

/* the copy, and the window a page fault may come from. Three labels and two
 * instructions: REP MOVSB is the only one that can fault, and the two labels around it
 * are what the table below compares RIP against. EAX carries the answer of the copy
 * itself -- zero for done, one for interrupted -- which is the only thing the C wrapper
 * needs to turn a miss into GEO_E_FAULT. */
__asm__(
    ".text\n"
    ".balign 16\n"
    ".globl uaccess_copy_run\n"
    ".type uaccess_copy_run, @function\n"
    ".globl uaccess_copy_begin\n"
    ".globl uaccess_copy_done\n"
    ".globl uaccess_copy_fixup\n"
    "uaccess_copy_run:\n"
    "uaccess_copy_begin:\n"
    "    movq %rdx, %rcx\n"
    "    cld\n"
    "    rep movsb\n"
    "uaccess_copy_done:\n"
    ".size uaccess_copy_run, uaccess_copy_done - uaccess_copy_run\n"
    "    xorl %eax, %eax\n"
    "    ret\n"
    "uaccess_copy_fixup:\n"
    "    movl $1, %eax\n"
    "    ret\n");

/* the entry point as C calls it, and the labels as addresses. The two names share one
 * address on purpose: a call goes to uaccess_copy_run, the table names the window. */
extern int uaccess_copy_run(void *dst, const void *src, uint64_t len);
extern char uaccess_copy_begin[];
extern char uaccess_copy_done[];
extern char uaccess_copy_fixup[];

/* One row per recoverable instruction. start is inclusive, end exclusive, fixup is where
 * the fault resumes; the fixup is what turns a miss into a return value. */
typedef struct {
    uint64_t start;
    uint64_t end;
    uint64_t fixup;
} uaccess_fixup_t;

static const uaccess_fixup_t g_uaccess_fixups[] = {
    {
        (uint64_t)(uintptr_t)uaccess_copy_begin,
        (uint64_t)(uintptr_t)uaccess_copy_done,
        (uint64_t)(uintptr_t)uaccess_copy_fixup,
    },
};

_Static_assert(sizeof(g_uaccess_fixups) / sizeof(g_uaccess_fixups[0]) == 1,
               "one recoverable instruction today: the pair of copies share it");

uint64_t g_uaccess_copies;
uint64_t g_uaccess_faults;

/* Both ends of the address space are checked, and the length is checked against what is
 * left rather than against the top: `base + len` would itself wrap for a large enough
 * length, and a wrapped range compares below USER_ADDR_MAX and passes. Subtracting is
 * what makes the test exact -- with base <= USER_ADDR_MAX, the difference cannot wrap,
 * and a length above it is a range that leaves the user half. */
static geo_bool_t user_range_is_checkable(const void *base, uint64_t len)
{
    uint64_t addr = (uint64_t)(uintptr_t)base;

    if (addr == 0U) {
        return GEO_FALSE;
    }

    if (addr > USER_ADDR_MAX) {
        return GEO_FALSE;
    }

    if (len > (USER_ADDR_MAX - addr)) {
        return GEO_FALSE;
    }

    return GEO_TRUE;
}

/* AC, sheet PC-04. Both instructions are gated on the feature the processor reported at
 * vmm_init: executing STAC where SMAP does not exist is an invalid opcode, and the flag
 * it sets means nothing there because the kernel can already read every page. */
static void uaccess_open(void)
{
    if ((g_vmm.cpu_features & VMM_CPU_SMAP) != 0U) {
        __asm__ __volatile__("stac" ::: "memory");
    }
}

static void uaccess_close(void)
{
    if ((g_vmm.cpu_features & VMM_CPU_SMAP) != 0U) {
        __asm__ __volatile__("clac" ::: "memory");
    }
}

geos_status_t uaccess_copy_from(void *dst, const void *user_src, uint64_t len)
{
    if (len == 0U) {
        return GEO_OK;
    }

    if (dst == 0 || user_range_is_checkable(user_src, len) == GEO_FALSE) {
        return GEO_E_INVAL;
    }

    uaccess_open();
    int interrupted = uaccess_copy_run(dst, user_src, len);
    uaccess_close();

    ++g_uaccess_copies;

    if (interrupted != 0) {
        ++g_uaccess_faults;
        return GEO_E_FAULT;
    }

    return GEO_OK;
}

geos_status_t uaccess_copy_to(void *user_dst, const void *src, uint64_t len)
{
    if (len == 0U) {
        return GEO_OK;
    }

    if (src == 0 || user_range_is_checkable(user_dst, len) == GEO_FALSE) {
        return GEO_E_INVAL;
    }

    uaccess_open();
    int interrupted = uaccess_copy_run(user_dst, src, len);
    uaccess_close();

    ++g_uaccess_copies;

    if (interrupted != 0) {
        ++g_uaccess_faults;
        return GEO_E_FAULT;
    }

    return GEO_OK;
}

geo_bool_t uaccess_pf_recover(interrupt_frame_t *frame)
{
    if (frame->vector != UACCESS_PF_VECTOR) {
        return GEO_FALSE;
    }

    for (uint32_t i = 0U; i < (uint32_t)(sizeof(g_uaccess_fixups) / sizeof(g_uaccess_fixups[0]));
         i++) {
        const uaccess_fixup_t *entry = &g_uaccess_fixups[i];

        if (frame->rip >= entry->start && frame->rip < entry->end) {
            /* the frame is the stack the interrupt return will read, so writing RIP here
             * is what makes the copy resume at its fixup rather than at the instruction
             * that faulted */
            frame->rip = entry->fixup;
            return GEO_TRUE;
        }
    }

    return GEO_FALSE;
}
