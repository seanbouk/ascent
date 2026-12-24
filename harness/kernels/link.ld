/* Flat binary loaded at 0x1000 in the harness's 512KB RAM. */
OUTPUT_FORMAT("elf32-m68k")
SECTIONS
{
    . = 0x1000;
    .text : { *(.text*) *(.rodata*) }
    .data : { *(.data*) }
    .bss  : { *(.bss*) *(COMMON) }
}
