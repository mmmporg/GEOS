OUTPUT_FORMAT(elf64-x86-64)
ENTRY(_start)

PHDRS
{
    text   PT_LOAD FLAGS(5);
    rodata PT_LOAD FLAGS(4);
    data   PT_LOAD FLAGS(6);
}

SECTIONS
{
    . = 1M;
    kernel_start = .;

    .multiboot : ALIGN(8)
    {
        KEEP(*(.multiboot))
    } :text

    .text : ALIGN(4096)
    {
        *(.text*)
    } :text

    .rodata : ALIGN(4096)
    {
        *(.rodata*)
    } :rodata

    .data : ALIGN(4096)
    {
        *(.data*)
    } :data

    .bss : ALIGN(4096)
    {
        *(COMMON)
        *(.bss*)
    } :data

    kernel_end = .;

    /DISCARD/ :
    {
        *(.comment)
        *(.note*)
        *(.eh_frame*)
    }
}