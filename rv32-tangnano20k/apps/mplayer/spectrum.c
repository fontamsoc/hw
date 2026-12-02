// SPDX-License-Identifier: GPL-2.0-only
// 20261202 (c) William Fonkou Tambe

// The spectrum of the sound being played, per frame of the view: the
// MPLAYER_FFTSZ samples before the read index of the ring, mixed to mono,
// windowed (Hann), transformed by a fixed-point FFT, the power of its bins
// summed into the bands of the view, in dB, levels with ballistics; and the
// RMS level of each channel.
//
// The FFT holds a complex value in a word packing Q15 real (16 lsb) and
// imaginary (16 msb) parts, so that a complex sample costs a single load:
// the block, windowed, is normalized so that no part reaches 2**14, then taken
// as MPLAYER_FFTSZ/2 complex points, transformed by a radix-2 decimation in
// time, and split into the MPLAYER_FFTSZ/2+1 bins of the real transform. A
// stage halves its results, rounding half to even, only when a part of its
// inputs reaches 2**13; every magnitude then stays below 2**14*sqrt(2), the
// parts fitting 16 bits and the products 32 bits. The bins are within 0.5 dB
// of a double-precision DFT down to 50 dB below the block's largest bin, and
// within 1 dB down to 60 dB below it. mkfft.py generates the window, the
// twiddles, the bit reversal and the log2 table, fft_tab.h.

#include <stdint.h>

#include "spectrum.h"

#define H (MPLAYER_FFTSZ / 2)

static inline int32_t lo16 (uint32_t w) { return (int32_t)(int16_t)w; }
static inline int32_t hi16 (uint32_t w) { return (((int32_t)w) >> 16); }
static inline uint32_t pack (int32_t re, int32_t im) {
	return (((uint32_t)im << 16) | ((uint32_t)re & 0xffffu));
}

// The bits at or above 2**13 of a part: (v + 2**13) is in [0, 2**14) only
// when v is in [-2**13, 2**13).
#define BIG(V) ((uint32_t)((V) + 0x2000))

// Halve, rounding half to even, so that the rounding of the stages adds no
// bias; or keep.
#define HALF(X) ({ int32_t _x = (X); ((_x + ((_x >> 1) & 1)) >> 1); })
#define KEEP(X) (X)

// A stage of span "len", F(X) giving each result from its sum "X".
#define STAGE(F) \
	for (uintptr_t j = 0; j < half; ++j) { \
		uint32_t w = fft_tw[j * step]; \
		int32_t wr = lo16(w), wi = hi16(w); \
		for (uintptr_t i = j; i < H; i += len) { \
			uint32_t a = z[i], b = z[i+half]; \
			int32_t br = lo16(b), bi = hi16(b); \
			int32_t tr = ((((wr * br) - (wi * bi)) + 0x4000) >> 15); \
			int32_t ti = ((((wr * bi) + (wi * br)) + 0x4000) >> 15); \
			int32_t ar = lo16(a), ai = hi16(a); \
			int32_t xr = F(ar + tr), xi = F(ai + ti); \
			int32_t yr = F(ar - tr), yi = F(ai - ti); \
			big |= (BIG(xr) | BIG(xi) | BIG(yr) | BIG(yi)); \
			z[i] = pack(xr, xi); \
			z[i+half] = pack(yr, yi); \
		} \
	}

int spectrum_fft (const int16_t *in, uint32_t *z, uint64_t *pw) {
	// Window, and the largest magnitude.
	uint32_t m = 0;
	for (uintptr_t i = 0; i < MPLAYER_FFTSZ; i += 2) {
		int32_t a = ((((int32_t)in[i] * fft_hann[i]) + 0x4000) >> 15);
		int32_t b = ((((int32_t)in[i+1] * fft_hann[i+1]) + 0x4000) >> 15);
		z[i>>1] = pack(a, b);
		m |= (uint32_t)((a < 0) ? -a : a);
		m |= (uint32_t)((b < 0) ? -b : b);
	}
	if (!m) {
		for (uintptr_t k = 0; k <= H; ++k)
			pw[k] = 0;
		return SPECTRUM_SILENT;
	}
	// Normalize: e such that m << e is below 2**14, e being -1 when m
	// reaches 2**14; the points are stored bit reversed after.
	int e = (__builtin_clz(m) - 18);
	for (uintptr_t i = 0; i < H; ++i) {
		uint32_t w = z[i];
		int32_t a = lo16(w), b = hi16(w);
		if (e >= 0) {
			a <<= e;
			b <<= e;
		} else {
			a >>= 1;
			b >>= 1;
		}
		z[i] = pack(a, b);
	}
	for (uintptr_t i = 0; i < H; ++i) {
		uintptr_t j = fft_rev[i];
		if (j > i) {
			uint32_t t = z[i];
			z[i] = z[j];
			z[j] = t;
		}
	}
	// The first stage, whose twiddle is 1, always halves: the normalized
	// parts reach 2**13. The others take a twiddle per column, from the
	// table of the MPLAYER_FFTSZ-th roots of unity.
	uintptr_t nsh = 1;
	uint32_t big = 0;
	for (uintptr_t i = 0; i < H; i += 2) {
		uint32_t a = z[i], b = z[i+1];
		int32_t ar = lo16(a), ai = hi16(a), br = lo16(b), bi = hi16(b);
		int32_t xr = HALF(ar + br), xi = HALF(ai + bi);
		int32_t yr = HALF(ar - br), yi = HALF(ai - bi);
		big |= (BIG(xr) | BIG(xi) | BIG(yr) | BIG(yi));
		z[i] = pack(xr, xi);
		z[i+1] = pack(yr, yi);
	}
	for (uintptr_t len = 4; len <= H; len <<= 1) {
		uintptr_t half = (len >> 1);
		uintptr_t step = (MPLAYER_FFTSZ / len);
		uint32_t b0 = big;
		big = 0;
		if (b0 >> 14) {
			++nsh;
			STAGE(HALF);
		} else
			STAGE(KEEP);
	}
	// The split into the bins of the real transform, the bins k and H-k at
	// once: with A = Z[k], C = Z[H-k], fe = (A + conj(C))/2,
	// fo = (A - conj(C))/(2i) and t = W**k * fo, X[k] = fe + t and
	// X[H-k] = conj(fe - t); fe and fo are kept doubled, t computed from
	// fo halved, rounded, so that the products fit 32 bits.
	{
		uint32_t w = z[0];
		int32_t r = lo16(w), i = hi16(w);
		int32_t x0 = (r + i), xh = (r - i);
		pw[0] = (uint64_t)(((int64_t)x0 * x0) << 2);
		pw[H] = (uint64_t)(((int64_t)xh * xh) << 2);
	}
	for (uintptr_t k = 1; k < (H / 2); ++k) {
		uint32_t a = z[k], c = z[H-k];
		int32_t ar = lo16(a), ai = hi16(a), cr = lo16(c), ci = hi16(c);
		int32_t fer = (ar + cr), fei = (ai - ci);
		int32_t dr = (ar - cr), di = (ai + ci);
		int32_t for_ = ((di + 1) >> 1), foi = ((1 - dr) >> 1);
		uint32_t w = fft_tw[k];
		int32_t wr = lo16(w), wi = hi16(w);
		int32_t tr = ((((wr * for_) - (wi * foi)) + 0x2000) >> 14);
		int32_t ti = ((((wr * foi) + (wi * for_)) + 0x2000) >> 14);
		int32_t xr = (fer + tr), xi = (fei + ti);
		int32_t yr = (fer - tr), yi = (fei - ti);
		pw[k] = (uint64_t)(((int64_t)xr * xr) + ((int64_t)xi * xi));
		pw[H-k] = (uint64_t)(((int64_t)yr * yr) + ((int64_t)yi * yi));
	}
	{
		uint32_t w = z[H/2];
		int32_t r = lo16(w), i = hi16(w);
		pw[H/2] = (uint64_t)((((int64_t)r * r) + ((int64_t)i * i)) << 2);
	}
	// The bins are 2 * X * 2**(e - nsh).
	return ((2 * ((int)nsh - e)) - 2);
}

int32_t spectrum_log2 (uint64_t v) {
	uint32_t hi = (uint32_t)(v >> 32), m;
	int n;
	if (hi) {
		n = (63 - __builtin_clz(hi));
		m = (uint32_t)(v >> (n - 31)); // The 32 msb, the leading 1 at bit 31.
	} else {
		uint32_t lo = (uint32_t)v;
		n = (31 - __builtin_clz(lo));
		m = (lo << (31 - n));
	}
	uint32_t idx = ((m >> 23) & 0xff), fr = ((m >> 7) & 0xffff);
	uint32_t a = fft_log2[idx], b = fft_log2[idx + 1];
	return ((n << 16) + (int32_t)(a + (((b - a) * fr) >> 16)));
}

// The ballistics per frame, at MPLAYER_FPS, from the designs' at 15 frames
// per second: attack v += 0.7*(t-v); release v = max(t, v-0.055); peaks held
// 9 frames, then falling 0.035 per frame; computed once.
static int32_t attack, release, fall;
static uint8_t holdframes;

// log2, Q16, of the power which a full-scale sine gives a band: its main
// lobe, 1.5 times its largest bin, (32767*MPLAYER_FFTSZ/4)**2, which is the
// reference of an interpolated band; and of the mean square of a full-scale
// sine, 32767**2/2, times MPLAYER_FFTSZ.
#define REFBAND ((int32_t)(46.585 * 65536))
#define REFBIN ((int32_t)(46.0 * 65536))
#define REFRMS ((int32_t)((29.0 + MPLAYER_FFTLOG2) * 65536))

void spectrum_init (spectrum_t *s, const float *edges, uint32_t nbands, uint32_t rate) {
	if (nbands > SPECTRUM_MAXBANDS)
		nbands = SPECTRUM_MAXBANDS;
	s->nbands = nbands;
	double df = ((double)rate / MPLAYER_FFTSZ);
	for (uint32_t b = 0; b < nbands; ++b) {
		// The bins whose center is within the band; none: the power at the
		// band's center, interpolated between the bins around it.
		double l = (edges[b] / df), h = (edges[b + 1] / df);
		int kl = (int)__builtin_ceil(l), kh = (int)__builtin_ceil(h) - 1;
		if (kh > H)
			kh = H;
		if (kh >= kl) {
			s->lo[b] = kl;
			s->hi[b] = kh;
			s->ip[b] = 0;
		} else {
			double c = __builtin_sqrt(l * h);
			int k = (int)c;
			if (k >= H)
				k = (H - 1);
			s->lo[b] = k;
			s->hi[b] = 0;
			s->ip[b] = (uint16_t)((c - k) * 65535.0);
			if (!k) // Bin 0 would not be interpolated from: hi < lo needs lo > 0.
				s->hi[b] = 0, s->lo[b] = 1, s->ip[b] = 0;
		}
		s->level[b] = s->peak[b] = 0;
		s->hold[b] = 0;
	}
	s->left = s->right = 0;
	s->lrdb[0] = s->lrdb[1] = (-60 << 16);
	double r = (15.0 / MPLAYER_FPS);
	attack = (int32_t)((1.0 - __builtin_pow(0.3, r)) * 65536.0);
	release = (int32_t)(0.055 * r * SPECTRUM_ONE);
	fall = (int32_t)(0.035 * r * SPECTRUM_ONE);
	holdframes = (uint8_t)((9 * MPLAYER_FPS + 7) / 15);
}

// A level from a log2 relative to the reference, Q16: dB = 3.0103 * log2.
static int32_t level (int32_t l2) {
	int32_t db = (int32_t)(((int64_t)l2 * 197283) >> 16);
	int32_t v = ((db + (60 << 16)) / 60);
	return ((v < 0) ? 0 : ((v > SPECTRUM_ONE) ? SPECTRUM_ONE : v));
}

static inline int32_t ballistic (int32_t v, int32_t t) {
	if (t > v)
		return (v + (int32_t)(((int64_t)(t - v) * attack) >> 16));
	v -= release;
	return ((v < t) ? t : v);
}

void spectrum_frame (spectrum_t *s, const uint32_t *a, uint32_t na, const uint32_t *b, int quiet) {
	static int16_t in[MPLAYER_FFTSZ];
	static uint32_t z[H];
	static uint64_t pw[H + 1];
	uint64_t sl = 0, sr = 0;
	for (uint32_t i = 0; i < MPLAYER_FFTSZ; ++i) {
		uint32_t w = ((i < na) ? a[i] : b[i - na]);
		int32_t l = (int16_t)w, r = (((int32_t)w) >> 16);
		in[i] = (int16_t)((l + r) >> 1);
		sl += (uint32_t)(l * l);
		sr += (uint32_t)(r * r);
	}
	int sh = (quiet ? SPECTRUM_SILENT : spectrum_fft(in, z, pw));
	for (uint32_t k = 0; k < s->nbands; ++k) {
		int32_t t = 0;
		if (sh != SPECTRUM_SILENT) {
			uint64_t p;
			int32_t ref = REFBAND;
			if (s->hi[k] >= s->lo[k]) {
				p = 0;
				for (uint32_t j = s->lo[k]; j <= s->hi[k]; ++j)
					p += pw[j];
			} else {
				uint64_t p0 = pw[s->lo[k]], p1 = pw[s->lo[k] + 1];
				uint32_t f = s->ip[k];
				p = (((p0 >> 16) * (65536 - f)) + ((p1 >> 16) * f));
				ref = REFBIN;
			}
			if (p)
				t = level(spectrum_log2(p) + (sh << 16) - ref);
		}
		int32_t v = ballistic(s->level[k], t);
		s->level[k] = v;
		if (v >= s->peak[k]) {
			s->peak[k] = v;
			s->hold[k] = holdframes;
		} else if (s->hold[k])
			--s->hold[k];
		else {
			int32_t p = (s->peak[k] - fall);
			s->peak[k] = ((p < v) ? v : p);
		}
	}
	int32_t tl = 0, tr = 0;
	s->lrdb[0] = s->lrdb[1] = (-60 << 16);
	if (!quiet) {
		if (sl) {
			s->lrdb[0] = (int32_t)(((int64_t)(spectrum_log2(sl) - REFRMS) * 197283) >> 16);
			tl = level(spectrum_log2(sl) - REFRMS);
		}
		if (sr) {
			s->lrdb[1] = (int32_t)(((int64_t)(spectrum_log2(sr) - REFRMS) * 197283) >> 16);
			tr = level(spectrum_log2(sr) - REFRMS);
		}
	}
	s->left = ballistic(s->left, tl);
	s->right = ballistic(s->right, tr);
}
