// SPDX-License-Identifier: GPL-2.0-only
// 20261130 (c) William Fonkou Tambe

// The <sys/utime.h> which <utime.h> of newlib includes, whose own, a dummy
// for a target which does not customize it, declares struct utimbuf but not
// utime(); the makefile's "-I ./fatfs" puts this one first. fatfs.c defines
// utime().

#ifndef _SYS_UTIME_H
#define _SYS_UTIME_H

#include <sys/types.h>

struct utimbuf {
	time_t actime; // Access time, which FAT does not keep.
	time_t modtime; // Modification time.
};

int utime (const char *path, const struct utimbuf *times);

#endif /* _SYS_UTIME_H */
