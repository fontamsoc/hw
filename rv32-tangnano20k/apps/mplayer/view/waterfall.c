// SPDX-License-Identifier: GPL-2.0-only
// 20261202 (c) William Fonkou Tambe

// The artboard "C · Waterfall": a header (the title, a line of the artist,
// album, codec and track number, the times), the progress, 62 bars over bands
// of 23 per decade from 31.6 Hz to 15.7 kHz, a spectrogram of their last 67
// frames, newest on top, in a palette of 10 steps of 6 dB, two meters of the
// channels over 60 dB, the palette's scale, and a footer of the state and the
// controls; IBM Plex Sans and Mono, as the design draws them with the CSS of
// 640x480 px which this file follows, line box by line box.

#include "view.h"

#if MPLAYER_VIEW == MPLAYER_VIEW_WATERFALL

#include <stdio.h>
#include <string.h>

static_assert((DRAW_MAXSLOT >= 9802), "DRAW_MAXSLOT holds the slots of the waterfall");

extern const drawfont_t font_wtitle20, font_winfo12, font_wtime24, font_wlabel11;

#define BG DRAW_HEX(0x08070F)
#define FG DRAW_HEX(0xEFEDF7)
#define MUTED DRAW_HEX(0xA9A5BC)
#define TRACK DRAW_HEX(0x2A2740)
#define PROGRESS DRAW_HEX(0xFB9B06)
#define METER DRAW_HEX(0x17152A)

static const uint32_t pal[10] = {
	DRAW_HEX(0x0D0B1E), DRAW_HEX(0x1B0C41), DRAW_HEX(0x4A0C6B), DRAW_HEX(0x781C6D), DRAW_HEX(0xA52C60),
	DRAW_HEX(0xCF4446), DRAW_HEX(0xED6925), DRAW_HEX(0xFB9B06), DRAW_HEX(0xF7D13D), DRAW_HEX(0xFCFFA4),
};

// The bands: 23 per decade, their edges at 31.6 Hz * 10**(k/23).
const uint32_t view_bands = 62;
const float view_edges[63] = {
	31.6f, 34.93f, 38.61f, 42.67f, 47.16f, 52.13f, 57.62f, 63.68f, 70.39f, 77.8f,
	85.99f, 95.05f, 105.1f, 116.1f, 128.3f, 141.9f, 156.8f, 173.3f, 191.6f, 211.7f,
	234.f, 258.7f, 285.9f, 316.f, 349.3f, 386.1f, 426.7f, 471.6f, 521.3f, 576.2f,
	636.8f, 703.9f, 778.f, 859.9f, 950.5f, 1051.f, 1161.f, 1283.f, 1419.f, 1568.f,
	1733.f, 1916.f, 2117.f, 2340.f, 2587.f, 2859.f, 3160.f, 3493.f, 3861.f, 4267.f,
	4716.f, 5213.f, 5762.f, 6368.f, 7039.f, 7780.f, 8599.f, 9505.f, 10510.f, 11610.f,
	12830.f, 14190.f, 15680.f,
};

#define NB 62
#define ROWS 67
#define BARH 80
#define METERH 344

// The slots: line j (0 at the top) of bar b; cell b of spectrogram row r (0 at
// the top); line j of the meter m; the boxes.
#define SLOTBAR(b, j) (((b) * BARH) + (j))
#define SLOTCELL(r, b) ((NB * BARH) + ((r) * NB) + (b))
#define SLOTMETER(m, j) ((NB * BARH) + (ROWS * NB) + ((m) * METERH) + (j))
enum { BOXPROGRESS, BOXELAPSED, BOXSTATE };

#define BARX 16
#define BARY 72
#define CELLY 172
#define METERX0 528
#define METERX1 544
#define METERY 72
#define PROGX 16
#define PROGY 64
#define PROGW 608
#define PROGH 2
#define ELAPSEDW 104
#define ELAPSEDY 10
#define ELAPSEDH 32
#define STATEX 16
#define STATEY 452
#define STATEW 48
#define STATEH 16

// The pixels of the largest box, which each box's drawing uses in turn.
#define MAX2(A, B) (((A) > (B)) ? (A) : (B))
#define BOXPX MAX2(MAX2((PROGW * PROGH), (ELAPSEDW * ELAPSEDH)), (STATEW * STATEH))

// Where the elapsed time's box is, which the width of the total sets.
static int elapsedx;

static int32_t rtext (drawsurf_t *c, const drawfont_t *f, int32_t x, int32_t y, uint32_t color,
	const char *s, int flags) {
	int32_t w = draw_textwidth(f, s, flags);
	draw_text(c, f, (x - w), y, color, s, flags, 0);
	return w;
}

static void ctext (drawsurf_t *c, const drawfont_t *f, int32_t x, int32_t y, uint32_t color, const char *s) {
	draw_text(c, f, (x - (draw_textwidth(f, s, 0) / 2)), y, color, s, 0, 0);
}

static void hms (char *b, size_t n, uint32_t ms) {
	uint32_t s = (ms / 1000);
	if (s >= 3600)
		snprintf(b, n, "%u:%02u:%02u", (unsigned)(s / 3600), (unsigned)((s / 60) % 60), (unsigned)(s % 60));
	else
		snprintf(b, n, "%02u:%02u", (unsigned)(s / 60), (unsigned)(s % 60));
}

// The baseline of the header's right group: its line boxes aligned on their
// baselines, the time's of 28 px setting it.
#define TIMEBASE draw_baseline(&font_wtime24, 12, 28)
#define FOOTBASE draw_baseline(&font_wlabel11, 440, 40)

void view_draw (drawsurf_t *c, const viewtrack_t *t) {
	char b[64];
	draw_fill(c, 0, 0, DRAW_W, DRAW_H, BG);

	// The header: on the right, " / total" then the elapsed time's box.
	int32_t x = (624 << 6);
	if (t->duration) {
		char d[24];
		hms(d, sizeof(d), t->duration);
		snprintf(b, sizeof(b), "/ %s", d);
		x -= (rtext(c, &font_winfo12, x, TIMEBASE, MUTED, b, 0) + (6 << 6));
	}
	elapsedx = ((x >> 6) - ELAPSEDW);
	draw_fill(c, elapsedx, ELAPSEDY, ELAPSEDW, ELAPSEDH, DRAW_BOX(BOXELAPSED));
	int32_t maxw = (((elapsedx + ELAPSEDW - 72 - 16) - 16) << 6);
	draw_text(c, &font_wtitle20, (16 << 6), draw_baseline(&font_wtitle20, 12, 24), FG, t->title, DRAW_ELLIPSIS, maxw);
	char info[sizeof(t->artist) + sizeof(t->album) + 64], q[32];
	if (t->kbps)
		snprintf(q, sizeof(q), "%u kbps", (unsigned)t->kbps);
	else
		snprintf(q, sizeof(q), "%u-bit", (unsigned)t->bits);
	if (t->rate % 1000)
		snprintf(b, sizeof(b), "%s %u.%u kHz %s", t->codec, (unsigned)(t->rate / 1000),
			(unsigned)((t->rate % 1000) / 100), q);
	else
		snprintf(b, sizeof(b), "%s %u kHz %s", t->codec, (unsigned)(t->rate / 1000), q);
	info[0] = 0;
	if (t->artist[0])
		snprintf(info, sizeof(info), "%s \xc2\xb7 ", t->artist);
	if (t->album[0])
		snprintf((info + strlen(info)), (sizeof(info) - strlen(info)), "%s \xc2\xb7 ", t->album);
	snprintf((info + strlen(info)), (sizeof(info) - strlen(info)), "%s \xc2\xb7 %02u/%02u", b,
		(unsigned)t->index, (unsigned)t->count);
	draw_text(c, &font_winfo12, (16 << 6), draw_baseline(&font_winfo12, 38, 16), MUTED, info, DRAW_ELLIPSIS,
		((624 - 16) << 6));

	draw_fill(c, PROGX, PROGY, PROGW, PROGH, DRAW_BOX(BOXPROGRESS));

	// The bars, their scale, the spectrogram.
	for (int bb = 0; bb < NB; ++bb)
		for (int j = 0; j < BARH; ++j)
			draw_fill(c, (BARX + (8 * bb)), (BARY + j), 6, 1, DRAW_SLOT(SLOTBAR(bb, j)));
	int32_t lb = draw_baseline(&font_wlabel11, 152, 20);
	draw_text(c, &font_wlabel11, (16 << 6), lb, MUTED, "Hz", 0, 0);
	ctext(c, &font_wlabel11, ((16 + 92) << 6), lb, MUTED, "100");
	ctext(c, &font_wlabel11, ((16 + 276) << 6), lb, MUTED, "1k");
	ctext(c, &font_wlabel11, ((16 + 458) << 6), lb, MUTED, "10k");
	for (int r = 0; r < ROWS; ++r)
		for (int bb = 0; bb < NB; ++bb)
			draw_fill(c, (BARX + (8 * bb)), (CELLY + (4 * r)), 8, 4, DRAW_SLOT(SLOTCELL(r, bb)));

	// The meters, then the palette's scale: 10 steps of 10% of 268 px from
	// the bottom.
	for (int m = 0; m < 2; ++m) {
		int mx = (m ? METERX1 : METERX0);
		for (int j = 0; j < METERH; ++j)
			draw_fill(c, mx, (METERY + j), 12, 1, DRAW_SLOT(SLOTMETER(m, j)));
		ctext(c, &font_wlabel11, ((mx + 6) << 6), draw_baseline(&font_wlabel11, 420, 20), MUTED, (m ? "R" : "L"));
	}
	for (int y = 0; y < 268; ++y) {
		int k = (((268 - 1 - y) * 10) / 268);
		draw_fill(c, 572, (CELLY + y), 12, 1, pal[k]);
	}
	draw_text(c, &font_wlabel11, (590 << 6), draw_baseline(&font_wlabel11, 170, 12), MUTED, "0 dB", 0, 0);
	draw_text(c, &font_wlabel11, (590 << 6), draw_baseline(&font_wlabel11, 255, 12), MUTED, "-20", 0, 0);
	draw_text(c, &font_wlabel11, (590 << 6), draw_baseline(&font_wlabel11, 345, 12), MUTED, "-40", 0, 0);
	draw_text(c, &font_wlabel11, (590 << 6), draw_baseline(&font_wlabel11, 430, 12), MUTED, "-60", 0, 0);

	// The footer: the state's box, then the controls, 14 px apart.
	draw_fill(c, STATEX, STATEY, STATEW, STATEH, DRAW_BOX(BOXSTATE));
	int32_t g = (5 << 6), sp = (14 << 6);
	x = ((STATEX << 6) + draw_textwidth(&font_wlabel11, "playing", 0) + sp);
	x += draw_text(c, &font_wlabel11, x, FOOTBASE, FG, "S1", 0, 0) + g;
	x += draw_text(c, &font_wlabel11, x, FOOTBASE, MUTED, "play/pause", 0, 0) + sp;
	x += draw_text(c, &font_wlabel11, x, FOOTBASE, FG, "S2", 0, 0) + g;
	x += draw_text(c, &font_wlabel11, x, FOOTBASE, MUTED, "next", 0, 0) + sp;
	x += draw_text(c, &font_wlabel11, x, FOOTBASE, FG, "hold S2", 0, 0) + g;
	draw_text(c, &font_wlabel11, x, FOOTBASE, MUTED, "prev", 0, 0);
	rtext(c, &font_wlabel11, (624 << 6), FOOTBASE, MUTED, "62 bands \xc2\xb7 4.5 s history", 0);
}

// The box of a message, the spectrogram's size, centered in the frame; its
// two lines, in line boxes of 24 px and 16 px, 6 px apart, centered in it.
#define MSGW (NB * 8)
#define MSGH (ROWS * 4)
#define MSGX ((DRAW_W - MSGW) / 2)
#define MSGY ((DRAW_H - MSGH) / 2)
#define MSGTOP (MSGY + ((MSGH - (24 + 6 + 16)) / 2))

void view_message (drawsurf_t *c, const char *line1, const char *line2) {
	draw_fill(c, 0, 0, DRAW_W, DRAW_H, BG);
	draw_fill(c, MSGX, MSGY, MSGW, MSGH, pal[0]);
	ctext(c, &font_wtitle20, ((MSGX + (MSGW / 2)) << 6), draw_baseline(&font_wtitle20, MSGTOP, 24), FG, line1);
	if (line2 && line2[0])
		ctext(c, &font_winfo12, ((MSGX + (MSGW / 2)) << 6), draw_baseline(&font_winfo12, (MSGTOP + 30), 16),
			MUTED, line2);
}

// The spectrogram's rows, the palette steps of each band; the newest at head.
static uint8_t hist[ROWS][NB];
static int head;
static int32_t shown[2][3];

static inline uint32_t step (int32_t v) {
	int32_t k = (int32_t)(((int64_t)v * 10) >> 16);
	return ((k < 0) ? 0 : ((k > 9) ? 9 : (uint32_t)k));
}

void view_update (const drawlayout_t *l, uint32_t *buf, int idx, const viewtrack_t *t,
	const viewstate_t *s, int full) {
	static uint32_t px[BOXPX];
	const spectrum_t *sp = s->sp;
	head = ((head + 1) % ROWS);
	for (int bb = 0; bb < NB; ++bb) {
		int32_t v = sp->level[bb];
		hist[head][bb] = (uint8_t)step(v);
		int32_t h = (int32_t)((((int64_t)v * BARH) + 32768) >> 16);
		if (h < 2)
			h = 2;
		uint32_t k = step(v), c = pal[(k < 4) ? 4 : k];
		for (int j = 0; j < BARH; ++j)
			draw_slot(l, buf, SLOTBAR(bb, j), ((j >= (BARH - h)) ? c : BG));
	}
	for (int r = 0; r < ROWS; ++r) {
		const uint8_t *row = hist[(head + ROWS - r) % ROWS];
		for (int bb = 0; bb < NB; ++bb)
			draw_slot(l, buf, SLOTCELL(r, bb), pal[row[bb]]);
	}
	for (int m = 0; m < 2; ++m) {
		int32_t v = (m ? sp->right : sp->left);
		int32_t h = (int32_t)((((int64_t)v * METERH) + 32768) >> 16);
		for (int j = 0; j < METERH; ++j)
			draw_slot(l, buf, SLOTMETER(m, j), ((j >= (METERH - h)) ? FG : METER));
	}

	int32_t fill = (t->duration ? (int32_t)(((uint64_t)s->elapsed * PROGW) / t->duration) : 0);
	if (fill > PROGW)
		fill = PROGW;
	if (full || fill != shown[idx][BOXPROGRESS]) {
		for (int y = 0; y < PROGH; ++y)
			for (int x = 0; x < PROGW; ++x)
				px[(y * PROGW) + x] = ((x < fill) ? PROGRESS : TRACK);
		draw_box(l, buf, BOXPROGRESS, px);
		shown[idx][BOXPROGRESS] = fill;
	}
	int32_t sec = (int32_t)(s->elapsed / 1000);
	if (full || sec != shown[idx][BOXELAPSED]) {
		char b[16];
		drawsurf_t c = {px, ELAPSEDW, ELAPSEDH, ELAPSEDW};
		draw_fill(&c, 0, 0, ELAPSEDW, ELAPSEDH, BG);
		hms(b, sizeof(b), s->elapsed);
		rtext(&c, &font_wtime24, (ELAPSEDW << 6), (TIMEBASE - (ELAPSEDY << 6)), FG, b, DRAW_TABULAR);
		draw_box(l, buf, BOXELAPSED, px);
		shown[idx][BOXELAPSED] = sec;
	}
	if (full || s->paused != shown[idx][BOXSTATE]) {
		drawsurf_t c = {px, STATEW, STATEH, STATEW};
		draw_fill(&c, 0, 0, STATEW, STATEH, BG);
		draw_text(&c, &font_wlabel11, 0, (FOOTBASE - (STATEY << 6)), FG, (s->paused ? "paused" : "playing"), 0, 0);
		draw_box(l, buf, BOXSTATE, px);
		shown[idx][BOXSTATE] = s->paused;
	}
}

#endif /* MPLAYER_VIEW == MPLAYER_VIEW_WATERFALL */
