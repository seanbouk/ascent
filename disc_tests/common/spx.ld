/* Flight spikes: sub CPU program, run at 0x20000 in PRG-RAM (copied there by sp.s). */
OUTPUT_FORMAT("elf32-m68k")
ENTRY(spx_start)
SECTIONS
{
    . = 0x20000;
    .text : { *(.text.start) *(.text*) *(.rodata*) }
    .data : { *(.data*) }
    . = ALIGN(4);
    __bss_start = .;
    .bss  : { *(.bss*) *(COMMON) }
    . = ALIGN(4);
    __bss_end = .;
}
