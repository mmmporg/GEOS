/* A panic that happens where a person is looking.
 *
 * F-038 already sends its banner and its message to the serial port, and the boot sequence
 * now opens the console before ACPI so that a screen exists by the time anything can fail.
 * This image is the two facts together: the text console is adopted, a few lines are written
 * through it, and then `panic` is called for real -- so the last thing on the screenshot is
 * the banner F-038 writes, not a line this demo printed about it.
 *
 * It exists because the panic path is the one path that cannot be tested by reading a value
 * back: the CPU is parked when it runs, and the only evidence it left is what it wrote. So
 * the evidence is a picture, taken via the QEMU monitor, of the machine a user would see.
 *
 * Everything the console needs is brought up here in the order the boot sequence uses: the
 * descriptor tables first (a fault in this demo has to land on a real handler), then the
 * memory managers (the console's window is mapped by `fb_probe`), then the screen.
 */

#include "console.h"
#include "cpu_local.h"
#include "framebuffer.h"
#include "gdt_tss.h"
#include "idt.h"
#include "kernel/kernel_main.h"
#include "pmm.h"
#include "serial.h"
#include "vmm.h"

void demo_console_panic_run(void)
{
    serial_init(SERIAL_COM1);
    cpu_local_init(0);
    gdt_init();
    tss_init(0);
    idt_init();
    pmm_init(kernel_boot_info);
    vmm_init();

    framebuffer_info_t fb;

    for (uint32_t i = 0U; i < (uint32_t)sizeof(fb); i++) {
        ((uint8_t *)&fb)[i] = 0U;
    }

    if (fb_probe(kernel_boot_info, &fb) != GEO_OK) {
        serial_write("no framebuffer tag, nothing to photograph\r\n");
        for (;;) {
            __asm__ volatile("cli; hlt");
        }
    }

    if (console_init(&fb) != GEO_OK) {
        serial_write("the console refused its own screen\r\n");
        for (;;) {
            __asm__ volatile("cli; hlt");
        }
    }

    /* two ordinary lines first, so the picture shows a working console and not only the
     * banner: a panic printed on a screen nothing else ever wrote to proves less */
    console_write("GEOS text console on the framebuffer\r\n");
    console_write("this line is here so the banner below is not alone\r\n");
    serial_write("demo: the console is up, panicking now\r\n");

    /* F-038, called for real. It disables interrupts itself, prints on both channels and
     * parks the CPU; when the monitor takes the screenshot the loop below is never reached. */
    panic("demo: a panic belongs on the screen, not only on the wire");
}
