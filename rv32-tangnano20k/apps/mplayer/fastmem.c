// SPDX-License-Identifier: GPL-2.0-only
// 20261202 (c) William Fonkou Tambe

// memcpy(), memmove() and memset() moving words, which replace those of
// newlib-nano, that move a byte at a time, a load and a store per byte: four
// times fewer memory accesses. Every word access is aligned, as a misaligned
// one traps: a source whose alignment differs from the destination's is read
// by aligned words merged by shifts; the aligned words read beyond either end
// of the source hold at least one of its bytes, so no word outside it is read.
// This file must be compiled with -fno-builtin
// -fno-tree-loop-distribute-patterns, so that the compiler does not turn its
// loops into calls to the functions it defines.

#include <stddef.h>
#include <stdint.h>

void *memcpy (void *restrict dst, const void *restrict src, size_t n) {
	uint8_t *d = dst;
	const uint8_t *s = src;
	if (n >= 8) {
		while ((uintptr_t)d & 3) {
			*d++ = *s++;
			--n;
		}
		uint32_t *dw = (uint32_t *)d;
		uintptr_t so = ((uintptr_t)s & 3);
		if (!so) {
			const uint32_t *sw = (const uint32_t *)s;
			while (n >= 16) {
				uint32_t a = sw[0], b = sw[1], c = sw[2], e = sw[3];
				dw[0] = a;
				dw[1] = b;
				dw[2] = c;
				dw[3] = e;
				sw += 4;
				dw += 4;
				n -= 16;
			}
			while (n >= 4) {
				*dw++ = *sw++;
				n -= 4;
			}
			s = (const uint8_t *)sw;
		} else {
			// Little-endian: the bytes so..3 of the current word, then 0..so-1
			// of the next one.
			const uint32_t *sw = (const uint32_t *)(s - so);
			uint32_t sh = (so * 8), rsh = (32 - sh);
			uint32_t cur = *sw++;
			while (n >= 4) {
				uint32_t nxt = *sw++;
				*dw++ = ((cur >> sh) | (nxt << rsh));
				cur = nxt;
				n -= 4;
			}
			s = (((const uint8_t *)sw) - 4 + so);
		}
		d = (uint8_t *)dw;
	}
	while (n--)
		*d++ = *s++;
	return dst;
}

void *memmove (void *dst, const void *src, size_t n) {
	uint8_t *d = dst;
	const uint8_t *s = src;
	if (d <= s || d >= (s + n))
		return memcpy(dst, src, n); // Forward copies read before they write.
	// Backward, the destination above an overlapping source.
	d += n;
	s += n;
	if (n >= 8 && (((uintptr_t)d ^ (uintptr_t)s) & 3) == 0) {
		while ((uintptr_t)d & 3) {
			*--d = *--s;
			--n;
		}
		uint32_t *dw = (uint32_t *)d;
		const uint32_t *sw = (const uint32_t *)s;
		while (n >= 4) {
			*--dw = *--sw;
			n -= 4;
		}
		d = (uint8_t *)dw;
		s = (const uint8_t *)sw;
	}
	while (n--)
		*--d = *--s;
	return dst;
}

void *memset (void *dst, int c, size_t n) {
	uint8_t *d = dst;
	if (n >= 8) {
		while ((uintptr_t)d & 3) {
			*d++ = (uint8_t)c;
			--n;
		}
		uint32_t v = ((uint8_t)c * 0x01010101u);
		uint32_t *dw = (uint32_t *)d;
		while (n >= 16) {
			dw[0] = v;
			dw[1] = v;
			dw[2] = v;
			dw[3] = v;
			dw += 4;
			n -= 16;
		}
		while (n >= 4) {
			*dw++ = v;
			n -= 4;
		}
		d = (uint8_t *)dw;
	}
	while (n--)
		*d++ = (uint8_t)c;
	return dst;
}
