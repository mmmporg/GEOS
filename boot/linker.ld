OUTPUT_FORMAT(elf64-x86-64)
ENTRY(_start)

/* The image runs in the kernel window and is loaded at one mebibyte.
 *
 * The two addresses of every byte are KERNEL_VIRT_BASE + physical and the physical
 * itself, and only one of them is a promise. Every space carries the window (slot 511
 * is copied into each of them) and no space carries the identity map, so a pointer
 * built by this link must be the window one: that is why the sections below are linked
 * at their window addresses and given the physical ones as load addresses, instead of
 * being linked at 1 MiB and reached through an alias the compiler cannot see.
 *
 * What has to stay low is the code that runs before paging exists -- _start, the four
 * level tables, the temporary GDT -- because at that point the only address that means
 * anything is the physical one. Those live in the .boot* sections and are placed at
 * their load address, so for them the two coincide. */
KERNEL_VIRT_BASE = 0xFFFFFFFF80000000;

SECTIONS
{
    /* the multiboot header has to be inside the first 32 KiB of the file */
    . = 1M;
    kernel_phys_start = .;

    .boot ALIGN(4096) :
    {
        KEEP(*(.multiboot))
        *(.boot.text)
    }

    .bootrodata ALIGN(4096) :
    {
        *(.boot.rodata)
    }

    .bootdata ALIGN(4096) :
    {
        *(.boot.data)
    }

    .bootbss ALIGN(4096) (NOLOAD) :
    {
        *(.boot.bss)
    }

    /* and here the link moves into the window, the load addresses following the
     * physical memory the bytes actually occupy */
    . += KERNEL_VIRT_BASE;

    .text ALIGN(4096) : AT(ADDR(.text) - KERNEL_VIRT_BASE)
    {
        *(.text*)
    }

    .rodata ALIGN(4096) : AT(ADDR(.rodata) - KERNEL_VIRT_BASE)
    {
        *(.rodata*)
    }

    .data ALIGN(4096) : AT(ADDR(.data) - KERNEL_VIRT_BASE)
    {
        *(.data*)
    }

    .bss ALIGN(4096) : AT(ADDR(.bss) - KERNEL_VIRT_BASE)
    {
        *(COMMON)
        *(.bss*)
    }

    /* The physical span of the image, for the allocator: kernel_start and kernel_end
     * are what the PMM reserves, so they are physical, and the window values are here
     * for anything that needs to name the same bytes through the alias. */
    kernel_phys_end = ADDR(.bss) + SIZEOF(.bss) - KERNEL_VIRT_BASE;
    kernel_start = kernel_phys_start;
    kernel_end = kernel_phys_end;
    kernel_virt_start = ADDR(.boot) + KERNEL_VIRT_BASE;
    kernel_virt_end = ADDR(.bss) + SIZEOF(.bss);

    /DISCARD/ :
    {
        *(.comment)
        *(.note*)
        *(.eh_frame*)
    }
}
