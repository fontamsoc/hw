// SPDX-License-Identifier: GPL-2.0-only
// 20261130 (c) William Fonkou Tambe

// The <sys/dirent.h> which <dirent.h> of newlib includes, whose own is an
// #error stub on a target without directories; the makefile's "-I ./fatfs"
// puts this one first. The directory streams are those of fatfs.c, which
// defines the functions declared by <dirent.h> that it implements: opendir(),
// readdir(), rewinddir() and closedir().

#ifndef _SYS_DIRENT_H
#define _SYS_DIRENT_H

#include <sys/types.h>

// A directory stream, opaque, defined by fatfs.c.
typedef struct __fatfs_dir DIR;

#define MAXNAMLEN 255

// An entry which readdir() returns; d_ino is null, FAT having no inode.
struct dirent {
	ino_t d_ino;
	unsigned char d_type;
	char d_name[MAXNAMLEN + 1];
};

// The values of d_type.
#define DT_UNKNOWN 0
#define DT_DIR 4
#define DT_REG 8

#endif /* _SYS_DIRENT_H */
