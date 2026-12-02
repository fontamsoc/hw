// SPDX-License-Identifier: GPL-2.0-only
// 20261202 (c) William Fonkou Tambe

#ifndef VIEW_H
#define VIEW_H

#include <stdint.h>

#include "draw.h"
#include "spectrum.h"

// The artboards of the canvas "underLineOS Music Player — Spectrum UI":
// "A · Rack", view/rack.c, and "C · Waterfall", view/waterfall.c; one of them
// is built in, as MPLAYER_VIEW chooses, ie:
// make clean && CFLAGS=-DMPLAYER_VIEW=MPLAYER_VIEW_WATERFALL make
#define MPLAYER_VIEW_RACK 0
#define MPLAYER_VIEW_WATERFALL 1
#ifndef MPLAYER_VIEW
#define MPLAYER_VIEW MPLAYER_VIEW_RACK
#endif

static_assert((MPLAYER_VIEW == MPLAYER_VIEW_RACK || MPLAYER_VIEW == MPLAYER_VIEW_WATERFALL),
	"MPLAYER_VIEW: MPLAYER_VIEW_RACK or MPLAYER_VIEW_WATERFALL");

// A track, as the screen shows it; strings in UTF-8.
typedef struct {
	char title[160];
	char artist[96];
	char album[96];
	char codec[8]; // "FLAC", "WAV", "MP3".
	uint32_t rate; // Samples per second.
	uint32_t bits; // Bits per sample of a lossless track, else 0.
	uint32_t kbps; // Bit rate of a lossy track, else 0.
	uint32_t duration; // Milliseconds, 0 when unknown.
	uint32_t index, count; // From 1, among count tracks.
} viewtrack_t;

// What changes from frame to frame.
typedef struct {
	uint32_t elapsed; // Milliseconds.
	int paused;
	const spectrum_t *sp; // The levels of the bands and channels.
} viewstate_t;

// The bands of the view: VIEW_BANDS, their edges in Hz.
extern const uint32_t view_bands;
extern const float view_edges[];

// The canvas of a track: its static pixels, the slots of the levels and the
// boxes of what changes with the time, tagged.
void view_draw (drawsurf_t *c, const viewtrack_t *t);

// The canvas of a message, two lines, the second possibly empty: no card, an
// empty folder; no slot, no box.
void view_message (drawsurf_t *c, const char *line1, const char *line2);

// Rewrite the slots, and the boxes changed since buffer idx (0 or 1) was last
// updated, in buf, encoded with l from the canvas of track t; full forces the
// boxes, buf being freshly encoded or copied.
void view_update (const drawlayout_t *l, uint32_t *buf, int idx, const viewtrack_t *t,
	const viewstate_t *s, int full);

#endif /* VIEW_H */
