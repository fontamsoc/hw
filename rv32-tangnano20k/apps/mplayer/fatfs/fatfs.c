// SPDX-License-Identifier: GPL-2.0-only
// 20261130 (c) William Fonkou Tambe

// The FAT volume of an SD card behind the file functions of the C library:
// linked into an app, this file mounts the volume from a constructor, which
// runs before main(), then serves open(), read(), write(), lseek(), close(),
// fstat(), stat(), unlink(), rename() and the functions which use them, ie: the
// streams of <stdio.h>: it defines the functions of underLineOS's libgloss
// which they call, ie: _open(), which are weak, and adds its descriptors to
// the tables of _read() and _write(), through FatFs, the files ff.c, ff.h,
// diskio.h and ffunicode.c next to this file, R0.16 of ChaN with his
// patches 1 and 2, configured by ffconf.h. It also defines the file functions
// which newlib lacks: mkdir(), rmdir(), opendir(), readdir(), rewinddir(),
// closedir(), ftruncate(), truncate(), fsync(), fdatasync(), chdir(), getcwd(),
// access(), chmod(), utime(), lstat(), statvfs() and fstatvfs(); the headers of
// the directory sys/ next to this file are those which newlib lacks, <dirent.h>
// including sys/dirent.h, <sys/statvfs.h>, or leaves without utime(), <utime.h>
// including sys/utime.h.
//
// The card, at FATFS_DEVADDR, is driven by hwdrvsdspi.h in SPI mode, the only
// device type supported, as FATFS_DEVTYPE says; its interrupt FATFS_IRQ is
// waited for while the card is busy, unless FATFS_POLL is non-null. The volume
// mounted is the first FAT volume found, at the block 0 of a card without a
// partition table, else in the partitions of its MBR, or that of the partition
// FATFS_PARTITION, from 1 to 4, numbered as fdisk does; there is a single
// volume, whose paths begin with "/" or are relative to the current directory,
// which chdir() sets. Names are UTF-8, up to 255 UTF-16 units, the short names
// being of code page 437. A failure to mount prints a line beginning with
// "❌ ERROR: fatfs:"; the volume is then mounted at the next call of a file
// function, as it is again after the card failed fatally, ie: removed.
//
// The file descriptors from 0 to max(_read_fdtblcnt, _write_fdtblcnt) - 1, 0
// to 2 by default, remain those of the console, served by the functions of
// the tables _read_fdtbl and _write_fdtbl, as sys_read.c and sys_write.c of
// libgloss show; _close(), _lseek() and _fstat() fail with EPERM on them as
// libgloss's do, hence isatty() stays null. The files open get the FATFS_MAXFD
// descriptors which follow, which the constructor adds to those tables, and
// FATFS_MAXDIR directories can be open at once. The functions are thread-safe;
// FatFs serializes them, a thread waiting until the volume is free. At exit(),
// which crt0.S calls once main() returns, the files open get written to the
// card, those which open() returned as those of the streams, which newlib
// closes.
//
// Deviations from POSIX:
// - A file open cannot be unlinked, renamed or opened for writing, and a file
//   open for writing cannot be opened again: EBUSY, by the sharing rules of
//   FatFs, which keep an open file from being corrupted.
// - open() of a directory fails with EISDIR; unlink() removes an empty
//   directory, as rmdir() does, which remove() relies on.
// - rename() replacing an existing file or empty directory removes it first:
//   it is not atomic.
// - The mode bits beyond the write permission of the owner are ignored: FAT
//   holds a read-only attribute only. stat() gives 0666 or 0444 to a file,
//   0777 or 0555 to a directory, st_ino null, and st_mtime with a resolution
//   of 2 s, which st_atime and st_ctime repeat; times are UTC.
// - A file is at most 4 GiB less a byte, and an offset at most 2 GiB less a
//   byte, off_t being 32 bits: an lseek() beyond fails with EOVERFLOW.
//
// The timestamps come from time(), which falls back to 2026-01-01 while
// _gettimeofday() is the stub of libgloss failing with EPERM.
//
// The defines FATFS_* which follow are set through the environment, ie:
// make clean && CFLAGS='-DFATFS_PARTITION=2' make
// as "make CFLAGS=..." replaces the flags of the makefile, and "make clean"
// is needed since the makefile does not rebuild when only the defines change;
// FATFS_MAXFD and FATFS_MAXDIR have their defaults in ffconf.h, which sizes
// the lock table of FatFs from them. The drivers hwdrv*.h next to this file
// are copies of those of ftsoc/sw, their canonical location.

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <time.h>
#include <unistd.h>
#include <utime.h>
#include <dirent.h>
#include <sys/stat.h>
#include <sys/statvfs.h>

#include <_os.h>

// HWDRVCHAR_DATATYPE is to be defined before including hwdrvchar.h: dev/spi.sv
// transfers a word per access of its data word, as hwdrvsdspi.h requires.
#define HWDRVCHAR_DATATYPE uintptr_t
#include "hwdrvchar.h"
#include "hwdrvirqctrl.h"

#ifndef FATFS_DEVTYPE
#define FATFS_DEVTYPE 1 // 1: SD card in SPI mode, driven by hwdrvsdspi.h, numbered as by apps/bootldr.
#endif
#ifndef FATFS_DEVADDR
#define FATFS_DEVADDR 0xe00
#endif
#ifndef FATFS_IRQ
#define FATFS_IRQ 5
#endif
#ifndef FATFS_POLL
#define FATFS_POLL 0 // When non-null, poll instead of sleeping on the interrupt.
#endif
#ifndef FATFS_PARTITION
#define FATFS_PARTITION 0 // 0: the first FAT volume found; 1 to 4: that partition of the MBR, numbered as fdisk does.
#endif
#ifndef FATFS_CRC
#define FATFS_CRC 1 // When null, the CRC checks which the driver makes optional are not used, as HWDRVSDSPI_CRC describes.
#endif
#ifndef FATFS_BITRATE
#define FATFS_BITRATE 0 // When non-null, bitrate not to exceed after initialization.
#endif
#ifndef FATFS_VERBOSE
#define FATFS_VERBOSE 1 // When non-null, the constructor prints the card and the volume mounted.
#endif

static_assert((FATFS_DEVTYPE == 1), "FATFS_DEVTYPE: only 1, the SD card in SPI mode, is supported");
static_assert((FATFS_PARTITION >= 0 && FATFS_PARTITION <= 4), "FATFS_PARTITION from 0 to 4");
static_assert((!FATFS_BITRATE || FATFS_BITRATE >= 400000), "FATFS_BITRATE below the initialization bitrate");

// The defines HWDRVSDSPI_* are to be defined before including hwdrvsdspi.h.
#define HWDRVSDSPI_CRC FATFS_CRC
#include "hwdrvsdspi.h"

// FatFs names DIR its directory object, which <dirent.h> gives the streams of
// opendir(): it is named FF_DIR here.
#define DIR FF_DIR
#include "ff.h"
#include "diskio.h"
#undef DIR

static_assert((FF_MIN_SS == HWDRVSDSPI_BLKSZ && FF_MAX_SS == HWDRVSDSPI_BLKSZ), "sectors are the blocks of the card");
static_assert((FF_VOLUMES == 1 && FF_FS_REENTRANT && FF_FS_LOCK && FF_MULTI_PARTITION && FF_FS_RPATH >= 2 &&
	FF_USE_LFN == 3 && FF_LFN_UNICODE == 2 && FF_USE_CHMOD && !FF_FS_READONLY && !FF_FS_MINIMIZE && !FF_FS_EXFAT),
	"ffconf.h is configured as this file expects");

// ---------------------------------------------------------------------------
// The card.

// The serial interface of the device, its only one.
static hwdrvchar_t sdc[1] = {{.addr = (void *)FATFS_DEVADDR}};

#if !FATFS_POLL
static _waitq_t sdwq; // Where the thread using the card sleeps until the interrupt.

// Interrupt callback; it only wakes up the thread waiting, the device
// being never accessed from a trap context.
static void sdirqcb (_irq_t *i) {
	(void)i;
	_thread_schedone(&sdwq);
}
static _IRQ_DEF(sdirq, FATFS_IRQ, sdirqcb);

// Callback of the field wait of the driver: sleep until cnt bytes can be read,
// as apps/sdcardtest does. The interrupt is armed before preemption gets
// disabled: one occurring in-between wakes up no thread, but its threshold is
// then reached, hence the check, done with preemption disabled, does not
// sleep; one occurring once preemption is disabled pends until the sleep,
// which it ends. A null transmit buffer usage means the transmission ended or
// was aborted, no more bytes coming. The sleep is bounded, as the callback
// must return: 20 ms is above the longest wait of the driver for clock cycles,
// about 10 ms. FatFs lets a single thread at a time use the card.
static void sdwait (hwdrvsdspi_t *dev, uintptr_t cnt) {
	hwdrvchar_t *c = dev->addr;
	hwdrvchar_interrupt(c, cnt);
	_preempt_disable();
	if (hwdrvchar_readable(c) < cnt && hwdrvchar_writable(c) != c->bufsz)
		_thread_sleeponwquntil(&sdwq, (_clkcycles() + _MSECS(20)));
	_preempt_enable();
}
#endif

static hwdrvsdspi_t sd = {
	.addr = sdc,
#if !FATFS_POLL
	.wait = sdwait,
#endif
};

// The volume, and the partition which it is to be found in.
static FATFS fs;
PARTITION VolToPart[FF_VOLUMES] = {{0, FATFS_PARTITION}};

// ---------------------------------------------------------------------------
// The disk functions of FatFs, which ffconf.h and diskio.h describe; FatFs
// calls them for its drive 0, from a single thread at a time.

// The blocks of a transfer whose buffer is not aligned on a word, as the
// driver requires, go through this buffer, BOUNCECNT blocks at a time.
#define BOUNCECNT 8
static alignas(uintptr_t) BYTE bounce[BOUNCECNT * HWDRVSDSPI_BLKSZ];

// The card fails fatally by nulling sd.blkcnt, after which FatFs
// initializes it again and mounts the volume again.
DSTATUS disk_status (BYTE pdrv) {
	return ((pdrv || !sd.blkcnt) ? STA_NOINIT : 0);
}

DSTATUS disk_initialize (BYTE pdrv) {
	if (pdrv || !hwdrvsdspi_init(&sd))
		return STA_NOINIT;
#if FATFS_BITRATE
	if (FATFS_BITRATE < sd.bitrate) {
		// Half-period in clock cycles rounded up, as the driver does; the
		// driver counts its timeouts at sd.bitrate.
		uintptr_t n = ((sdc[0].clkfreq + (2*(uintptr_t)FATFS_BITRATE) - 1) / (2*(uintptr_t)FATFS_BITRATE));
		sd.bitrate = (sdc[0].clkfreq / (2*n));
		hwdrvchar_init(&sdc[0], sd.bitrate);
	}
#endif
	return 0;
}

DRESULT disk_read (BYTE pdrv, BYTE *buff, LBA_t sector, UINT count) {
	if (pdrv || !sd.blkcnt)
		return RES_NOTRDY;
	if (!((uintptr_t)buff % sizeof(uintptr_t)))
		return ((hwdrvsdspi_read(&sd, buff, sector, count) == count) ? RES_OK : RES_ERROR);
	while (count) {
		UINT n = ((count < BOUNCECNT) ? count : BOUNCECNT);
		if (hwdrvsdspi_read(&sd, bounce, sector, n) != n)
			return RES_ERROR;
		memcpy(buff, bounce, (n * HWDRVSDSPI_BLKSZ));
		buff += (n * HWDRVSDSPI_BLKSZ);
		sector += n;
		count -= n;
	}
	return RES_OK;
}

DRESULT disk_write (BYTE pdrv, const BYTE *buff, LBA_t sector, UINT count) {
	if (pdrv || !sd.blkcnt)
		return RES_NOTRDY;
	if (!((uintptr_t)buff % sizeof(uintptr_t)))
		return ((hwdrvsdspi_write(&sd, (void *)buff, sector, count) == count) ? RES_OK : RES_ERROR);
	while (count) {
		UINT n = ((count < BOUNCECNT) ? count : BOUNCECNT);
		memcpy(bounce, buff, (n * HWDRVSDSPI_BLKSZ));
		if (hwdrvsdspi_write(&sd, bounce, sector, n) != n)
			return RES_ERROR;
		buff += (n * HWDRVSDSPI_BLKSZ);
		sector += n;
		count -= n;
	}
	return RES_OK;
}

// CTRL_SYNC has nothing to wait for, the driver returning once the card
// finished the blocks written; FatFs needs no other command as configured.
DRESULT disk_ioctl (BYTE pdrv, BYTE cmd, void *buff) {
	(void)buff;
	return ((!pdrv && cmd == CTRL_SYNC) ? RES_OK : RES_PARERR);
}

// ---------------------------------------------------------------------------
// The system functions of FatFs, which ffsystem.c exemplifies.

// The mutexes of the volume and of the lock table, which FatFs takes for
// every function: a thread waits without a timeout, hence FF_FS_TIMEOUT has
// no effect.
static _mutex_t ffmtx[FF_VOLUMES + 1];

int ff_mutex_create (int vol) {
	_mutex_init(&ffmtx[vol]);
	return 1;
}

void ff_mutex_delete (int vol) {
	(void)vol;
}

int ff_mutex_take (int vol) {
	return !!_mutex_lock(&ffmtx[vol], _DATE_MAX);
}

void ff_mutex_give (int vol) {
	_mutex_unlock(&ffmtx[vol]);
}

void *ff_memalloc (UINT msize) {
	return malloc(msize);
}

void ff_memfree (void *mblock) {
	free(mblock);
}

// ---------------------------------------------------------------------------
// Time.

// The FAT date and time of t, the date in the 16 high bits: from 1980 to 2107,
// t being clamped to them, with a resolution of 2 s.
static DWORD time2fat (time_t t) {
	struct tm tm;
	if (t < 315532800) // 1980-01-01.
		t = 315532800;
	if (t > 4354819198LL) // 2107-12-31 23:59:58.
		t = 4354819198LL;
	gmtime_r(&t, &tm);
	return (((DWORD)(tm.tm_year - 80) << 25) | ((DWORD)(tm.tm_mon + 1) << 21) | ((DWORD)tm.tm_mday << 16) |
		((DWORD)tm.tm_hour << 11) | ((DWORD)tm.tm_min << 5) | ((DWORD)tm.tm_sec >> 1));
}

// The time_t of the FAT date d and time t; null when the date is invalid.
static time_t fat2time (WORD d, WORD t) {
	long y = (1980 + (d >> 9)), m = ((d >> 5) & 15), dd = (d & 31);
	if (m < 1 || m > 12 || dd < 1)
		return 0;
	// The days since 1970-01-01 of the civil date, the year beginning in March.
	y -= (m <= 2);
	long era = (y / 400), yoe = (y - (era * 400));
	long doy = ((((153 * (m + ((m > 2) ? -3 : 9))) + 2) / 5) + dd - 1);
	long doe = ((yoe * 365) + (yoe / 4) - (yoe / 100) + doy);
	long long days = (((long long)era * 146097) + doe - 719468);
	return ((days * 86400) + ((t >> 11) * 3600) + (((t >> 5) & 63) * 60) + ((t & 31) * 2));
}

// The current time for FatFs, from time(), which leaves errno set to EPERM
// while _gettimeofday() is the stub of libgloss: errno is kept.
DWORD get_fattime (void) {
	int e = errno;
	time_t t = time(0);
	errno = e;
	if (t == (time_t)-1)
		return ((DWORD)(2026 - 1980) << 25) | ((DWORD)1 << 21) | ((DWORD)1 << 16); // 2026-01-01.
	return time2fat(t);
}

// ---------------------------------------------------------------------------
// errno.

// The errno of each FRESULT; the functions refine FR_INVALID_NAME, FR_DENIED
// and FR_NO_PATH where POSIX distinguishes their cases.
static const uint8_t errtab[] = {
	[FR_DISK_ERR] = EIO, [FR_INT_ERR] = EIO, [FR_NOT_READY] = EIO, [FR_NO_FILE] = ENOENT,
	[FR_NO_PATH] = ENOENT, [FR_INVALID_NAME] = ENOENT, [FR_DENIED] = EACCES, [FR_EXIST] = EEXIST,
	[FR_INVALID_OBJECT] = EBADF, [FR_WRITE_PROTECTED] = EROFS, [FR_INVALID_DRIVE] = ENODEV,
	[FR_NOT_ENABLED] = ENODEV, [FR_NO_FILESYSTEM] = ENODEV, [FR_MKFS_ABORTED] = EIO, [FR_TIMEOUT] = EBUSY,
	[FR_LOCKED] = EBUSY, [FR_NOT_ENOUGH_CORE] = ENOMEM, [FR_TOO_MANY_OPEN_FILES] = EMFILE,
	[FR_INVALID_PARAMETER] = EINVAL,
};

// Set errno to e and return -1.
static int failwith (int e) {
	errno = e;
	return -1;
}

// Set errno from r, a failure, and return -1.
static int fail (FRESULT r) {
	return failwith((((unsigned)r < sizeof(errtab)) && errtab[r]) ? errtab[r] : EIO);
}

// ---------------------------------------------------------------------------
// Status.

// Fill *st with the status of the object at path. The root, which has no
// directory entry, ie: "/", or "." or ".." resolving to it, is reported by
// f_stat() as an invalid name: it is recognized by f_opendir(), which opens
// it without taking an entry of the lock table.
static int fillstat (const char *path, struct stat *st) {
	if (!path || !*path)
		return failwith(ENOENT);
	FILINFO fi;
	FRESULT r = f_stat(path, &fi);
	memset(st, 0, sizeof(*st));
	st->st_nlink = 1;
	st->st_blksize = ((fs.csize ? fs.csize : 1) * HWDRVSDSPI_BLKSZ);
	if (r == FR_INVALID_NAME) {
		FF_DIR d;
		if (f_opendir(&d, path) != FR_OK)
			return fail(r);
		(void)f_closedir(&d);
		st->st_mode = (S_IFDIR | 0777);
		return 0;
	}
	if (r != FR_OK)
		return fail(r);
	st->st_mode = ((fi.fattrib & AM_DIR) ? (S_IFDIR | 0777) : (S_IFREG | 0666));
	if (fi.fattrib & AM_RDO)
		st->st_mode &= ~0222;
	if (!(fi.fattrib & AM_DIR)) {
		st->st_size = fi.fsize;
		st->st_blocks = ((fi.fsize + HWDRVSDSPI_BLKSZ - 1) / HWDRVSDSPI_BLKSZ);
	}
	st->st_mtime = st->st_atime = st->st_ctime = fat2time(fi.fdate, fi.ftime);
	return 0;
}

// The errno of an invalid name at path: EINVAL when the object exists, ie:
// ".", else ENOENT; errno is set and -1 returned.
static int invalid (const char *path) {
	struct stat st;
	return failwith(fillstat(path, &st) ? ENOENT : EINVAL);
}

// The errno of an FR_DENIED of f_unlink() on the directory at path: ENOTEMPTY
// unless it is empty, then EBUSY, it being the current directory, or EACCES
// when it is read-only.
static int dirdenied (const char *path) {
	FF_DIR d;
	FILINFO fi;
	if (f_opendir(&d, path) != FR_OK)
		return EACCES;
	FRESULT r = f_readdir(&d, &fi);
	(void)f_closedir(&d);
	if (r != FR_OK || fi.fname[0])
		return ENOTEMPTY;
	if (f_stat(path, &fi) == FR_OK && (fi.fattrib & AM_RDO))
		return EACCES;
	return EBUSY;
}

int _stat (const char *path, struct stat *st) {
	return fillstat(path, st);
}

int _lstat (const char *path, struct stat *st) {
	return fillstat(path, st);
}

int lstat (const char *path, struct stat *st) {
	return fillstat(path, st);
}

int _access (const char *path, int amode) {
	struct stat st;
	if (fillstat(path, &st))
		return -1;
	if (((amode & W_OK) && !(st.st_mode & S_IWUSR)) || ((amode & X_OK) && !(st.st_mode & S_IXUSR)))
		return failwith(EACCES);
	return 0;
}

int access (const char *path, int amode) {
	return _access(path, amode);
}

int _chmod (const char *path, mode_t mode) {
	FRESULT r = f_chmod(path, ((mode & S_IWUSR) ? 0 : AM_RDO), AM_RDO);
	if (r == FR_INVALID_NAME)
		return invalid(path);
	return (r ? fail(r) : 0);
}

int chmod (const char *path, mode_t mode) {
	return _chmod(path, mode);
}

// The modification time only, FAT keeping no access time.
int _utime (const char *path, const struct utimbuf *times) {
	DWORD t = (times ? time2fat(times->modtime) : get_fattime());
	FILINFO fi;
	fi.fdate = (WORD)(t >> 16);
	fi.ftime = (WORD)t;
	FRESULT r = f_utime(path, &fi);
	if (r == FR_INVALID_NAME)
		return invalid(path);
	return (r ? fail(r) : 0);
}

int utime (const char *path, const struct utimbuf *times) {
	return _utime(path, times);
}

// ---------------------------------------------------------------------------
// The file descriptors.

// The tables of libgloss through which _read() and _write() call a function
// per descriptor, as sys_read.c and sys_write.c of libgloss show.
typedef ssize_t (*readfn_t) (int fd, void *ptr, size_t len);
typedef ssize_t (*writefn_t) (int fd, const void *ptr, size_t len);
extern readfn_t *_read_fdtbl;
extern int _read_fdtblcnt;
extern writefn_t *_write_fdtbl;
extern int _write_fdtblcnt;

// The first descriptor of the files, those below being the console's, which
// addfds() sets.
static int fdbase;

// Non-null once addfds() added the descriptors of the files to the tables.
static int fdsadded;

enum {FREE, BUSY, OPEN};

// A file open.
typedef struct {
	FIL fil;
	uintptr_t state; // FREE, BUSY while it gets opened, OPEN; claimed under slotmtx.
	int flags; // The bits O_ACCMODE and O_APPEND of the flags of open().
	// When non-null, a position past the end of the file which lseek() set:
	// the file is extended with zeros to it at the next write, whereas FatFs
	// would extend it with the old content of its clusters.
	FSIZE_t pend;
	DWORD mtime; // For fstat(), the FAT date and time of the entry once open, then of the last write.
	BYTE attr; // For fstat(), the attributes of the entry once open.
} fdslot_t;

static fdslot_t fds[FATFS_MAXFD];

// A directory stream.
struct __fatfs_dir {
	FF_DIR dir;
	uintptr_t state; // FREE or OPEN; claimed under slotmtx.
	uintptr_t dots; // Count of the entries . and .. returned, which FatFs does not.
	struct dirent ent;
};

static struct __fatfs_dir dirs[FATFS_MAXDIR];

// Serializes claiming and releasing the slots of fds and dirs.
static _mutex_t slotmtx = _MUTEX_NIL;

// Claim the first free state among the n of size sz at p; return its index, or -1.
static int claim (uintptr_t *p, uintptr_t n, uintptr_t sz) {
	int i = -1;
	(void)_mutex_lock(&slotmtx, _DATE_MAX);
	for (uintptr_t k = 0; k < n; ++k, p = (uintptr_t *)((char *)p + sz)) {
		if (*p == FREE) {
			*p = BUSY;
			i = (int)k;
			break;
		}
	}
	_mutex_unlock(&slotmtx);
	return i;
}

static void release (uintptr_t *state) {
	(void)_mutex_lock(&slotmtx, _DATE_MAX);
	*state = FREE;
	_mutex_unlock(&slotmtx);
}

// The file open as fd, else null, errno being then set to EBADF.
static fdslot_t *slotof (int fd) {
	int i = (fd - fdbase);
	if (fd < 0 || i < 0 || i >= FATFS_MAXFD || fds[i].state != OPEN) {
		errno = EBADF;
		return 0;
	}
	return &fds[i];
}

// Write zeros to the file open as fp from its end to the size end; return 0,
// else set errno and return -1, ie: ENOSPC once the volume is full.
static int zerofill (FIL *fp, FSIZE_t end) {
	static alignas(uintptr_t) BYTE zeros[HWDRVSDSPI_BLKSZ];
	FRESULT r = f_lseek(fp, f_size(fp));
	while (r == FR_OK && f_tell(fp) < end) {
		UINT n = (((end - f_tell(fp)) < sizeof(zeros)) ? (UINT)(end - f_tell(fp)) : sizeof(zeros)), bw;
		if ((r = f_write(fp, zeros, n, &bw)) == FR_OK && bw != n)
			return failwith(ENOSPC);
	}
	return (r ? fail(r) : 0);
}

// The errno of a failure r of f_open() on path: EISDIR for a directory, and
// FR_DENIED on a file which does not exist is a directory full.
static int openfailed (const char *path, FRESULT r, int flags) {
	struct stat st;
	int e = errno, exists = !fillstat(path, &st);
	errno = e;
	if (exists && S_ISDIR(st.st_mode) && (r == FR_NO_FILE || r == FR_DENIED || r == FR_INVALID_NAME))
		return failwith(EISDIR);
	if (r == FR_DENIED && !exists)
		return failwith(ENOSPC);
	if (r == FR_INVALID_NAME && (flags & O_CREAT))
		return failwith(EINVAL);
	return fail(r);
}

int _open (const char *path, int flags, int mode) {
	int acc = (flags & O_ACCMODE), i;
	if (acc != O_RDONLY && acc != O_WRONLY && acc != O_RDWR)
		return failwith(EINVAL);
	if (!path || !*path)
		return failwith(ENOENT);
	if (!fdsadded)
		return failwith(ENOMEM);
	if ((i = claim(&fds[0].state, FATFS_MAXFD, sizeof(fds[0]))) < 0)
		return failwith(EMFILE);
	fdslot_t *s = &fds[i];
	BYTE m = ((acc == O_RDONLY) ? FA_READ : (acc == O_WRONLY) ? FA_WRITE : (FA_READ | FA_WRITE));
	if (flags & O_TRUNC)
		m |= FA_WRITE; // Truncating writes, whatever the access mode.
	if (flags & O_CREAT)
		m |= ((flags & O_EXCL) ? FA_CREATE_NEW : (flags & O_TRUNC) ? FA_CREATE_ALWAYS : FA_OPEN_ALWAYS);
	// A file created without the write permission of the owner gets the
	// read-only attribute, which leaves it writable through this descriptor.
	FILINFO fi;
	int rdo = ((flags & O_CREAT) && !(mode & S_IWUSR)), existed = (rdo && f_stat(path, &fi) == FR_OK);
	FRESULT r = f_open(&s->fil, path, m);
	if (r == FR_OK && (flags & O_TRUNC) && !(flags & O_CREAT) && f_size(&s->fil) && (r = f_truncate(&s->fil)) != FR_OK)
		(void)f_close(&s->fil);
	if (r != FR_OK) {
		release(&s->state);
		return openfailed(path, r, flags);
	}
	if (rdo && !existed)
		(void)f_chmod(path, AM_RDO, AM_RDO);
	s->flags = (flags & (O_ACCMODE | O_APPEND));
	s->pend = 0;
	if (f_stat(path, &fi) == FR_OK) {
		s->mtime = (((DWORD)fi.fdate << 16) | fi.ftime);
		s->attr = fi.fattrib;
	} else {
		s->mtime = get_fattime();
		s->attr = 0;
	}
	s->state = OPEN;
	return (fdbase + i);
}

// The function of the descriptors of the files in the table of _read().
static ssize_t fileread (int fd, void *ptr, size_t len) {
	fdslot_t *s = slotof(fd);
	if (!s)
		return -1;
	if ((s->flags & O_ACCMODE) == O_WRONLY)
		return failwith(EBADF);
	if (s->pend) // Past the end of the file.
		return 0;
	UINT br;
	FRESULT r = f_read(&s->fil, ptr, len, &br);
	return (r ? fail(r) : (ssize_t)br);
}

// The function of the descriptors of the files in the table of _write().
static ssize_t filewrite (int fd, const void *ptr, size_t len) {
	fdslot_t *s = slotof(fd);
	if (!s)
		return -1;
	if ((s->flags & O_ACCMODE) == O_RDONLY)
		return failwith(EBADF);
	if (!len)
		return 0;
	FRESULT r = FR_OK;
	if (s->flags & O_APPEND) {
		s->pend = 0;
		r = f_lseek(&s->fil, f_size(&s->fil));
	} else if (s->pend) {
		if (zerofill(&s->fil, s->pend))
			return -1;
		s->pend = 0;
	}
	UINT bw = 0;
	if (r == FR_OK)
		r = f_write(&s->fil, ptr, len, &bw);
	if (r != FR_OK)
		return fail(r);
	if (!bw)
		return failwith(ENOSPC);
	s->mtime = get_fattime();
	return bw;
}

off_t _lseek (int fd, off_t off, int whence) {
	if (fd < 0)
		return failwith(EBADF);
	if (fd < fdbase)
		return failwith(EPERM);
	fdslot_t *s = slotof(fd);
	if (!s)
		return -1;
	FIL *fp = &s->fil;
	long long p = off;
	if (whence == SEEK_CUR)
		p += (s->pend ? s->pend : f_tell(fp));
	else if (whence == SEEK_END)
		p += f_size(fp);
	else if (whence != SEEK_SET)
		return failwith(EINVAL);
	if (p < 0)
		return failwith(EINVAL);
	if (p > 0x7fffffff)
		return failwith(EOVERFLOW);
	if ((FSIZE_t)p <= f_size(fp)) {
		FRESULT r = f_lseek(fp, (FSIZE_t)p);
		if (r != FR_OK)
			return fail(r);
		s->pend = 0;
	} else
		s->pend = (FSIZE_t)p;
	return (off_t)p;
}

int _close (int fd) {
	if (fd < 0)
		return failwith(EBADF);
	if (fd < fdbase)
		return failwith(EPERM);
	fdslot_t *s = slotof(fd);
	if (!s)
		return -1;
	FRESULT r = f_close(&s->fil);
	release(&s->state);
	return (r ? fail(r) : 0);
}

int _fstat (int fd, struct stat *st) {
	if (fd < 0)
		return failwith(EBADF);
	if (fd < fdbase)
		return failwith(EPERM);
	fdslot_t *s = slotof(fd);
	if (!s)
		return -1;
	memset(st, 0, sizeof(*st));
	st->st_mode = ((s->attr & AM_RDO) ? (S_IFREG | 0444) : (S_IFREG | 0666));
	st->st_nlink = 1;
	st->st_size = f_size(&s->fil);
	st->st_blksize = (fs.csize * HWDRVSDSPI_BLKSZ);
	st->st_blocks = ((st->st_size + HWDRVSDSPI_BLKSZ - 1) / HWDRVSDSPI_BLKSZ);
	st->st_mtime = st->st_atime = st->st_ctime = fat2time((WORD)(s->mtime >> 16), (WORD)s->mtime);
	return 0;
}

// Set the size of the file open as s to len, shrinking it, or extending it
// with zeros; its position is unchanged.
static int setsize (fdslot_t *s, off_t len) {
	if (len < 0)
		return failwith(EINVAL);
	FIL *fp = &s->fil;
	FSIZE_t pos = (s->pend ? s->pend : f_tell(fp)), sz = f_size(fp);
	FRESULT r = FR_OK;
	if ((FSIZE_t)len < sz) {
		if ((r = f_lseek(fp, (FSIZE_t)len)) == FR_OK)
			r = f_truncate(fp);
	} else if ((FSIZE_t)len > sz && zerofill(fp, (FSIZE_t)len))
		return -1;
	if (r == FR_OK) {
		if (pos <= f_size(fp)) {
			r = f_lseek(fp, pos);
			s->pend = 0;
		} else
			s->pend = pos;
	}
	if (r != FR_OK)
		return fail(r);
	s->mtime = get_fattime();
	return 0;
}

int ftruncate (int fd, off_t len) {
	if (fd >= 0 && fd < fdbase)
		return failwith(EINVAL);
	fdslot_t *s = slotof(fd);
	if (!s)
		return -1;
	if ((s->flags & O_ACCMODE) == O_RDONLY)
		return failwith(EINVAL);
	return setsize(s, len);
}

int truncate (const char *path, off_t len) {
	if (!path || !*path)
		return failwith(ENOENT);
	fdslot_t t = {0};
	FRESULT r = f_open(&t.fil, path, (FA_WRITE | FA_OPEN_EXISTING));
	if (r != FR_OK)
		return openfailed(path, r, 0);
	int ret = setsize(&t, len);
	r = f_close(&t.fil);
	return ((ret || r == FR_OK) ? ret : fail(r));
}

int fsync (int fd) {
	if (fd >= 0 && fd < fdbase)
		return failwith(EINVAL);
	fdslot_t *s = slotof(fd);
	if (!s)
		return -1;
	FRESULT r = f_sync(&s->fil);
	return (r ? fail(r) : 0);
}

int fdatasync (int fd) {
	return fsync(fd);
}

// The single volume holds every path; path must exist.
static int fillstatvfs (struct statvfs *st) {
	DWORD nfree;
	FATFS *f;
	FRESULT r = f_getfree("", &nfree, &f);
	if (r != FR_OK)
		return fail(r);
	memset(st, 0, sizeof(*st));
	st->f_bsize = st->f_frsize = (f->csize * HWDRVSDSPI_BLKSZ);
	st->f_blocks = (f->n_fatent - 2);
	st->f_bfree = st->f_bavail = nfree;
	st->f_namemax = FF_MAX_LFN;
	return 0;
}

int statvfs (const char *restrict path, struct statvfs *restrict st) {
	struct stat s;
	if (fillstat(path, &s))
		return -1;
	return fillstatvfs(st);
}

int fstatvfs (int fd, struct statvfs *st) {
	if (fd >= 0 && fd < fdbase)
		return failwith(EINVAL);
	if (!slotof(fd))
		return -1;
	return fillstatvfs(st);
}

// ---------------------------------------------------------------------------
// Names.

// f_unlink() refuses a read-only file, which unlink() removes: its attribute
// is cleared first, then set again if the file is still there.
int _unlink (const char *path) {
	if (!path || !*path)
		return failwith(ENOENT);
	FRESULT r = f_unlink(path);
	if (r == FR_DENIED) {
		FILINFO fi;
		if (f_stat(path, &fi) == FR_OK) {
			if (fi.fattrib & AM_DIR)
				return failwith(dirdenied(path));
			if ((fi.fattrib & AM_RDO) && (r = f_chmod(path, 0, AM_RDO)) == FR_OK && (r = f_unlink(path)) != FR_OK)
				(void)f_chmod(path, AM_RDO, AM_RDO);
		}
	}
	if (r == FR_INVALID_NAME)
		return invalid(path);
	return (r ? fail(r) : 0);
}

int rmdir (const char *path) {
	struct stat st;
	if (fillstat(path, &st))
		return -1;
	if (!S_ISDIR(st.st_mode))
		return failwith(ENOTDIR);
	FRESULT r = f_unlink(path);
	if (r == FR_DENIED)
		return failwith(dirdenied(path));
	if (r == FR_INVALID_NAME) // ".", ".." or the root.
		return failwith(EINVAL);
	return (r ? fail(r) : 0);
}

// FR_DENIED is a directory full or a volume full.
int _mkdir (const char *path, mode_t mode) {
	(void)mode;
	if (!path || !*path)
		return failwith(ENOENT);
	FRESULT r = f_mkdir(path);
	if (r == FR_INVALID_NAME) {
		struct stat st;
		return failwith(fillstat(path, &st) ? EINVAL : EEXIST);
	}
	if (r == FR_DENIED)
		return failwith(ENOSPC);
	return (r ? fail(r) : 0);
}

int mkdir (const char *path, mode_t mode) {
	return _mkdir(path, mode);
}

// Whether the directory old contains, as itself or as an ancestor, the parent
// directory of the path new, where moving old would detach it from the tree:
// the start cluster of old is compared with that of the parent of new, then
// with those of the directories which ".." reaches from it, up to the root,
// whose start cluster is null; 1 when it does, 0 when not, -1 setting errno.
static int within (const char *old, const char *new) {
	FF_DIR d;
	FRESULT r = f_opendir(&d, old);
	if (r != FR_OK)
		return fail(r);
	DWORD c = d.obj.sclust;
	(void)f_closedir(&d);
	size_t n = strlen(new);
	while (n && new[n-1] == '/') // Trailing separators.
		--n;
	while (n && new[n-1] != '/') // The last name.
		--n;
	while (n > 1 && new[n-1] == '/')
		--n;
	char *p = malloc(n + (3 * 64) + 1);
	if (!p)
		return failwith(ENOMEM);
	memcpy(p, new, n);
	p[n] = 0;
	int ret = 0;
	for (unsigned k = 0; k < 64; ++k) {
		if ((r = f_opendir(&d, p)) != FR_OK) {
			ret = fail(r);
			break;
		}
		DWORD s = d.obj.sclust;
		(void)f_closedir(&d);
		if (s == c) {
			ret = 1;
			break;
		}
		if (!s)
			break;
		strcpy(&p[n], ((n && p[n-1] != '/') ? "/.." : ".."));
		n = strlen(p);
	}
	free(p);
	return ret;
}

// rename() of newlib calls _rename_r(), which, built without HAVE_RENAME,
// links new then unlinks old, whereas FAT has no links: this one replaces it.
// An existing new is replaced, after f_rename() refused it, by unlinking it
// first; f_rename() itself accepts a new naming old, ie: in another case.
int _rename_r (struct _reent *ptr, const char *old, const char *new) {
	FILINFO fo, fn;
	int ret = -1;
	FRESULT r;
	if (!old || !*old || !new || !*new) {
		errno = ENOENT;
		goto done;
	}
	if ((r = f_stat(old, &fo)) != FR_OK) {
		if (r == FR_INVALID_NAME)
			errno = EBUSY; // ".", ".." or the root.
		else
			(void)fail(r);
		goto done;
	}
	if (fo.fattrib & AM_DIR) {
		int w = within(old, new);
		if (w) {
			if (w > 0)
				errno = EINVAL;
			goto done;
		}
	}
	r = f_rename(old, new);
	if (r == FR_EXIST && f_stat(new, &fn) == FR_OK) {
		if ((fo.fattrib ^ fn.fattrib) & AM_DIR) {
			errno = ((fo.fattrib & AM_DIR) ? ENOTDIR : EISDIR);
			goto done;
		}
		if (fn.fattrib & AM_DIR) {
			if ((r = f_unlink(new)) == FR_DENIED) {
				errno = dirdenied(new);
				goto done;
			}
		} else {
			if (_unlink(new))
				goto done;
			r = FR_OK;
		}
		if (r == FR_OK)
			r = f_rename(old, new);
	}
	if (r == FR_INVALID_NAME)
		errno = EINVAL;
	else if (r != FR_OK)
		(void)fail(r);
	else
		ret = 0;
	// errno is that of ptr, null when newlib keeps errno thread-local.
	done: if (ret)
		__errno_r(ptr) = errno;
	(void)ptr;
	return ret;
}

int _chdir (const char *path) {
	if (!path || !*path)
		return failwith(ENOENT);
	FRESULT r = f_chdir(path);
	if (r == FR_NO_PATH) {
		struct stat st;
		return failwith(fillstat(path, &st) ? ENOENT : ENOTDIR);
	}
	return (r ? fail(r) : 0);
}

int chdir (const char *path) {
	return _chdir(path);
}

// A null buf gets allocated, of size bytes, or of 1024 when size is null.
char *_getcwd (char *buf, size_t size) {
	char *b = buf;
	if (b && !size) {
		errno = EINVAL;
		return 0;
	}
	if (!b && !(b = malloc(size ? size : (size = 1024)))) {
		errno = ENOMEM;
		return 0;
	}
	FRESULT r = f_getcwd(b, size);
	if (r != FR_OK) {
		if (r == FR_NOT_ENOUGH_CORE)
			errno = ERANGE;
		else
			(void)fail(r);
		if (!buf)
			free(b);
		return 0;
	}
	return b;
}

char *getcwd (char *buf, size_t size) {
	return _getcwd(buf, size);
}

// ---------------------------------------------------------------------------
// The directory streams.

static int isdir (DIR *d) {
	return (d >= dirs && d < &dirs[FATFS_MAXDIR] && d->state == OPEN);
}

DIR *opendir (const char *path) {
	int i;
	if (!path || !*path) {
		errno = ENOENT;
		return 0;
	}
	if ((i = claim(&dirs[0].state, FATFS_MAXDIR, sizeof(dirs[0]))) < 0) {
		errno = EMFILE;
		return 0;
	}
	DIR *d = &dirs[i];
	FRESULT r = f_opendir(&d->dir, path);
	if (r != FR_OK) {
		release(&d->state);
		struct stat st;
		if (r == FR_NO_PATH && !fillstat(path, &st))
			errno = ENOTDIR;
		else
			(void)fail(r);
		return 0;
	}
	d->dots = 0;
	d->state = OPEN;
	return d;
}

// The entries . and .. come first, then those which FatFs reads.
struct dirent *readdir (DIR *d) {
	if (!isdir(d)) {
		errno = EBADF;
		return 0;
	}
	struct dirent *e = &d->ent;
	e->d_ino = 0;
	if (d->dots < 2) {
		strcpy(e->d_name, (d->dots ? ".." : "."));
		e->d_type = DT_DIR;
		++d->dots;
		return e;
	}
	FILINFO fi;
	FRESULT r = f_readdir(&d->dir, &fi);
	if (r != FR_OK) {
		(void)fail(r);
		return 0;
	}
	if (!fi.fname[0])
		return 0;
	strcpy(e->d_name, fi.fname);
	e->d_type = ((fi.fattrib & AM_DIR) ? DT_DIR : DT_REG);
	return e;
}

void rewinddir (DIR *d) {
	if (isdir(d)) {
		(void)f_rewinddir(&d->dir);
		d->dots = 0;
	}
}

int closedir (DIR *d) {
	if (!isdir(d))
		return failwith(EBADF);
	FRESULT r = f_closedir(&d->dir);
	release(&d->state);
	return (r ? fail(r) : 0);
}

// ---------------------------------------------------------------------------
// The constructor.

#if FATFS_VERBOSE
// Integer port of make_human_readable_str(val, 1, 0) of BusyBox,
// which dd uses; ie: 8388608 gives "8.0M", 1000 gives "1000".
static char *hrstr (char *s, unsigned long long val) {
	static const char units[] = {0, 'K', 'M', 'G', 'T', 'P', 'E'};
	unsigned u = 0, frac = 0;
	while (val >= 1024) {
		frac = ((((unsigned)val % 1024) * 10) + (1024/2)) / 1024;
		val /= 1024;
		++u;
	}
	if (frac >= 10) { // Round up.
		++val;
		frac = 0;
	}
	if (u)
		sprintf(s, "%u.%u%c", (unsigned)val, frac, units[u]);
	else
		sprintf(s, "%u", (unsigned)val);
	return s;
}
#endif

// Add the FATFS_MAXFD descriptors of the files, which follow those of the
// console, to the tables of libgloss: each table is replaced by one of their
// total count, holding the functions of the console, null beyond the count of
// the table replaced, then fileread() or filewrite(). When memory is lacking,
// the tables are unchanged, and open() fails with ENOMEM.
static void addfds (void) {
	fdbase = ((_read_fdtblcnt > _write_fdtblcnt) ? _read_fdtblcnt : _write_fdtblcnt);
	int n = (fdbase + FATFS_MAXFD);
	readfn_t *r = malloc(n * sizeof(*r));
	writefn_t *w = malloc(n * sizeof(*w));
	if (!r || !w) {
		free(r);
		free(w);
		printf("❌ ERROR: fatfs: no memory for the descriptors of the files\n");
		return;
	}
	for (int fd = 0; fd < n; ++fd) {
		r[fd] = ((fd >= fdbase) ? fileread : (fd < _read_fdtblcnt) ? _read_fdtbl[fd] : 0);
		w[fd] = ((fd >= fdbase) ? filewrite : (fd < _write_fdtblcnt) ? _write_fdtbl[fd] : 0);
	}
	_read_fdtbl = r;
	_read_fdtblcnt = n;
	_write_fdtbl = w;
	_write_fdtblcnt = n;
	fdsadded = 1;
}

// At exit(), which crt0.S calls once main() returns, the files open get
// written to the card, as a close would: newlib closes the streams of
// <stdio.h>, after this function, but a descriptor which open() returned
// stays open.
static void fatfs_exit (void) {
	for (uintptr_t i = 0; i < FATFS_MAXFD; ++i)
		if (fds[i].state == OPEN)
			(void)f_sync(&fds[i].fil);
}

// Priority 101, the first which the C library leaves to programs, so that
// the constructors of the app find the descriptors of the files added and the
// volume mounted; crt0.S runs them once underLineOS started its threads. The
// volume stays registered when its mount fails, a file function mounting it
// later.
__attribute__((constructor(101))) static void fatfs_init (void) {
	addfds();
	(void)atexit(fatfs_exit);
#if !FATFS_POLL
	_irq_register(&sdirq);
	_preempt_disable(); // Insure the irqctrl transaction is not interrupted.
	hwdrvirqctrl_ena(FATFS_IRQ, 1);
	_preempt_enable();
#endif
	FRESULT r = f_mount(&fs, "", 1);
	if (r == FR_NOT_READY)
		printf("❌ ERROR: fatfs: initialization failed; is a card inserted?\n");
	else if (r == FR_NO_FILESYSTEM && FATFS_PARTITION)
		printf("❌ ERROR: fatfs: no FAT volume in partition %u\n", (unsigned)FATFS_PARTITION);
	else if (r == FR_NO_FILESYSTEM)
		printf("❌ ERROR: fatfs: no FAT volume found\n");
	else if (r == FR_DISK_ERR)
		printf("❌ ERROR: fatfs: reading the card failed\n");
	else if (r != FR_OK)
		printf("❌ ERROR: fatfs: mounting failed: FRESULT %u\n", (unsigned)r);
#if FATFS_VERBOSE
	if (r == FR_OK) {
		char s0[16], s1[16];
		printf("💾 fatfs: %s card at 0x%x | 📦 %u blocks (%sB) | ⚡ %u bps\n",
			((sd.flags & HWDRVSDSPI_FLAG_MMC) ? "MMC" : (sd.flags & HWDRVSDSPI_FLAG_BLKADDR) ? "SDHC/SDXC" :
			 (sd.flags & HWDRVSDSPI_FLAG_SDV2) ? "SDSC v2" : "SDSC v1"), (unsigned)FATFS_DEVADDR,
			(unsigned)sd.blkcnt, hrstr(s0, ((unsigned long long)sd.blkcnt * HWDRVSDSPI_BLKSZ)), (unsigned)sd.bitrate);
		printf("📂 fatfs: FAT%u volume at block %u | 🧱 %u clusters of %u B (%sB)\n",
			((fs.fs_type == FS_FAT12) ? 12 : (fs.fs_type == FS_FAT16) ? 16 : 32), (unsigned)fs.volbase,
			(unsigned)(fs.n_fatent - 2), (unsigned)(fs.csize * HWDRVSDSPI_BLKSZ),
			hrstr(s1, ((unsigned long long)(fs.n_fatent - 2) * fs.csize * HWDRVSDSPI_BLKSZ)));
	}
#endif
}
