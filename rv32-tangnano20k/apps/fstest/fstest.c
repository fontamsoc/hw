// SPDX-License-Identifier: GPL-2.0-only
// 20261130 (c) William Fonkou Tambe

// Test of the file functions of the C library on the FAT volume of the
// microSD card, which fatfs/fatfs.c, linked with this file, mounts before
// main() runs. Every file and directory which it creates is within the
// directory FSTEST_DIR, which it creates, the leftovers of an aborted run
// being removed first, and removes once done; it reads nothing else but the
// root. Each group of checks starts from FSTEST_DIR "/run", to which the names
// it gives are relative, and the test stops when it cannot enter it again.
// The checks run in groups, each ending with a line which counts them,
// a failing check printing a line of its own with its source line and errno:
// - open: open() and its flags, close();
// - read/write/lseek: positions, a seek past the end leaving a hole of zeros,
//   transfers larger than a cluster from and to unaligned buffers;
// - truncate: ftruncate() and truncate(), shrinking and extending;
// - stat: fstat(), stat(), lstat(), access(), chmod(), utime(), the root;
// - sync: fsync() and fdatasync();
// - directories: mkdir(), rmdir(), chdir(), getcwd(), relative paths;
// - readdir: opendir(), readdir(), rewinddir(), closedir();
// - rename: within a directory, over a file, across directories, of a
//   directory, and the cases which fail;
// - unlink: unlink(), remove(), the sharing rules of FatFs, link(), isatty();
// - names: long UTF-8 names, case, invalid names;
// - stdio: the streams of <stdio.h>; tmpfile() is not tested, as it creates
//   its file in P_tmpdir, "/tmp", outside FSTEST_DIR;
// - statvfs: statvfs() and fstatvfs();
// - threads: two threads each writing then reading back a file of its own at
//   once;
// - throughput: a file of FSTEST_SIZE bytes written then read with write() and
//   read(), its CRC32 compared; then written with fwrite() of 100 bytes, the
//   stream with its default buffer of 1024 bytes, then with one of 32 KiB.
// The free clusters of the volume, once FSTEST_DIR is created and once all
// that the test created within it is removed, must be equal. The test ends
// with a line counting all the checks, then "----".
//
// The defines FSTEST_* which follow, and those FATFS_* of fatfs/fatfs.c, are
// set through the environment, ie:
// make clean && CFLAGS=-DFSTEST_SIZE=65536 make
// as "make CFLAGS=..." replaces the flags of the makefile, and "make clean"
// is needed since the makefile does not rebuild when only the defines change.

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <utime.h>
#include <dirent.h>
#include <sys/stat.h>
#include <sys/statvfs.h>

#include <_os.h>

// fatfs/fatfs.c defines lstat(), which <sys/stat.h> of newlib declares only
// for some targets.
int lstat (const char *restrict path, struct stat *restrict st);

#ifndef FSTEST_DIR
#define FSTEST_DIR "/fstest.tmp" // Absolute path of the directory where everything happens.
#endif
#ifndef FSTEST_SIZE
#define FSTEST_SIZE 1048576 // Bytes of the file of the throughput test.
#endif
#ifndef FSTEST_THREADSZ
#define FSTEST_THREADSZ 65536 // Bytes which each of the two threads writes then reads back.
#endif
#ifndef FSTEST_KEEP
#define FSTEST_KEEP 0 // When non-null, what the test created is left in FSTEST_DIR "/run" for a check on a PC.
#endif

static_assert((FSTEST_SIZE > 0 && FSTEST_THREADSZ > 0), "sizes are non-null");

// The checks run in the directory RUN, which the test creates within
// FSTEST_DIR, removing it with everything it holds once done.
#define RUN FSTEST_DIR "/run"

// ---------------------------------------------------------------------------
// Checks.

static const char *grp; // The group of checks running.
static unsigned gpass, gfail, npass, nfail;

static void begin (const char *name) {
	grp = name;
	gpass = gfail = 0;
}

static void end (void) {
	npass += gpass;
	nfail += gfail;
	if (gfail)
		printf("❌ %s: %u of %u checks failed\n", grp, gfail, (gpass + gfail));
	else
		printf("✅ %s: %u checks passed\n", grp, gpass);
}

// Count a check, the line of a failing one being printed with errno.
static int check (int ok, int line, const char *what) {
	if (ok) {
		++gpass;
		return 1;
	}
	++gfail;
	printf("❌ %s: line %d: %s; errno %d (%s)\n", grp, line, what, errno, strerror(errno));
	return 0;
}

// CHECK(C) checks that C holds; CHECKERR(C, E) that C holds with errno E,
// C being typically the failure of a call, which sets errno.
#define CHECK(C) check(!!(C), __LINE__, #C)
#define CHECKERR(C, E) ({ errno = 0; int __ok = !!(C); check((__ok && errno == (E)), __LINE__, #C " with " #E); })

// ---------------------------------------------------------------------------
// Helpers.

// Create or truncate the file at path, then write the string s to it; 0 on success.
static int putfile (const char *path, const char *s) {
	int fd = open(path, (O_WRONLY | O_CREAT | O_TRUNC), 0666);
	if (fd < 0)
		return -1;
	ssize_t n = write(fd, s, strlen(s));
	int c = close(fd);
	return ((n == (ssize_t)strlen(s) && !c) ? 0 : -1);
}

// Whether the file at path holds the string s, and nothing else.
static int isfile (const char *path, const char *s) {
	static char buf[256];
	int fd = open(path, O_RDONLY);
	if (fd < 0)
		return 0;
	ssize_t n = read(fd, buf, sizeof(buf));
	close(fd);
	return (n == (ssize_t)strlen(s) && !memcmp(buf, s, n));
}

// The size of the file at path, or -1.
static off_t fsize (const char *path) {
	struct stat st;
	return (stat(path, &st) ? -1 : st.st_size);
}

// Whether the n bytes at p are null.
static int iszero (const char *p, size_t n) {
	while (n--)
		if (*p++)
			return 0;
	return 1;
}

// Fill the n bytes at p with the pattern of the stream seed from the byte off.
static void pattern (char *p, size_t n, unsigned seed, size_t off) {
	for (size_t i = 0; i < n; ++i)
		p[i] = (char)((((off + i) * 7) + seed) ^ ((off + i) >> 8));
}

// Remove path: a file, or a directory with everything it holds, which gets
// emptied removing its first entry until none is left, so that a single
// directory stream is open at a time; 0 on success.
static int rmrf (const char *path) {
	struct stat st;
	if (stat(path, &st))
		return -1;
	if (!S_ISDIR(st.st_mode))
		return unlink(path);
	size_t n = strlen(path);
	for (;;) {
		DIR *d = opendir(path);
		if (!d)
			return -1;
		struct dirent *e;
		while ((e = readdir(d)) && (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")));
		char *child = 0;
		if (e && (child = malloc(n + 1 + strlen(e->d_name) + 1)))
			sprintf(child, "%s/%s", path, e->d_name);
		closedir(d);
		if (!e)
			break;
		int r = (child ? rmrf(child) : -1);
		free(child);
		if (r)
			return -1;
	}
	return rmdir(path);
}

// Table of the CRC32 of zlib, filled by crc32init() rather than initialized,
// which spares the binary its 1 KB.
static uint32_t crc32tab[256];

static void crc32init (void) {
	for (unsigned i = 0; i < 256; ++i) {
		uint32_t c = i;
		for (unsigned k = 0; k < 8; ++k)
			c = ((c >> 1) ^ ((c & 1) ? 0xedb88320 : 0));
		crc32tab[i] = c;
	}
}

// CRC32 of zlib of the n bytes at p, continuing the CRC32 crc
// of the bytes before them, null when there are none.
static uint32_t crc32 (uint32_t crc, const void *p, size_t n) {
	const uint8_t *b = p;
	crc = ~crc;
	while (n--)
		crc = (crc32tab[(crc ^ *b++) & 0xff] ^ (crc >> 8));
	return ~crc;
}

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

// Print the status line of a transfer of bytes in the clock cycles given: the
// seconds taken and the rate, as apps/sdcardtest does.
static void report (const char *label, unsigned long long bytes, _date_t cycles) {
	unsigned long long us = ((cycles * 1000000) / _clkfreq());
	if (!us)
		us = 1;
	char s0[16], s1[16];
	printf("%s %u B (%sB) | ⏱️ %u.%06u s | 📊 %sB/s\n", label, (unsigned)bytes, hrstr(s0, bytes),
		(unsigned)(us / 1000000), (unsigned)(us % 1000000), hrstr(s1, ((bytes * 1000000) / us)));
}

// A buffer of the transfers, which is also where the large ones begin unaligned.
#define BUFSZ 32768
static char *buf, *buf2;

// ---------------------------------------------------------------------------
// The groups.

static void t_open (void) {
	begin("open");
	char b[64];
	int fd = open("a.txt", (O_WRONLY | O_CREAT | O_EXCL), 0666);
	CHECK(fd >= 3);
	CHECK(write(fd, "hello", 5) == 5);
	CHECK(close(fd) == 0);
	CHECKERR(close(fd) == -1, EBADF);
	CHECKERR(open("a.txt", (O_WRONLY | O_CREAT | O_EXCL), 0666) == -1, EEXIST);
	CHECKERR(open("missing.txt", O_RDONLY) == -1, ENOENT);
	CHECKERR(open("missing/a.txt", (O_WRONLY | O_CREAT), 0666) == -1, ENOENT);
	CHECKERR(open("", O_RDONLY) == -1, ENOENT);
	CHECK((fd = open("a.txt", O_RDONLY)) >= 0);
	CHECKERR(write(fd, "x", 1) == -1, EBADF);
	CHECK(read(fd, b, sizeof(b)) == 5 && !memcmp(b, "hello", 5));
	CHECK(read(fd, b, sizeof(b)) == 0);
	CHECK(close(fd) == 0);
	CHECKERR(read(fd, b, 1) == -1, EBADF);
	CHECKERR(write(-1, "x", 1) == -1, EBADF);
	// O_TRUNC without O_CREAT, on a write-only descriptor.
	CHECK((fd = open("a.txt", (O_WRONLY | O_TRUNC))) >= 0);
	CHECKERR(read(fd, b, 1) == -1, EBADF);
	CHECK(close(fd) == 0 && fsize("a.txt") == 0);
	// O_APPEND writes at the end, whatever the position.
	CHECK((fd = open("a.txt", (O_WRONLY | O_APPEND))) >= 0);
	CHECK(write(fd, "ab", 2) == 2);
	CHECK(lseek(fd, 0, SEEK_SET) == 0);
	CHECK(write(fd, "cd", 2) == 2);
	CHECK(close(fd) == 0 && isfile("a.txt", "abcd"));
	CHECK((fd = open("a.txt", (O_RDWR | O_CREAT | O_TRUNC), 0666)) >= 0);
	CHECK(close(fd) == 0 && fsize("a.txt") == 0);
	CHECK(!putfile("a.txt", "abcd"));
	// A file created without the write permission is read-only once closed.
	CHECK((fd = open("ro.txt", (O_WRONLY | O_CREAT | O_EXCL), 0444)) >= 0);
	CHECK(write(fd, "ro", 2) == 2);
	CHECK(close(fd) == 0);
	CHECKERR(open("ro.txt", O_WRONLY) == -1, EACCES);
	CHECK((fd = open("ro.txt", O_RDONLY)) >= 0 && close(fd) == 0);
	CHECKERR(open("ro.txt", (O_WRONLY | O_CREAT | O_TRUNC), 0666) == -1, EACCES);
	// A directory.
	CHECK(!mkdir("d", 0777));
	CHECKERR(open("d", O_RDONLY) == -1, EISDIR);
	CHECKERR(open("d", (O_WRONLY | O_CREAT | O_TRUNC), 0666) == -1, EISDIR);
	CHECK(!rmdir("d"));
	// The descriptors run out.
	int fds[64], n = 0;
	while (n < 64 && (fds[n] = open("a.txt", O_RDONLY)) >= 0)
		++n;
	CHECK(n > 1 && n < 64 && errno == EMFILE);
	while (n)
		close(fds[--n]);
	CHECK((fd = open("a.txt", O_RDONLY)) >= 0 && close(fd) == 0);
	end();
}

static void t_lseek (void) {
	begin("read/write/lseek");
	char b[128];
	pattern(buf, 3000, 1, 0);
	int fd = open("b.bin", (O_RDWR | O_CREAT | O_TRUNC), 0666);
	CHECK(fd >= 0);
	CHECK(write(fd, buf, 3000) == 3000);
	CHECK(lseek(fd, 0, SEEK_CUR) == 3000);
	CHECK(lseek(fd, 0, SEEK_END) == 3000);
	CHECK(lseek(fd, 1000, SEEK_SET) == 1000);
	CHECK(read(fd, b, 100) == 100 && !memcmp(b, &buf[1000], 100));
	CHECK(lseek(fd, -50, SEEK_CUR) == 1050);
	CHECK(read(fd, b, 10) == 10 && !memcmp(b, &buf[1050], 10));
	CHECK(lseek(fd, -10, SEEK_END) == 2990);
	CHECK(read(fd, b, 100) == 10 && !memcmp(b, &buf[2990], 10));
	CHECKERR(lseek(fd, -1, SEEK_SET) == -1, EINVAL);
	CHECKERR(lseek(fd, 0, 42) == -1, EINVAL);
	CHECK(lseek(fd, 0, SEEK_CUR) == 3000);
	// Overwrite in the middle.
	CHECK(lseek(fd, 100, SEEK_SET) == 100 && write(fd, "MID", 3) == 3);
	CHECK(lseek(fd, 99, SEEK_SET) == 99 && read(fd, b, 5) == 5 && b[0] == buf[99] && !memcmp(&b[1], "MID", 3) && b[4] == buf[103]);
	// A seek past the end changes nothing until a write, which leaves zeros before it.
	CHECK(lseek(fd, 5000, SEEK_SET) == 5000);
	CHECK(read(fd, b, 10) == 0);
	struct stat st;
	CHECK(!fstat(fd, &st) && st.st_size == 3000);
	CHECK(lseek(fd, 0, SEEK_CUR) == 5000);
	CHECK(write(fd, "Z", 1) == 1);
	CHECK(!fstat(fd, &st) && st.st_size == 5001);
	CHECK(lseek(fd, 3000, SEEK_SET) == 3000 && read(fd, buf2, 2001) == 2001 && iszero(buf2, 2000) && buf2[2000] == 'Z');
	CHECK(lseek(fd, 0x7fffffff, SEEK_SET) == 0x7fffffff);
	CHECKERR(lseek(fd, 1, SEEK_CUR) == -1, EOVERFLOW);
	CHECK(close(fd) == 0 && fsize("b.bin") == 5001);
	// Transfers larger than a cluster, from and to unaligned buffers.
	pattern(&buf[1], (BUFSZ - 1), 2, 0);
	CHECK((fd = open("big.bin", (O_RDWR | O_CREAT | O_TRUNC), 0666)) >= 0);
	CHECK(write(fd, &buf[1], (BUFSZ - 1)) == (BUFSZ - 1));
	CHECK(write(fd, &buf[3], 7000) == 7000);
	CHECK(lseek(fd, 0, SEEK_SET) == 0);
	CHECK(read(fd, &buf2[3], (BUFSZ - 3)) == (BUFSZ - 3) && !memcmp(&buf2[3], &buf[1], (BUFSZ - 3)));
	CHECK(lseek(fd, (BUFSZ - 1), SEEK_SET) == (BUFSZ - 1) && read(fd, &buf2[1], 7000) == 7000 && !memcmp(&buf2[1], &buf[3], 7000));
	CHECK(close(fd) == 0 && fsize("big.bin") == (BUFSZ - 1 + 7000));
	end();
}

static void t_truncate (void) {
	begin("truncate");
	struct stat st;
	pattern(buf, 2000, 3, 0);
	int fd = open("c.bin", (O_RDWR | O_CREAT | O_TRUNC), 0666);
	CHECK(fd >= 0 && write(fd, buf, 2000) == 2000);
	CHECK(lseek(fd, 1500, SEEK_SET) == 1500);
	CHECK(!ftruncate(fd, 1000) && !fstat(fd, &st) && st.st_size == 1000);
	CHECK(lseek(fd, 0, SEEK_CUR) == 1500);
	CHECK(!ftruncate(fd, 4000) && !fstat(fd, &st) && st.st_size == 4000);
	CHECK(lseek(fd, 0, SEEK_SET) == 0 && read(fd, buf2, 4000) == 4000 && !memcmp(buf2, buf, 1000) && iszero(&buf2[1000], 3000));
	CHECKERR(ftruncate(fd, -1) == -1, EINVAL);
	CHECK(close(fd) == 0);
	CHECK(!truncate("c.bin", 10) && fsize("c.bin") == 10);
	CHECK(!truncate("c.bin", 600) && fsize("c.bin") == 600);
	CHECK((fd = open("c.bin", O_RDONLY)) >= 0 && read(fd, buf2, 1000) == 600 && !memcmp(buf2, buf, 10) && iszero(&buf2[10], 590));
	CHECKERR(ftruncate(fd, 0) == -1, EINVAL);
	CHECK(close(fd) == 0);
	CHECKERR(ftruncate(fd, 0) == -1, EBADF);
	CHECKERR(truncate("missing.bin", 1) == -1, ENOENT);
	end();
}

static void t_stat (void) {
	begin("stat");
	struct stat st;
	int fd;
	CHECK(!stat("c.bin", &st) && S_ISREG(st.st_mode) && st.st_size == 600 && (st.st_mode & 0777) == 0666 && st.st_nlink == 1);
	CHECK(!lstat("c.bin", &st) && S_ISREG(st.st_mode) && st.st_size == 600);
	CHECK((fd = open("c.bin", O_RDONLY)) >= 0 && !fstat(fd, &st) && S_ISREG(st.st_mode) && st.st_size == 600);
	CHECK(close(fd) == 0);
	CHECKERR(fstat(fd, &st) == -1, EBADF);
	CHECK(!stat(".", &st) && S_ISDIR(st.st_mode));
	CHECK(!stat(RUN, &st) && S_ISDIR(st.st_mode));
	CHECKERR(stat("missing.bin", &st) == -1, ENOENT);
	CHECKERR(stat("", &st) == -1, ENOENT);
	CHECK(!access("c.bin", F_OK) && !access("c.bin", (R_OK | W_OK)));
	CHECKERR(access("c.bin", X_OK) == -1, EACCES);
	CHECK(!access(".", (R_OK | W_OK | X_OK)));
	CHECKERR(access("missing.bin", F_OK) == -1, ENOENT);
	// Read-only.
	CHECK(!chmod("c.bin", 0444));
	CHECK(!stat("c.bin", &st) && (st.st_mode & 0777) == 0444);
	CHECKERR(access("c.bin", W_OK) == -1, EACCES);
	CHECKERR(open("c.bin", O_WRONLY) == -1, EACCES);
	CHECKERR(open("c.bin", (O_RDONLY | O_TRUNC)) == -1, EACCES);
	CHECK(!chmod("c.bin", 0644) && !access("c.bin", W_OK));
	CHECKERR(chmod("missing.bin", 0644) == -1, ENOENT);
	// Times: utime() without times gives the current time, from time(), which
	// falls back to 2026-01-01 while _gettimeofday() fails; with times, the
	// modification time, rounded down to 2 s.
	time_t now = time(0);
	CHECK(!utime("c.bin", 0) && !stat("c.bin", &st) &&
		((now == (time_t)-1) ? (st.st_mtime == 1767225600) : (st.st_mtime >= (now - 2) && st.st_mtime <= (now + 2))));
	struct utimbuf ut = {.actime = 1700000001, .modtime = 1700000001};
	CHECK(!utime("c.bin", &ut) && !stat("c.bin", &st) && st.st_mtime == 1700000000);
	CHECKERR(utime("missing.bin", &ut) == -1, ENOENT);
	// The root, which has no directory entry.
	CHECK(!stat("/", &st) && S_ISDIR(st.st_mode));
	CHECK(!access("/", F_OK));
	CHECK(!chdir("/") && !stat(".", &st) && S_ISDIR(st.st_mode) && !stat("..", &st) && S_ISDIR(st.st_mode));
	CHECK(!stat(FSTEST_DIR + 1, &st) && S_ISDIR(st.st_mode));
	CHECK(!chdir(RUN));
	end();
}

static void t_sync (void) {
	begin("sync");
	int fd = open("a.txt", O_RDWR);
	CHECK(fd >= 0 && write(fd, "x", 1) == 1);
	CHECK(!fsync(fd) && !fdatasync(fd));
	CHECK(close(fd) == 0);
	CHECKERR(fsync(fd) == -1, EBADF);
	CHECKERR(fsync(1) == -1, EINVAL);
	end();
}

static void t_dirs (void) {
	begin("directories");
	char cwd[256];
	CHECK(!mkdir("sub", 0777));
	CHECKERR(mkdir("sub", 0777) == -1, EEXIST);
	CHECKERR(mkdir("missing/x", 0777) == -1, ENOENT);
	CHECKERR(mkdir("/", 0777) == -1, EEXIST);
	CHECK(!putfile("sub/f.txt", "in sub"));
	CHECKERR(rmdir("sub") == -1, ENOTEMPTY);
	CHECK(!chdir("sub"));
	CHECK(getcwd(cwd, sizeof(cwd)) && !strcmp(cwd, RUN "/sub"));
	CHECK(isfile("f.txt", "in sub"));
	CHECK(isfile("../sub/f.txt", "in sub") && isfile(RUN "/sub/f.txt", "in sub"));
	CHECK(!access("../a.txt", F_OK));
	CHECKERR(getcwd(cwd, 4) == 0, ERANGE);
	CHECKERR(getcwd(cwd, 0) == 0, EINVAL);
	char *p = getcwd(0, 0);
	CHECK(p && !strcmp(p, RUN "/sub"));
	free(p);
	CHECK(!chdir(".."));
	CHECK(getcwd(cwd, sizeof(cwd)) && !strcmp(cwd, RUN));
	CHECKERR(chdir("missing") == -1, ENOENT);
	CHECKERR(chdir("a.txt") == -1, ENOTDIR);
	CHECKERR(chdir("") == -1, ENOENT);
	CHECKERR(rmdir("a.txt") == -1, ENOTDIR);
	CHECKERR(rmdir(".") == -1, EINVAL);
	CHECK(!unlink("sub/f.txt") && !rmdir("sub"));
	CHECKERR(rmdir("sub") == -1, ENOENT);
	// The current directory cannot be removed.
	CHECK(!mkdir("cw", 0777) && !chdir("cw"));
	CHECKERR(rmdir("../cw") == -1, EBUSY);
	CHECK(!chdir("..") && !rmdir("cw"));
	end();
}

static void t_readdir (void) {
	begin("readdir");
	CHECK(!mkdir("rd", 0777) && !putfile("rd/one", "1") && !putfile("rd/two", "2") && !mkdir("rd/three", 0777));
	DIR *d = opendir("rd");
	CHECK(d);
	if (d) {
		// The entries expected and their types, each found once.
		static const char *names[] = {".", "..", "one", "two", "three"};
		static const unsigned char types[] = {DT_DIR, DT_DIR, DT_REG, DT_REG, DT_DIR};
		for (unsigned pass = 0; pass < 2; ++pass) {
			unsigned seen = 0, other = 0;
			struct dirent *e;
			while ((e = readdir(d))) {
				unsigned k;
				for (k = 0; k < 5 && strcmp(e->d_name, names[k]); ++k);
				if (k < 5 && !(seen & (1u << k)) && e->d_type == types[k])
					seen |= (1u << k);
				else
					++other;
			}
			CHECK(seen == 0x1f && !other);
			rewinddir(d);
		}
		CHECK(!closedir(d));
	}
	CHECKERR(closedir(d) == -1, EBADF);
	CHECKERR(opendir("missing") == 0, ENOENT);
	CHECKERR(opendir("rd/one") == 0, ENOTDIR);
	CHECKERR(opendir("") == 0, ENOENT);
	// The streams run out.
	DIR *ds[64];
	int n = 0;
	while (n < 64 && (ds[n] = opendir("rd")))
		++n;
	CHECK(n > 1 && n < 64 && errno == EMFILE);
	while (n)
		closedir(ds[--n]);
	CHECK(!rmrf("rd"));
	end();
}

static void t_rename (void) {
	begin("rename");
	struct stat st;
	CHECK(!putfile("r1", "first"));
	CHECK(!rename("r1", "r2") && isfile("r2", "first"));
	CHECKERR(stat("r1", &st) == -1, ENOENT);
	CHECK(!putfile("r3", "third"));
	CHECK(!rename("r2", "r3") && isfile("r3", "first"));
	CHECKERR(stat("r2", &st) == -1, ENOENT);
	CHECK(!mkdir("rdir", 0777));
	CHECK(!rename("r3", "rdir/r3") && isfile("rdir/r3", "first"));
	CHECK(!rename("rdir", "rdir2") && isfile("rdir2/r3", "first"));
	CHECK(!mkdir("rdir2/inner", 0777));
	CHECKERR(rename("rdir2", "rdir2/inner/x") == -1, EINVAL);
	CHECKERR(rename("rdir2", "rdir2/x") == -1, EINVAL);
	CHECK(!putfile("rf", "f"));
	CHECKERR(rename("rf", "rdir2") == -1, EISDIR);
	CHECKERR(rename("rdir2", "rf") == -1, ENOTDIR);
	CHECK(!mkdir("empty", 0777));
	CHECK(!rename("rdir2/inner", "empty") && !stat("empty", &st) && S_ISDIR(st.st_mode));
	CHECKERR(stat("rdir2/inner", &st) == -1, ENOENT);
	CHECK(!mkdir("full", 0777) && !putfile("full/x", "x"));
	CHECKERR(rename("empty", "full") == -1, ENOTEMPTY);
	CHECKERR(rename("missing", "x") == -1, ENOENT);
	CHECK(!rename("rf", "rf") && isfile("rf", "f"));
	// A change of case, FAT names being case-insensitive.
	CHECK(!rename("rf", "RF") && isfile("rf", "f") && isfile("RF", "f"));
	// Over a read-only file.
	CHECK(!putfile("ro2", "ro") && !chmod("ro2", 0444));
	CHECK(!rename("RF", "ro2") && isfile("ro2", "f") && !stat("ro2", &st) && (st.st_mode & 0222));
	CHECK(!rmrf("rdir2") && !rmrf("empty") && !rmrf("full") && !unlink("ro2"));
	end();
}

static void t_unlink (void) {
	begin("unlink");
	struct stat st;
	int fd, fd2;
	CHECK(!putfile("u1", "x") && !unlink("u1"));
	CHECKERR(unlink("u1") == -1, ENOENT);
	CHECKERR(stat("u1", &st) == -1, ENOENT);
	CHECK(!putfile("u2", "x") && !remove("u2"));
	CHECK(!mkdir("u3", 0777) && !remove("u3"));
	CHECK(!mkdir("u3", 0777) && !putfile("u3/x", "x"));
	CHECKERR(unlink("u3") == -1, ENOTEMPTY);
	CHECK(!rmrf("u3"));
	CHECK(!putfile("u4", "x") && !chmod("u4", 0444) && !unlink("u4"));
	CHECKERR(unlink("") == -1, ENOENT);
	// The sharing rules of FatFs: a file open for writing can be neither
	// opened again, unlinked nor renamed; one open for reading can be opened
	// for reading again only.
	CHECK((fd = open("u5", (O_WRONLY | O_CREAT | O_TRUNC), 0666)) >= 0);
	CHECKERR(unlink("u5") == -1, EBUSY);
	CHECKERR(rename("u5", "u6") == -1, EBUSY);
	CHECKERR(open("u5", O_RDONLY) == -1, EBUSY);
	CHECKERR(open("u5", O_WRONLY) == -1, EBUSY);
	CHECK(close(fd) == 0);
	CHECK((fd = open("u5", O_RDONLY)) >= 0 && (fd2 = open("u5", O_RDONLY)) >= 0);
	CHECKERR(open("u5", O_WRONLY) == -1, EBUSY);
	CHECKERR(unlink("u5") == -1, EBUSY);
	CHECK(close(fd) == 0 && close(fd2) == 0 && !unlink("u5"));
	// FAT has no links; isatty() is null for a file, as for the console,
	// whose fstat() fails as libgloss's does.
	CHECKERR(link("a.txt", "a2.txt") == -1, EPERM);
	CHECK((fd = open("a.txt", O_RDONLY)) >= 0 && !isatty(fd) && close(fd) == 0);
	CHECK(!isatty(1));
	CHECKERR(fstat(1, &st) == -1, EPERM);
	end();
}

// A long name: UTF-8 characters of 2 and 3 bytes, a UTF-16 unit each.
static void longname (char *s, const char *tag) {
	strcpy(s, tag);
	for (unsigned i = 0; i < 40; ++i)
		strcat(s, "é");
	strcat(s, "-");
	for (unsigned i = 0; i < 20; ++i)
		strcat(s, "€");
	strcat(s, ".txt");
}

static void t_names (void) {
	begin("names");
	struct stat st;
	static char name[256], name2[256], toolong[300];
	longname(name, "fstest-");
	longname(name2, "renamed-");
	CHECK(!putfile(name, "long") && isfile(name, "long"));
	CHECK(!stat(name, &st) && S_ISREG(st.st_mode) && st.st_size == 4);
	DIR *d = opendir(".");
	unsigned found = 0;
	struct dirent *e;
	while (d && (e = readdir(d)))
		found += !strcmp(e->d_name, name);
	CHECK(d && !closedir(d) && found == 1);
	CHECK(!rename(name, name2) && isfile(name2, "long"));
	CHECKERR(stat(name, &st) == -1, ENOENT);
	// Case is kept, and ignored when looking a name up.
	CHECK(!putfile("MiXeD.TxT", "case") && isfile("mixed.txt", "case") && isfile("MIXED.TXT", "case"));
	d = opendir(".");
	found = 0;
	while (d && (e = readdir(d)))
		found += !strcmp(e->d_name, "MiXeD.TxT");
	CHECK(d && !closedir(d) && found == 1);
	// More than 255 UTF-16 units, and characters which FAT forbids.
	memset(toolong, 'a', 256);
	strcpy(&toolong[256], ".txt");
	CHECKERR(open(toolong, (O_WRONLY | O_CREAT), 0666) == -1, EINVAL);
	CHECKERR(open("a*b", (O_WRONLY | O_CREAT), 0666) == -1, EINVAL);
	CHECKERR(open("a*b", O_RDONLY) == -1, ENOENT);
	CHECKERR(mkdir("a?b", 0777) == -1, EINVAL);
	end();
}

static void t_stdio (void) {
	begin("stdio");
	FILE *f;
	char s[64];
	int i, x;
	struct stat st;
	CHECKERR(fopen("missing.txt", "r") == 0, ENOENT);
	CHECK((f = fopen("s1.txt", "w")));
	CHECK(fputs("line one\n", f) >= 0);
	CHECK(fprintf(f, "%d %s %x\n", 42, "forty-two", 0x2a) > 0);
	CHECK(fputc('Q', f) == 'Q');
	CHECK(!fclose(f));
	CHECK((f = fopen("s1.txt", "r")));
	CHECK(fgets(s, sizeof(s), f) && !strcmp(s, "line one\n"));
	CHECK(fscanf(f, "%d %15s %x", &i, s, &x) == 3 && i == 42 && !strcmp(s, "forty-two") && x == 0x2a);
	CHECK(fgetc(f) == '\n' && fgetc(f) == 'Q');
	CHECK(fgetc(f) == EOF && feof(f) && !ferror(f));
	CHECK(ungetc('Q', f) == 'Q' && fgetc(f) == 'Q');
	clearerr(f);
	CHECK(!feof(f));
	CHECK(fputc('x', f) == EOF && ferror(f));
	clearerr(f);
	CHECK(!ferror(f) && !fclose(f));
	CHECK((f = fopen("s1.txt", "a")) && fputs("tail\n", f) >= 0 && !fclose(f));
	CHECK(fsize("s1.txt") == 31);
	CHECK((f = fopen("s1.txt", "r+")) && fputs("LINE", f) >= 0 && !fseek(f, 0, SEEK_SET));
	CHECK(fgets(s, sizeof(s), f) && !strcmp(s, "LINE one\n") && !fclose(f));
	CHECK((f = fopen("s1.txt", "a+")) && !fseek(f, 0, SEEK_SET) && fgets(s, sizeof(s), f) && !strcmp(s, "LINE one\n"));
	CHECK(fputs("more\n", f) >= 0 && !fclose(f) && fsize("s1.txt") == 36);
	// Binary, positions.
	pattern(buf, 5000, 4, 0);
	CHECK((f = fopen("s2.bin", "w+")) && fwrite(buf, 1, 5000, f) == 5000);
	rewind(f);
	CHECK(fread(buf2, 1, 6000, f) == 5000 && !memcmp(buf2, buf, 5000) && ftell(f) == 5000);
	fpos_t pos;
	CHECK(!fseek(f, 1234, SEEK_SET) && ftell(f) == 1234 && !fgetpos(f, &pos));
	CHECK(fread(buf2, 1, 10, f) == 10 && !fsetpos(f, &pos) && fread(&buf2[10], 1, 10, f) == 10 && !memcmp(&buf2[10], &buf[1234], 10));
	CHECK(!fseek(f, -10, SEEK_END) && ftell(f) == 4990 && !fclose(f));
	// Exclusive creation.
	CHECKERR(fopen("s1.txt", "wx") == 0, EEXIST);
	CHECK((f = fopen("s3.txt", "wx")) && !fclose(f));
	// A directory.
	CHECK(!mkdir("sd", 0777));
	CHECKERR(fopen("sd", "r") == 0, EISDIR);
	CHECK(!rmdir("sd"));
	// fflush() writes the buffer of the stream, which fsync() commits to the
	// directory entry, which stat() reads.
	CHECK((f = fopen("s4.txt", "w")) && fputs("abc", f) >= 0 && !fflush(f) && !fsync(fileno(f)) && fsize("s4.txt") == 3);
	CHECK(!fclose(f));
	// The buffering modes of setvbuf().
	static char vb[64];
	CHECK((f = fopen("s5.txt", "w")) && !setvbuf(f, 0, _IONBF, 0));
	CHECK(fputs("x", f) >= 0 && !fsync(fileno(f)) && fsize("s5.txt") == 1 && !fclose(f));
	CHECK((f = fopen("s5.txt", "a")) && !setvbuf(f, vb, _IOLBF, sizeof(vb)));
	CHECK(fputs("ab", f) >= 0 && !fsync(fileno(f)) && fsize("s5.txt") == 1);
	CHECK(fputs("c\n", f) >= 0 && !fsync(fileno(f)) && fsize("s5.txt") == 5 && !fclose(f));
	CHECK((f = fopen("s5.txt", "a")) && !setvbuf(f, vb, _IOFBF, 16));
	CHECK(fwrite("0123456789", 1, 10, f) == 10 && !fsync(fileno(f)) && fsize("s5.txt") == 5);
	CHECK(fwrite("0123456789", 1, 10, f) == 10 && !fsync(fileno(f)) && fsize("s5.txt") >= 21);
	CHECK(!fclose(f) && fsize("s5.txt") == 25);
	// fdopen() and fileno().
	int fd = open("s6.txt", (O_RDWR | O_CREAT | O_TRUNC), 0666);
	CHECK(fd >= 0 && (f = fdopen(fd, "r+")) && fileno(f) == fd);
	CHECK(fputs("fd", f) >= 0 && !fclose(f) && isfile("s6.txt", "fd"));
	CHECKERR(close(fd) == -1, EBADF);
	// freopen() of the stream's own file for writing: newlib closes its
	// descriptor first, which the sharing rules of FatFs need.
	CHECK((f = fopen("s7.txt", "w")) && fputs("one", f) >= 0);
	CHECK((f = freopen("s7.txt", "w", f)) && fputs("two", f) >= 0 && !fclose(f) && isfile("s7.txt", "two"));
	CHECK(!stat("s7.txt", &st) && st.st_size == 3);
	end();
}

static void t_statvfs (void) {
	begin("statvfs");
	struct statvfs v, v2;
	CHECK(!statvfs(".", &v) && v.f_bsize >= 512 && v.f_frsize == v.f_bsize && v.f_blocks > 0 &&
		v.f_bfree <= v.f_blocks && v.f_bavail == v.f_bfree && v.f_namemax == 255);
	int fd = open("a.txt", O_RDONLY);
	CHECK(fd >= 0 && !fstatvfs(fd, &v2) && v2.f_bsize == v.f_bsize && v2.f_blocks == v.f_blocks && close(fd) == 0);
	CHECKERR(fstatvfs(fd, &v2) == -1, EBADF);
	CHECKERR(statvfs("missing", &v2) == -1, ENOENT);
	// A file of 3 clusters takes them, and gives them back once removed; the
	// free clusters are counted once it is created, which may have taken a
	// cluster for its directory.
	size_t n = (3 * v.f_bsize);
	char *p = malloc(n);
	CHECK(p);
	if (p) {
		memset(p, 0x5a, n);
		CHECK((fd = open("v.bin", (O_WRONLY | O_CREAT | O_TRUNC), 0666)) >= 0 && !fsync(fd) && !statvfs(".", &v));
		CHECK(write(fd, p, n) == (ssize_t)n && close(fd) == 0);
		CHECK(!statvfs(".", &v2) && v2.f_bfree <= (v.f_bfree - 3));
		CHECK(!unlink("v.bin") && !statvfs(".", &v2) && v2.f_bfree == v.f_bfree);
		free(p);
	}
	end();
}

// The two threads, each writing then reading back the file t<id>.bin.
static _SEM_DEF(tsem, 2, 0);
static int tok[2];

static void tmain (void *arg) {
	uintptr_t id = (uintptr_t)arg;
	char name[8] = {'t', (char)('0' + id), '.', 'b', 'i', 'n', 0};
	static char tb[2][1000];
	char *b = tb[id];
	int ok = 0, fd = open(name, (O_WRONLY | O_CREAT | O_TRUNC), 0666);
	if (fd >= 0) {
		size_t i;
		for (i = 0; i < FSTEST_THREADSZ; i += sizeof(tb[0])) {
			size_t n = (((FSTEST_THREADSZ - i) < sizeof(tb[0])) ? (FSTEST_THREADSZ - i) : sizeof(tb[0]));
			pattern(b, n, (10 + id), i);
			if (write(fd, b, n) != (ssize_t)n)
				break;
		}
		ok = (close(fd) == 0 && i >= FSTEST_THREADSZ);
	}
	if (ok && (fd = open(name, O_RDONLY)) >= 0) {
		static char tc[2][1000];
		for (size_t i = 0; ok && i < FSTEST_THREADSZ; i += sizeof(tb[0])) {
			size_t n = (((FSTEST_THREADSZ - i) < sizeof(tb[0])) ? (FSTEST_THREADSZ - i) : sizeof(tb[0]));
			pattern(b, n, (10 + id), i);
			ok = (read(fd, tc[id], n) == (ssize_t)n && !memcmp(tc[id], b, n));
		}
		ok = (close(fd) == 0 && ok);
	} else
		ok = 0;
	tok[id] = ok;
	_sem_put(&tsem, _DATE_MAX);
}

static void t_threads (void) {
	begin("threads");
	for (uintptr_t id = 0; id < 2; ++id) {
		_thread_t *t = _thread_create(0, 8192, tmain, (void *)id);
		CHECK(t);
		if (t)
			_thread_sched(t);
		else
			_sem_put(&tsem, _DATE_MAX);
	}
	CHECK(_sem_get(&tsem, _DATE_MAX) && _sem_get(&tsem, _DATE_MAX));
	CHECK(tok[0] && tok[1]);
	CHECK(fsize("t0.bin") == FSTEST_THREADSZ && fsize("t1.bin") == FSTEST_THREADSZ);
	end();
}

// The file of the throughput test written with fwrite() of 100 bytes, the
// stream buffer being bsz bytes, or the default when null; returns the
// clock cycles taken, from fopen() to fclose(), and sets *crc.
static _date_t fwrite100 (const char *path, size_t bsz, uint32_t *crc) {
	_date_t t = _clkcycles();
	FILE *f = fopen(path, "w");
	if (!f || (bsz && setvbuf(f, buf2, _IOFBF, bsz)))
		return 0;
	char b[100];
	*crc = 0;
	for (size_t i = 0; i < FSTEST_SIZE; i += sizeof(b)) {
		size_t n = (((FSTEST_SIZE - i) < sizeof(b)) ? (FSTEST_SIZE - i) : sizeof(b));
		pattern(b, n, 6, i);
		*crc = crc32(*crc, b, n);
		if (fwrite(b, 1, n, f) != n) {
			fclose(f);
			return 0;
		}
	}
	if (fclose(f))
		return 0;
	return (_clkcycles() - t);
}

// The CRC32 of the file at path, read BUFSZ bytes at a time.
static uint32_t crcfile (const char *path) {
	int fd = open(path, O_RDONLY);
	uint32_t crc = 0;
	ssize_t n;
	if (fd < 0)
		return 0;
	while ((n = read(fd, buf2, BUFSZ)) > 0)
		crc = crc32(crc, buf2, n);
	close(fd);
	return crc;
}

static void t_throughput (void) {
	begin("throughput");
	uint32_t crc = 0, crc2 = 0;
	size_t i;
	int fd;
	_date_t t = _clkcycles();
	CHECK((fd = open("tp.bin", (O_WRONLY | O_CREAT | O_TRUNC), 0666)) >= 0);
	for (i = 0; fd >= 0 && i < FSTEST_SIZE; i += BUFSZ) {
		size_t n = (((FSTEST_SIZE - i) < BUFSZ) ? (FSTEST_SIZE - i) : BUFSZ);
		pattern(buf, n, 5, i);
		crc = crc32(crc, buf, n);
		if (write(fd, buf, n) != (ssize_t)n)
			break;
	}
	CHECK(i >= FSTEST_SIZE && close(fd) == 0);
	t = (_clkcycles() - t);
	report("📤 write():", FSTEST_SIZE, t);
	t = _clkcycles();
	CHECK((fd = open("tp.bin", O_RDONLY)) >= 0);
	ssize_t n = 0;
	for (i = 0; fd >= 0 && (n = read(fd, buf2, BUFSZ)) > 0; i += n)
		crc2 = crc32(crc2, buf2, n);
	CHECK(n == 0 && close(fd) == 0);
	t = (_clkcycles() - t);
	report("📥 read(): ", i, t);
	CHECK(i == FSTEST_SIZE && crc2 == crc);
	printf("🔢 CRC32 0x%08x %s\n", (unsigned)crc2, ((crc2 == crc) ? "✅" : "❌"));
	CHECK((t = fwrite100("tp1.bin", 0, &crc)) && crcfile("tp1.bin") == crc);
	report("📤 fwrite(100 B), 1 KiB buffer: ", FSTEST_SIZE, t);
	CHECK((t = fwrite100("tp2.bin", BUFSZ, &crc)) && crcfile("tp2.bin") == crc);
	report("📤 fwrite(100 B), 32 KiB buffer:", FSTEST_SIZE, t);
	end();
}

void main (void) {
	struct statvfs v0, v1;
	printf("🚀 Starting file-system test ...\n");
	crc32init();
	buf = malloc(BUFSZ);
	buf2 = malloc(BUFSZ);
	if (!buf || !buf2) {
		printf("❌ ERROR: no memory for the buffers\n");
		goto done;
	}
	// The leftovers of an aborted run; then the free clusters once FSTEST_DIR
	// is created, which a directory created may have taken from its parent,
	// and never gives back.
	struct stat st;
	if (!stat(FSTEST_DIR, &st) && rmrf(FSTEST_DIR)) {
		printf("❌ ERROR: removing the leftovers in " FSTEST_DIR " failed: %s\n", strerror(errno));
		goto done;
	}
	if (mkdir(FSTEST_DIR, 0777) || statvfs(FSTEST_DIR, &v0) || mkdir(RUN, 0777) || chdir(RUN)) {
		printf("❌ ERROR: creating " RUN " failed: %s\n", strerror(errno));
		goto done;
	}
	char s[16];
	printf("📁 %s | 🧱 %u B clusters | 🆓 %u of %u free (%sB)\n", RUN, (unsigned)v0.f_bsize, (unsigned)v0.f_bfree,
		(unsigned)v0.f_blocks, hrstr(s, ((unsigned long long)v0.f_bfree * v0.f_bsize)));
	// The groups give names relative to RUN, which each starts from: a group
	// may leave it, ie: t_stat() visits the root, and when it cannot be entered
	// again, the test stops, so that nothing outside FSTEST_DIR gets changed;
	// the cleanup gives absolute names.
	static void (*const groups[])(void) = {t_open, t_lseek, t_truncate, t_stat, t_sync, t_dirs, t_readdir,
		t_rename, t_unlink, t_names, t_stdio, t_statvfs, t_threads, t_throughput};
	for (unsigned g = 0; g < (sizeof(groups) / sizeof(groups[0])); ++g) {
		if (chdir(RUN)) {
			printf("❌ ERROR: entering " RUN " again failed: %s; the test stops\n", strerror(errno));
			++nfail;
			break;
		}
		groups[g]();
	}
	begin("cleanup");
	CHECK(!chdir(FSTEST_DIR));
#if FSTEST_KEEP
	printf("📌 FSTEST_KEEP: " RUN " is kept\n");
#else
	CHECK(!rmrf(RUN));
	CHECK(!statvfs(FSTEST_DIR, &v1) && v1.f_bfree == v0.f_bfree);
	printf("🆓 %u of %u clusters free, %s\n", (unsigned)v1.f_bfree, (unsigned)v1.f_blocks,
		((v1.f_bfree == v0.f_bfree) ? "as before ✅" : "not as before ❌"));
	CHECK(!chdir("/") && !rmdir(FSTEST_DIR));
#endif
	end();
	if (nfail)
		printf("❌ fstest: %u of %u checks failed\n", nfail, (npass + nfail));
	else
		printf("✅ fstest: %u checks passed\n", npass);
	done: printf("----\n");
}
