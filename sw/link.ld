/* Память стенда: 4 МБ с адреса 0x80000000, ядро стартует с самого начала. */
ENTRY(_start)
MEMORY { RAM (rwx) : ORIGIN = 0x80000000, LENGTH = 4M }
SECTIONS
{
  .text   : { KEEP(*(.text.start)) *(.text .text.*) } > RAM
  .rodata : { *(.rodata .rodata.* .srodata .srodata.*) } > RAM
  .data   : { . = ALIGN(8); *(.data .data.*) __global_pointer$ = . + 0x800; *(.sdata .sdata.*) } > RAM
  .bss    : { . = ALIGN(8); __bss_start = .; *(.sbss .sbss.* .bss .bss.* COMMON) . = ALIGN(8); __bss_end = .; } > RAM
  __stack_top = ORIGIN(RAM) + LENGTH(RAM);
}
