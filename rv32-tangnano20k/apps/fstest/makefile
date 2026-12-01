# SPDX-License-Identifier: GPL-2.0-only
# 20261130 (c) William Fonkou Tambe

SHELL := /bin/bash

PREFIX := riscv32-unknown-elf

CC := ${PREFIX}-gcc
OBJCOPY := ${PREFIX}-objcopy
OBJDUMP := ${PREFIX}-objdump
READELF := ${PREFIX}-readelf

CFLAGS += -Werror -fdata-sections -ffunction-sections -Wl,--gc-sections -O3 -g
CFLAGS += -specs=nano.specs
CFLAGS += -Wl,-z,max-page-size=4

APPNAME ?= fstest

# The FAT volume of the SD card behind the file functions of the C library:
# fatfs/fatfs.c and FatFs, the headers of fatfs/sys/, which newlib lacks or
# leaves incomplete, being found first through "-I ./fatfs".
FATFSSRCS := fatfs/fatfs.c fatfs/ff.c fatfs/ffunicode.c
FATFSHDRS := fatfs/ff.h fatfs/ffconf.h fatfs/diskio.h fatfs/sys/dirent.h fatfs/sys/statvfs.h fatfs/sys/utime.h \
	fatfs/hwdrvsdspi.h fatfs/hwdrvchar.h fatfs/hwdrvirqctrl.h

.PHONY: all
all: ${APPNAME}.bldr.bin

# The image is larger than the 32 KB of the on-chip RAM, hence no .32.hex:
# apps/bootldr loads it from the SD card, as tools/mkBootldrDat.py formats it.
${APPNAME}.bldr.bin: ${APPNAME}.c ${FATFSSRCS} ${FATFSHDRS}
	${CC} ${CFLAGS} -I ./fatfs -o ${APPNAME}.elf $< ${FATFSSRCS}
	${OBJCOPY} -O binary ${APPNAME}.elf ${APPNAME}.bin
	chmod -x ${APPNAME}.elf ${APPNAME}.bin
	$(OBJDUMP) -Sdrl ${APPNAME}.elf > ${APPNAME}.elf.objdump
	${READELF} -a ${APPNAME}.elf > ${APPNAME}.elf.readelf
	../../../tools/mkBootldrDat.py -o $@ ${APPNAME}.bin

.PHONY: clean
clean:
	rm -rf *.su *.elf *.bin *.hex *.objdump *.readelf
