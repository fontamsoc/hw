/* SPDX-License-Identifier: GPL-2.0-only */
/* 20261216 (c) William Fonkou Tambe */
OUTPUT_ARCH(riscv)
ENTRY(_start)
SECTIONS
{
	. = 0x1000;
	.text : { *(.text._start) *(.text .text.*) *(.rodata .rodata.*) *(.data .data.*) }
	/DISCARD/ : { *(.comment) *(.riscv.attributes) *(.note*) }
}
