# SPDX-License-Identifier: GPL-2.0-only
# 20261202 (c) William Fonkou Tambe

SHELL := /bin/bash

PREFIX := riscv32-unknown-elf

CC := ${PREFIX}-gcc
OBJCOPY := ${PREFIX}-objcopy
OBJDUMP := ${PREFIX}-objdump
READELF := ${PREFIX}-readelf

APPNAME ?= mplayer

# Objects and generated headers go to BUILD.
BUILD := build

# The largest payload which apps/bootldr loads from block 1 of the card, before
# a first partition at block 2048: its 1 MiB less the magic, size and CRC32.
PAYLOADMAX := 1048052

# FFmpeg, as mkffmpeg.sh configured and pruned it: the sources of ffmpeg.mk,
# compiled with configure's flags, its generated files of ffmpeg-gen/ found
# ahead of those of the tarball in ffmpeg/; flacdsp.c, the app's copy of
# ffmpeg/libavcodec/flacdsp.c, built instead of it. The defines of CFLAGS
# reach FFmpeg too: MPLAYER_MP3 sets whether its component lists hold MP3.
include ffmpeg-gen/ffmpeg.mk
FFSRCS := $(filter-out ffmpeg/libavcodec/flacdsp.c,${FFMPEGSRCS})
FFOBJS := $(patsubst %.c,${BUILD}/%.o,${FFSRCS}) ${BUILD}/flacdsp.o
FFCFLAGS := -I ffmpeg-gen -I ffmpeg ${FFMPEGCPPFLAGS} ${FFMPEGCFLAGS} -ffunction-sections -fdata-sections ${CFLAGS}

# The app, its views, and the FAT volume of the SD card behind the file
# functions of the C library: fatfs/fatfs.c and FatFs, the headers of
# fatfs/sys/, which newlib lacks or leaves incomplete, being found first
# through "-I fatfs"; fastmem.c, memcpy(), memmove() and memset() moving
# words, compiled not to call themselves.
APPSRCS := mplayer.c snd.c spectrum.c view/draw.c view/rack.c view/waterfall.c $(sort $(wildcard view/font_*.c))
FATFSSRCS := fatfs/fatfs.c fatfs/ff.c fatfs/ffunicode.c
APPOBJS := $(patsubst %.c,${BUILD}/%.o,${APPSRCS} ${FATFSSRCS}) ${BUILD}/fastmem.o
APPCFLAGS := -Werror -O3 -g -fdata-sections -ffunction-sections -I . -I ${BUILD} -I fatfs -I ffmpeg-gen -I ffmpeg ${CFLAGS}
APPHDRS := snd.h spectrum.h view/draw.h view/view.h hwdrvfbuf.h hwdrvchar.h hwdrvirqctrl.h hwdrvgpio.h \
	${BUILD}/fft_tab.h fatfs/ff.h fatfs/ffconf.h fatfs/diskio.h fatfs/sys/dirent.h fatfs/sys/statvfs.h \
	fatfs/sys/utime.h fatfs/hwdrvsdspi.h fatfs/hwdrvchar.h fatfs/hwdrvirqctrl.h

LDFLAGS := -O3 -g -Wl,--gc-sections -specs=nano.specs -Wl,-z,max-page-size=4

.PHONY: all
all: ${APPNAME}.bldr.bin

# The image is larger than the 32 KB of the on-chip RAM, hence no .32.hex:
# apps/bootldr loads it from the SD card, as tools/mkBootldrDat.py formats it.
${APPNAME}.bldr.bin: ${APPOBJS} ${FFOBJS}
	${CC} ${LDFLAGS} -o ${APPNAME}.elf ${APPOBJS} ${FFOBJS} -lm
	${OBJCOPY} -O binary ${APPNAME}.elf ${APPNAME}.bin
	chmod -x ${APPNAME}.elf ${APPNAME}.bin
	$(OBJDUMP) -Sdrl ${APPNAME}.elf > ${APPNAME}.elf.objdump
	${READELF} -a ${APPNAME}.elf > ${APPNAME}.elf.readelf
	../../../tools/mkBootldrDat.py -o $@ ${APPNAME}.bin
	@n=$$(stat -c %s ${APPNAME}.bin); echo "# ${APPNAME}.bin: $$n B, ${PAYLOADMAX} B at most from block 1"; \
		if (( n > ${PAYLOADMAX} )); then echo "# WARNING: too large to load from block 1"; fi

${BUILD}/fft_tab.h: mkfft.py
	@mkdir -p ${@D}
	python3 -I mkfft.py > $@

${BUILD}/%.o: %.c ${APPHDRS}
	@mkdir -p ${@D}
	${CC} ${APPCFLAGS} -c -o $@ $<

${BUILD}/fastmem.o: fastmem.c
	@mkdir -p ${@D}
	${CC} -Werror -O3 -g -fno-builtin -fno-tree-loop-distribute-patterns -ffunction-sections ${CFLAGS} -c -o $@ $<

${BUILD}/ffmpeg/%.o: ffmpeg/%.c
	@mkdir -p ${@D}
	${CC} ${FFCFLAGS} -c -o $@ $<

${BUILD}/flacdsp.o: flacdsp.c
	@mkdir -p ${@D}
	${CC} ${FFCFLAGS} -I ffmpeg/libavcodec -c -o $@ $<

# The tables of the views' fonts, which view/mkfont.py generates from the fonts
# of view/fonts/: "make fonts" writes them again.
FONTS := view/fonts
.PHONY: fonts
fonts:
	cd view && python3 -I mkfont.py fonts/chakrapetch/ChakraPetch-SemiBold.ttf 22 rtitle22 latin > font_rtitle22.c
	cd view && python3 -I mkfont.py fonts/chakrapetch/ChakraPetch-Medium.ttf 13 rsub13 latin > font_rsub13.c
	cd view && python3 -I mkfont.py fonts/chakrapetch/ChakraPetch-SemiBold.ttf 11 rlabel11 ascii,U+00B7 > font_rlabel11.c
	cd view && python3 -I mkfont.py fonts/chakrapetch/ChakraPetch-Medium.ttf 11 rdigit11 0123456789-k > font_rdigit11.c
	cd view && python3 -I mkfont.py fonts/chakrapetch/ChakraPetch-SemiBold.ttf 18 rtime18 0123456789: > font_rtime18.c
	cd view && python3 -I mkfont.py fonts/plex/IBMPlexSans-SemiBold.ttf 20 wtitle20 latin > font_wtitle20.c
	cd view && python3 -I mkfont.py fonts/plex/IBMPlexMono-Regular.ttf 12 winfo12 latin > font_winfo12.c
	cd view && python3 -I mkfont.py fonts/plex/IBMPlexMono-Medium.ttf 24 wtime24 0123456789: > font_wtime24.c
	cd view && python3 -I mkfont.py fonts/plex/IBMPlexMono-Regular.ttf 11 wlabel11 ascii,U+00B7 > font_wlabel11.c

.PHONY: clean
clean:
	rm -rf ${BUILD} *.elf *.bin *.objdump *.readelf
