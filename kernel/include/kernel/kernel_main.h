/* GEOS kernel entry contract.
 * kernel_main is the single C function reached from the boot path, its body is
 * filled by F-014, F-006 only establishes that the call happens and that the
 * multiboot2 block crosses the assembly boundary intact. */

#ifndef GEOS_KERNEL_KERNEL_MAIN_H
#define GEOS_KERNEL_KERNEL_MAIN_H

#include "status.h"

/* opaque on purpose: the layout is owned by kernel/mm/include/multiboot2.h and
 * arrives with the physical memory manager, nothing dereferences it yet */
typedef struct mb2_info mb2_info_t;

/* boot context, Ring 0, interrupts still masked, never returns in the final
 * version: any error ends in panic */
geos_status_t kernel_main(mb2_info_t *info);

/* the block handed over by GRUB, kept for the stages that run after the handover */
extern mb2_info_t *kernel_boot_info;

#endif /* GEOS_KERNEL_KERNEL_MAIN_H */