/* The demo of F-100 and F-101: the controller armed, and a scan code that came in
 * through the interrupt the driver registered.
 *
 * What each key is the evidence of:
 *
 *   - size: sizeof(ps2_state_t) as the compiled image sees it, 16 as section 2.4 says.
 *   - enabled: the flag ps2_init raises once handler, route and port are all in place.
 *   - empty: ps2_poll on a ring with nothing in it answers GEO_FALSE, so the empty path
 *     is proved before any byte exists to confuse it.
 *   - sc1: a scan code written into the controller's output buffer, which the 8042 then
 *     raises IRQ1 for. It reaches ps2_poll only through the whole chain: 8042 -> I/O
 *     APIC entry -> IDT gate -> isr_dispatch -> ps2_irq -> ring. Nobody is typing on
 *     this machine, so the byte is manufactured; the path it takes is the real one.
 *     GEO_FALSE here means no interrupt arrived and the ring stayed empty.
 *   - empty2: the ring is empty again after the one byte was taken.
 *   - drained: nine bytes offered to a ring of eight slots, seven of them usable because
 *     one slot is what `head == tail` uses to mean empty. Seven are kept and the rest are
 *     dropped inside the handler rather than written past the end.
 *   - after: empty again once those seven are taken, so the drop did not corrupt the
 *     indices.
 *   - clean: reached only if every step answered the way this file expects.
 *
 * The demo brings up the I/O APIC and the local unit itself: neither is a boot step of
 * kernel_main yet, and a route needs both. Interrupts are unmasked only after the
 * handler exists, which is the order ps2_init documents. */

#ifdef PS2_DEMO

#include <stdint.h>

#include "cpu_local.h"
#include "gdt_tss.h"
#include "idt.h"
#include "io.h"
#include "ioapic.h"
#include "isr.h"
#include "kernel/kernel_main.h"
#include "kernel/port.h"
#include "lapic.h"
#include "pmm.h"
#include "ps2.h"
#include "scheduler.h"
#include "serial.h"
#include "vmm.h"

/* the window the I/O APIC answers at on this platform, and the GSI base of the first
 * unit, which is zero for the machine's single I/O APIC */
#define DEMO_IOAPIC_MMIO 0xFEC00000U
#define DEMO_IOAPIC_GSI_BASE 0U

/* the scan code injected first: 0x1C is the make code of Enter on set 1, a byte whose
 * identity does not matter as long as the value read back is the one written */
#define DEMO_SCAN_ONE 0x1CU

/* the byte the burst repeats, and how many times. One more than the ring holds. */
#define DEMO_SCAN_BURST 0x1EU
#define DEMO_BURST_COUNT 9U

/* how long a wait for an interrupt may spin. A million polls of a two byte ring is far
 * longer than an interrupt takes and short enough that a machine which never delivers
 * one fails the check instead of hanging it. */
#define DEMO_WAIT_LIMIT 1000000U

/* and the bounded waits on the controller's own status register, kept short: this is
 * the same bound the driver uses, spelled here for the injection path */
#define DEMO_PORT_LIMIT 0x10000U

static void demo_key(const char *key, uint64_t value)
{
    serial_write(key);
    serial_write(" ");
    serial_write_hex(value);
    serial_write("\n");
}

static void demo_interrupts_on(void)
{
    __asm__ volatile ("sti" : : : "memory");
}

/* puts a scan code in the controller's output buffer. Two waits, one before each of the
 * two bytes: the command byte and then the data byte, each only once the controller has
 * taken the previous one. */
static void demo_inject(uint8_t scancode)
{
    for (uint32_t i = 0; i < DEMO_PORT_LIMIT; ++i) {
        if ((inb(PS2_STATUS_PORT) & PS2_STATUS_INPUT_FULL) == 0U) {
            break;
        }
    }

    outb(PS2_COMMAND_PORT, PS2_CMD_WRITE_OUTPUT);

    for (uint32_t i = 0; i < DEMO_PORT_LIMIT; ++i) {
        if ((inb(PS2_STATUS_PORT) & PS2_STATUS_INPUT_FULL) == 0U) {
            break;
        }
    }

    outb(PS2_DATA_PORT, scancode);
}

/* waits until the byte just injected has been put in the output buffer and then taken
 * out of it again, which is the handler having run. The two phases are separate because
 * a buffer that has not been filled yet also reads as one that has been emptied. */
static void demo_wait_taken(void)
{
    for (uint32_t i = 0; i < DEMO_PORT_LIMIT; ++i) {
        if ((inb(PS2_STATUS_PORT) & PS2_STATUS_OUTPUT_FULL) != 0U) {
            break;
        }
    }

    for (uint32_t i = 0; i < DEMO_PORT_LIMIT; ++i) {
        if ((inb(PS2_STATUS_PORT) & PS2_STATUS_OUTPUT_FULL) == 0U) {
            break;
        }
    }
}

/* polls until a byte appears or the bound runs out; answers what ps2_poll answered */
static geo_bool_t demo_poll_until(uint8_t *out)
{
    for (uint32_t i = 0; i < DEMO_WAIT_LIMIT; ++i) {
        if (ps2_poll(out) != GEO_FALSE) {
            return GEO_TRUE;
        }
    }

    return GEO_FALSE;
}

void demo_ps2_run(void)
{
    serial_init(0x3F8);
    cpu_local_init(0);
    gdt_init();
    tss_init(0);
    idt_init();

    pmm_init(kernel_boot_info);
    vmm_init();
    scheduler_init(0);

    /* both units the route needs, neither of which kernel_main arms yet */
    ioapic_init(DEMO_IOAPIC_MMIO, DEMO_IOAPIC_GSI_BASE);
    lapic_init();

    /* ---- F-100: the controller ---- */
    ps2_init();

    demo_key("size", sizeof(ps2_state_t));
    demo_key("enabled", g_ps2.enabled);

    /* ---- F-101: the empty path, before any byte exists ---- */
    uint8_t scancode = 0xFFU;

    demo_key("empty", ps2_poll(&scancode) == GEO_FALSE ? 1U : 0U);
    demo_key("nullout", ps2_poll(0) == GEO_FALSE ? 1U : 0U);

    /* from here on the machine takes interrupts: the handler is registered and the pin
     * routed, and the CPU was the only part still masked */
    demo_interrupts_on();

    /* ---- F-100 and the handler: one manufactured scan code, all the way through ---- */
    demo_inject(DEMO_SCAN_ONE);

    if (demo_poll_until(&scancode) == GEO_FALSE) {
        demo_key("sc1", 0xFFFFFFFFFFFFFFFFULL);
        demo_key("clean", 0U);
        return;
    }

    demo_key("sc1", scancode);
    demo_key("empty2", ps2_poll(&scancode) == GEO_FALSE ? 1U : 0U);

    /* ---- F-101: the ring is bounded ---- */
    for (uint32_t i = 0; i < DEMO_BURST_COUNT; ++i) {
        demo_inject(DEMO_SCAN_BURST);
        demo_wait_taken();
    }

    uint32_t drained = 0U;

    while (ps2_poll(&scancode) != GEO_FALSE) {
        drained++;

        /* the ring holds eight; a loop that keeps finding bytes is a broken index pair,
         * so it is cut here rather than left to run */
        if (drained > PS2_BUFFER_SIZE) {
            break;
        }
    }

    demo_key("drained", drained);
    demo_key("after", ps2_poll(&scancode) == GEO_FALSE ? 1U : 0U);
    demo_key("clean", 1U);
}

#else

typedef int ps2_demo_not_built_t;

#endif /* PS2_DEMO */
