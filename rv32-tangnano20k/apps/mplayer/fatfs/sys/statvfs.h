// SPDX-License-Identifier: GPL-2.0-only
// 20261130 (c) William Fonkou Tambe

// <sys/statvfs.h>, which newlib does not provide; the makefile's "-I ./fatfs"
// makes it found. fatfs.c defines statvfs() and fstatvfs().

#ifndef _SYS_STATVFS_H
#define _SYS_STATVFS_H

#include <sys/types.h>

struct statvfs {
	unsigned long f_bsize; // Block size, that of a cluster.
	unsigned long f_frsize; // Fragment size, the unit of f_blocks, f_bfree and f_bavail.
	fsblkcnt_t f_blocks; // Blocks of the volume.
	fsblkcnt_t f_bfree; // Free blocks.
	fsblkcnt_t f_bavail; // Free blocks available.
	fsfilcnt_t f_files; // Count of file serial numbers: null, FAT having none.
	fsfilcnt_t f_ffree;
	fsfilcnt_t f_favail;
	unsigned long f_fsid;
	unsigned long f_flag; // Bitmap of ST_RDONLY and ST_NOSUID.
	unsigned long f_namemax; // Longest file name in bytes.
};

#define ST_RDONLY 1
#define ST_NOSUID 2

int statvfs (const char *__restrict path, struct statvfs *__restrict buf);
int fstatvfs (int fd, struct statvfs *buf);

#endif /* _SYS_STATVFS_H */
