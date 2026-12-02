// SPDX-License-Identifier: GPL-2.0-only
// 20261202 (c) William Fonkou Tambe

#ifndef SND_H
#define SND_H

#include <stdint.h>

#include "fft_tab.h" // MPLAYER_FFTSZ, the samples which the analysis keeps.

#ifndef MPLAYER_RINGSZ
#define MPLAYER_RINGSZ 65536 // Stereo samples of the ring, a power of 2.
#endif

static_assert((MPLAYER_RINGSZ >= (4 * MPLAYER_FFTSZ) && (MPLAYER_RINGSZ & (MPLAYER_RINGSZ - 1)) == 0),
	"MPLAYER_RINGSZ is a power of 2, at least 4*MPLAYER_FFTSZ");

// The ring of samples between the decoding and the sound of dev/fbuf, at
// 0xd08 with the interrupt 4: device words, a stereo sample each, [31:16]
// right, [15:0] left. The decoding thread alone writes it, from its write
// index; the callback of the interrupt copies it into the device from its
// read index, up to the 1024 samples of the device's buffer, as long as the
// sound is not paused; the MPLAYER_FFTSZ samples before the read index, which
// played last, are kept for the analysis. The indexes are free running.
extern uint32_t snd_ring[MPLAYER_RINGSZ];

// Turn the sound on at 44100 samples per second; it then stays on, a buffer
// run empty playing silence, so that the display stays HDMI.
void snd_init (void);

// Where the decoding writes: the words free from the write index to the end
// of the ring, at *p; snd_commit() then adds the n written.
uint32_t snd_space (uint32_t **p);
void snd_commit (uint32_t n);

uint32_t snd_readidx (void);
uint32_t snd_writeidx (void);

// Drop the samples not yet played.
void snd_drop (void);

// Pause, or not: paused, the device plays silence.
void snd_pause (int on);

// Change the rate, one of 32000, 44100 and 48000; the ring must have been
// played out, as snd_readidx() == snd_writeidx() tells.
void snd_setrate (uint32_t rate);
uint32_t snd_rate (void);

// The MPLAYER_FFTSZ samples which played last: na at *a, then the others at
// *b.
void snd_window (const uint32_t **a, uint32_t *na, const uint32_t **b);

// The samples which the device sent silent since it was turned on, its buffer
// being empty, but those while paused. The callback fills the buffer before
// snd_commit() returns when the ring was empty, so that a count taken then
// leaves out the silence which preceded the samples committed.
uint32_t snd_silent (void);

#endif /* SND_H */
