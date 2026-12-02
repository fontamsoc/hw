// SPDX-License-Identifier: GPL-2.0-only
// 20261202 (c) William Fonkou Tambe

#ifndef SPECTRUM_H
#define SPECTRUM_H

#include <stdint.h>

#include "fft_tab.h" // MPLAYER_FFTSZ, the samples of an analysis block.

#ifndef MPLAYER_FPS
#define MPLAYER_FPS 15 // Frames per second of the view, a divisor of 60.
#endif

static_assert((MPLAYER_FPS > 0 && (60 % MPLAYER_FPS) == 0), "MPLAYER_FPS divides 60");

#define SPECTRUM_MAXBANDS 64

// A level: 0 for -60 dB or below, SPECTRUM_ONE for 0 dB, a full-scale sine.
#define SPECTRUM_ONE 65536

// The bands of a view, their edges in Hz (nbands+1 of them, increasing), at
// the sample rate rate, the edges of the analysis between consecutive bins of
// rate/MPLAYER_FFTSZ Hz; each frame gives a level per band, with ballistics:
// fast attack, slow release, and peaks which hold then fall.
typedef struct {
	uint32_t nbands;
	uint16_t lo[SPECTRUM_MAXBANDS], hi[SPECTRUM_MAXBANDS]; // Bins summed, hi < lo for an interpolated band.
	uint16_t ip[SPECTRUM_MAXBANDS]; // Interpolated band: bin lo + ip/65536 of the way to bin lo+1.
	int32_t level[SPECTRUM_MAXBANDS], peak[SPECTRUM_MAXBANDS];
	uint8_t hold[SPECTRUM_MAXBANDS];
	int32_t left, right; // Levels of the RMS of each channel.
	int32_t lrdb[2]; // The RMS of each channel in dB, Q16, -60 floor.
} spectrum_t;

void spectrum_init (spectrum_t *s, const float *edges, uint32_t nbands, uint32_t rate);

// Analyze the MPLAYER_FFTSZ device words, stereo samples [31:16] right,
// [15:0] left, oldest first: na of them at a, the others at b (the ring
// wraps); when quiet is non-null, the targets are silence, the levels then
// falling.
void spectrum_frame (spectrum_t *s, const uint32_t *a, uint32_t na, const uint32_t *b, int quiet);

// The power spectrum of a block: in[MPLAYER_FFTSZ] samples, z[] scratch
// words, pw[MPLAYER_FFTSZ/2+1] bin powers; return s such that pw[k] * 2**s is
// the power of bin k of the windowed block, or SPECTRUM_SILENT when it is
// null, pw[] then null.
#define SPECTRUM_SILENT (-1000)
int spectrum_fft (const int16_t *in, uint32_t *z, uint64_t *pw);

// log2 of a non-null 64-bit value, Q16.
int32_t spectrum_log2 (uint64_t v);

#endif /* SPECTRUM_H */
