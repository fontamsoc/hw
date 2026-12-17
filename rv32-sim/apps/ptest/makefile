# SPDX-License-Identifier: GPL-2.0-only
# 20261216 (c) William Fonkou Tambe

# Self-checking programs for the partial "P" implementation, PURV32P, generated
# by tools/pext from the instruction table of the spec and its reference
# models, as follow:
# ptest   BLOCKS blocks of random P instructions, each block compared against
#         tools/pext/pmodel.py; with IRQ=1, it runs under pseudo-random machine
#         timer interrupts. It prints "P-EXT PASS blocks: <count> interrupts:
#         <count>", else the block, the register and the expected value of the
#         first mismatch.
# pcheck  the encodings which PURV32P leaves out, which are undefined: that
#         none traps, and that none changes a register other than its rd; then
#         the cycles which a loop of each kind of instruction takes.
# pxtest  XBLOCKS blocks of the instructions which PURV32P leaves out, each
#         through the sequence which stands for it (tools/pext/pmacros.h),
#         compared against the pseudocode of the spec as tools/pext/pseudo.py
#         runs it; it prints as ptest does. It needs a pu with Zba and Zbb.
# NOZBB=1 keeps ptest from using Zbb, for a pu built without PURV32ZBB.
#
# The makefile does not rebuild when only SEED, BLOCKS, XBLOCKS, IRQ or NOZBB
# change: "make clean" first. The default sizes fit the default 256KB of rv32-sim;
# longer ones need more, ie:
# 	make clean && make BLOCKS=5000 XBLOCKS=6000 SEED=7 IRQ=1
# 	make -C ../.. SRAM_KBSIZE="(2048)" SRAM_INITFILE=apps/ptest/ptest.32.hex sim run
# The path of the program is built into the simulator: "make -C ../.. clean"
# before running another.

SHELL := /bin/bash

PREFIX := riscv32-unknown-elf

CC := ${PREFIX}-gcc
OBJCOPY := ${PREFIX}-objcopy

PEXT := ../../../tools/pext
GENPTEST := python3 ${PEXT}/gen_ptest.py
GENPCHECK := python3 ${PEXT}/gen_pcheck.py

SEED ?= 1
BLOCKS ?= 1200
XBLOCKS ?= 1100
IRQ ?= 0
NOZBB ?= 0

CFLAGS += -march=rv32im_zba_zbb_zicsr -mabi=ilp32 -mno-relax -nostdlib -nostartfiles -I${PEXT}
CFLAGS += -Wl,-Tptest.lds -Wl,--no-warn-rwx-segments

# What gen_ptest.py reads.
PTESTDEPS := ${PEXT}/gen_ptest.py ${PEXT}/gen_pmacros.py ${PEXT}/pmodel.py ${PEXT}/pseudo.py \
	${PEXT}/pspec.py ${PEXT}/p-rv32-v0.6.tsv

.PHONY: all
all: ptest.32.hex pcheck.32.hex pxtest.32.hex

ptest.S: ${PTESTDEPS}
	${GENPTEST} $@ --seed ${SEED} --blocks ${BLOCKS} \
		$(if $(filter 1,${IRQ}),--irq) $(if $(filter 1,${NOZBB}),--no-zbb)

pxtest.S: ${PTESTDEPS} ${PEXT}/pmacros.h ${PEXT}/p-rv32-v0.6-pseudocode.json
	${GENPTEST} $@ --left-out --seed ${SEED} --blocks ${XBLOCKS} \
		$(if $(filter 1,${IRQ}),--irq)

pcheck.S: ${PEXT}/gen_pcheck.py ${PEXT}/pspec.py ${PEXT}/p-rv32-v0.6.tsv
	${GENPCHECK} $@

%.bin: %.S ptest.lds
	${CC} ${CFLAGS} -o $*.elf $<
	${OBJCOPY} -O binary $*.elf $@
	truncate --size=%32 $@
	chmod -x $*.elf $@

%.32.hex: %.bin
	hexdump -v -e '/4 "%08x "' $< > $@ # 32bits.
	hexdump -v -e '/4 "%08x "' $< | \
		{ while IFS=' ' read -n 18 V0 V1; do echo -n "$$V1$$V0 "; done; } > $*.64.hex # 64bits.
	hexdump -v -e '/4 "%08x "' $< | \
		{ while IFS=' ' read -n 36 V0 V1 V2 V3; do echo -n "$$V3$$V2$$V1$$V0 "; done; } > $*.128.hex # 128bits.
	hexdump -v -e '/4 "%08x "' $< | \
		{ while IFS=' ' read -n 72 V0 V1 V2 V3 V4 V5 V6 V7; do echo -n "$$V7$$V6$$V5$$V4$$V3$$V2$$V1$$V0 "; done; } > $*.256.hex # 256bits.

.SECONDARY:

.PHONY: clean
clean:
	rm -rf *.S *.lst *.elf *.bin *.hex
