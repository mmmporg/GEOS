/* GEOS kernel entry point.
 * F-006 scope: receive the multiboot2 block from the assembly entry and return a
 * status. The eight steps of EF-01 land here in F-014, one step per unit, they
 * are deliberately absent so the unit stays verifiable on its own. */

#include "kernel/kernel_main.h"

/* physical address handed over by GRUB, still reachable through the identity
 * map, read by the stages that follow the handover */
mb2_info_t *kernel_boot_info;

geos_status_t kernel_main(mb2_info_t *info)
{
    kernel_boot_info = info;

    return GEO_OK;
}