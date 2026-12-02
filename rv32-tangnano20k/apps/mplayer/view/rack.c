// SPDX-License-Identifier: GPL-2.0-only
// 20261202 (c) William Fonkou Tambe

// The artboard "A · Rack": a header (now playing, the title, artist and
// album, the track number, badges of the codec, rate and depth), a panel of
// 28 bars of 20 segments over one-third octave bands from 31.5 Hz to 16 kHz,
// 3 dB a segment, with peaks held, two meters of 28 segments of 1.5 dB for the
// channels, the progress of the track and its times, and a footer of the
// controls; Chakra Petch, as the design draws it with the CSS of 640x480 px
// which this file follows, line box by line box.

#include "view.h"

#if MPLAYER_VIEW == MPLAYER_VIEW_RACK

#include <stdio.h>
#include <string.h>

extern const drawfont_t font_rtitle22, font_rsub13, font_rlabel11, font_rdigit11, font_rtime18;

#define BG DRAW_HEX(0x0B0E13)
#define FG DRAW_HEX(0xE8EDF4)
#define MUTED DRAW_HEX(0x8FA0B5)
#define PANEL DRAW_HEX(0x11161E)
#define RULE DRAW_HEX(0x222B38)
#define UNLIT DRAW_HEX(0x1B2430)
#define GREEN DRAW_HEX(0x2BD9A6)
#define YELLOW DRAW_HEX(0xF5C12E)
#define RED DRAW_HEX(0xFF5E52)
#define CAP DRAW_HEX(0xF4F7FB)
#define BADGE DRAW_HEX(0xC3CEDB)
#define BADGEBORDER DRAW_HEX(0x344154)
#define KEYBORDER DRAW_HEX(0x3A4758)
#define TRACK DRAW_HEX(0x2A3442)

// The bands: one-third octave, nominal centers from 31.5 Hz to 16 kHz, their
// edges at 1000 Hz * 2**((k - 15.5)/3).
const uint32_t view_bands = 28;
const float view_edges[29] = {
	27.84f, 35.08f, 44.19f, 55.68f, 70.15f, 88.39f, 111.4f, 140.3f, 176.8f, 222.7f,
	280.6f, 353.6f, 445.4f, 561.2f, 707.1f, 890.9f, 1122.f, 1414.f, 1782.f, 2245.f,
	2828.f, 3564.f, 4490.f, 5657.f, 7127.f, 8980.f, 11310.f, 14250.f, 17960.f,
};

// The slots: segment s (0 at the bottom) of bar b, then the segments of the
// meters; the boxes.
#define SLOTBAR(b, s) ((b) * 20 + (s))
#define SLOTMETER(m, i) (560 + ((m) * 28) + (i))
enum { BOXPROGRESS, BOXELAPSED, BOXSTATE };

// The geometry of the bars and meters, the boxes.
#define BARX 60
#define BARBOTTOM 329 // The line below the lowest segment.
#define METERY0 372
#define METERY1 386
#define PROGX 60
#define PROGY 408
#define PROGW 556
#define PROGH 4
#define ELAPSEDX 60
#define ELAPSEDY 416
#define ELAPSEDW 68
#define ELAPSEDH 24
#define STATEX 302
#define STATEY 423
#define STATEW 72
#define STATEH 15

// The pixels of the largest box, which each box's drawing uses in turn.
#define MAX2(A, B) (((A) > (B)) ? (A) : (B))
#define BOXPX MAX2(MAX2((PROGW * PROGH), (ELAPSEDW * ELAPSEDH)), (STATEW * STATEH))

// Letter-spacings, in 1/64 px, from the design's em: 0.16, 0.06, 0.08 at 11 px.
#define LS16 113
#define LS06 42
#define LS08 56

static drawfont_t spaced (const drawfont_t *f, int16_t spacing) {
	drawfont_t g = *f;
	g.spacing = spacing;
	return g;
}

// Text whose right edge is at x, in 1/64 px.
static int32_t rtext (drawsurf_t *c, const drawfont_t *f, int32_t x, int32_t y, uint32_t color,
	const char *s, int flags) {
	int32_t w = draw_textwidth(f, s, flags);
	draw_text(c, f, (x - w), y, color, s, flags, 0);
	return w;
}

// Text centered on x, in 1/64 px.
static void ctext (drawsurf_t *c, const drawfont_t *f, int32_t x, int32_t y, uint32_t color,
	const char *s, int flags) {
	draw_text(c, f, (x - (draw_textwidth(f, s, flags) / 2)), y, color, s, flags, 0);
}

// A time, minutes and seconds, hours when there are.
static void hms (char *b, size_t n, uint32_t ms) {
	uint32_t s = (ms / 1000);
	if (s >= 3600)
		snprintf(b, n, "%u:%02u:%02u", (unsigned)(s / 3600), (unsigned)((s / 60) % 60), (unsigned)(s % 60));
	else
		snprintf(b, n, "%02u:%02u", (unsigned)(s / 60), (unsigned)(s % 60));
}

// A badge: its text with a padding of 1 px and 6 px, within a border of 1 px;
// its right edge at x, its top at y; return its width.
static int badge (drawsurf_t *c, int x, int y, const char *s) {
	drawfont_t f = spaced(&font_rlabel11, LS06);
	int tw = ((draw_textwidth(&f, s, 0) + 63) >> 6);
	int w = (tw + 14);
	draw_fill(c, (x - w), y, w, 18, BADGEBORDER);
	draw_fill(c, (x - w + 1), (y + 1), (w - 2), 16, BG);
	draw_text(c, &f, ((x - w + 7) << 6), (draw_baseline(&f, (y + 2), 14)), BADGE, s, 0, 0);
	return w;
}

// A key of the footer: its text within a padding of 0 and 5 px and a border of
// 1 px; at x, in 1/64 px; return the x of its right edge, in 1/64 px.
static int32_t key (drawsurf_t *c, int32_t x, int top, int32_t base, const char *s) {
	drawfont_t f = spaced(&font_rlabel11, LS08);
	int32_t tw = draw_textwidth(&f, s, 0);
	int px = ((x + 32) >> 6), w = (((tw + 63) >> 6) + 12);
	draw_fill(c, px, top, w, 16, KEYBORDER);
	draw_fill(c, (px + 1), (top + 1), (w - 2), 14, PANEL);
	draw_text(c, &f, ((px + 6) << 6), base, FG, s, 0, 0);
	return ((px + w) << 6);
}

static uint32_t segcolor (uint32_t s) {
	return ((s < 12) ? GREEN : ((s < 17) ? YELLOW : RED));
}

void view_draw (drawsurf_t *c, const viewtrack_t *t) {
	char b[64];
	drawfont_t l16 = spaced(&font_rlabel11, LS16), l08 = spaced(&font_rlabel11, LS08);
	draw_fill(c, 0, 0, DRAW_W, DRAW_H, BG);

	// The header: on the right, the track number then the badges, whose
	// width leaves the room of the title on the left.
	snprintf(b, sizeof(b), "%02u / %02u", (unsigned)t->index, (unsigned)t->count);
	int32_t base = draw_baseline(&font_rtitle22, 12, 26);
	int32_t x = ((616 << 6) - rtext(c, &font_rtitle22, (616 << 6), base, FG, b, 0) - (8 << 6));
	int32_t right = (x - draw_textwidth(&l16, "TRACK", 0));
	rtext(c, &l16, x, base, MUTED, "TRACK", 0);
	int bx = 616, by = 44;
	if (t->kbps)
		snprintf(b, sizeof(b), "%u kbps", (unsigned)t->kbps);
	else
		snprintf(b, sizeof(b), "%u-bit", (unsigned)t->bits);
	bx -= (badge(c, bx, by, b) + 6);
	if (t->rate % 1000)
		snprintf(b, sizeof(b), "%u.%u kHz", (unsigned)(t->rate / 1000), (unsigned)((t->rate % 1000) / 100));
	else
		snprintf(b, sizeof(b), "%u kHz", (unsigned)(t->rate / 1000));
	bx -= (badge(c, bx, by, b) + 6);
	bx -= badge(c, bx, by, t->codec);
	if ((bx << 6) < right)
		right = (bx << 6);
	int32_t maxw = (right - (16 << 6) - (24 << 6));
	draw_text(c, &l16, (24 << 6), draw_baseline(&l16, 12, 14), MUTED, "NOW PLAYING", 0, 0);
	draw_text(c, &font_rtitle22, (24 << 6), draw_baseline(&font_rtitle22, 28, 26), FG, t->title,
		DRAW_ELLIPSIS, maxw);
	char sub[sizeof(t->artist) + sizeof(t->album) + 8];
	if (t->artist[0] && t->album[0])
		snprintf(sub, sizeof(sub), "%s \xc2\xb7 %s", t->artist, t->album);
	else
		snprintf(sub, sizeof(sub), "%s", (t->artist[0] ? t->artist : t->album));
	draw_text(c, &font_rsub13, (24 << 6), draw_baseline(&font_rsub13, 56, 16), MUTED, sub, DRAW_ELLIPSIS, maxw);

	// The panel: the dB scale, the bars, the frequencies.
	draw_fill(c, 0, 76, DRAW_W, 284, PANEL);
	draw_fill(c, 0, 76, DRAW_W, 1, RULE);
	draw_fill(c, 0, 359, DRAW_W, 1, RULE);
	static const char *const dbs[5] = {"0", "-12", "-24", "-36", "-48"};
	for (int i = 0; i < 5; ++i)
		rtext(c, &font_rdigit11, (52 << 6), draw_baseline(&font_rdigit11, (89 + (48 * i)), 11), MUTED, dbs[i], 0);
	for (int bb = 0; bb < 28; ++bb)
		for (int s = 0; s < 20; ++s)
			draw_fill(c, (BARX + (20 * bb)), (BARBOTTOM - (12 * s) - 10), 16, 10, DRAW_SLOT(SLOTBAR(bb, s)));
	static const char *const hz[10] = {"31", "63", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"};
	for (int i = 0; i < 10; ++i)
		ctext(c, &font_rdigit11, ((68 + (60 * i)) << 6), draw_baseline(&font_rdigit11, 337, 16), MUTED, hz[i], 0);

	// The meters.
	for (int m = 0; m < 2; ++m) {
		int y = (m ? METERY1 : METERY0);
		rtext(c, &font_rlabel11, (52 << 6), draw_baseline(&font_rlabel11, y, 8), MUTED, (m ? "R" : "L"), 0);
		for (int i = 0; i < 28; ++i)
			draw_fill(c, (BARX + (20 * i)), y, 16, 8, DRAW_SLOT(SLOTMETER(m, i)));
	}

	// The progress, the times and the state.
	draw_fill(c, PROGX, PROGY, PROGW, PROGH, DRAW_BOX(BOXPROGRESS));
	draw_fill(c, ELAPSEDX, ELAPSEDY, ELAPSEDW, ELAPSEDH, DRAW_BOX(BOXELAPSED));
	draw_fill(c, STATEX, STATEY, STATEW, STATEH, DRAW_BOX(BOXSTATE));
	if (t->duration) {
		hms(b, sizeof(b), t->duration);
		rtext(c, &font_rsub13, (616 << 6), draw_baseline(&font_rtime18, 418, 20), MUTED, b, DRAW_TABULAR);
	}

	// The footer.
	draw_fill(c, 0, 452, DRAW_W, 28, PANEL);
	draw_fill(c, 0, 452, DRAW_W, 1, RULE);
	// The keys, 16 px high, centered in the 27 px below the rule, and the
	// labels share the baseline of the keys' line boxes of 14 px.
	int32_t fb = draw_baseline(&l08, 460, 14);
	x = (24 << 6);
	x = key(c, x, 459, fb, "S1") + (6 << 6);
	x += draw_text(c, &l08, x, fb, MUTED, "PLAY / PAUSE", 0, 0) + (18 << 6);
	x = key(c, x, 459, fb, "S2") + (6 << 6);
	x += draw_text(c, &l08, x, fb, MUTED, "NEXT", 0, 0) + (18 << 6);
	x = key(c, x, 459, fb, "HOLD S2") + (6 << 6);
	draw_text(c, &l08, x, fb, MUTED, "PREV", 0, 0);
	rtext(c, &l08, (616 << 6), fb, MUTED, "28 BANDS \xc2\xb7 1/3 OCTAVE", 0);
}

void view_message (drawsurf_t *c, const char *line1, const char *line2) {
	drawfont_t l16 = spaced(&font_rlabel11, LS16);
	draw_fill(c, 0, 0, DRAW_W, DRAW_H, BG);
	draw_text(c, &l16, (24 << 6), draw_baseline(&l16, 12, 14), MUTED, "NOW PLAYING", 0, 0);
	draw_fill(c, 0, 76, DRAW_W, 284, PANEL);
	draw_fill(c, 0, 76, DRAW_W, 1, RULE);
	draw_fill(c, 0, 359, DRAW_W, 1, RULE);
	ctext(c, &font_rtitle22, (320 << 6), draw_baseline(&font_rtitle22, 196, 26), FG, line1, 0);
	if (line2 && line2[0])
		ctext(c, &font_rsub13, (320 << 6), draw_baseline(&font_rsub13, 228, 16), MUTED, line2, 0);
}

// What the boxes of each buffer show, so that only those which changed get
// rewritten.
static int32_t shown[2][3];

void view_update (const drawlayout_t *l, uint32_t *buf, int idx, const viewtrack_t *t,
	const viewstate_t *s, int full) {
	static uint32_t px[BOXPX];
	const spectrum_t *sp = s->sp;
	for (uint32_t bb = 0; bb < 28; ++bb) {
		uint32_t k = (((uint32_t)sp->level[bb] * 20 + 32768) >> 16);
		uint32_t p = (((uint32_t)sp->peak[bb] * 20 + 32768) >> 16);
		if (k > 20)
			k = 20;
		if (p < k)
			p = k;
		if (p > 19)
			p = 19;
		int cap = (sp->peak[bb] > (SPECTRUM_ONE / 50));
		for (uint32_t i = 0; i < 20; ++i)
			draw_slot(l, buf, SLOTBAR(bb, i), ((cap && i == p) ? CAP : ((i < k) ? segcolor(i) : UNLIT)));
	}
	for (int m = 0; m < 2; ++m) {
		// 1.5 dB a segment from -42 dB: a level of 0 is -60 dB, SPECTRUM_ONE 0 dB.
		int32_t v = (m ? sp->right : sp->left);
		int32_t k = ((((int64_t)v * 40) + 32768) >> 16) - 12;
		if (k < 0)
			k = 0;
		if (k > 28)
			k = 28;
		for (int32_t i = 0; i < 28; ++i)
			draw_slot(l, buf, SLOTMETER(m, i), ((i < k) ? ((i < 20) ? GREEN : ((i < 25) ? YELLOW : RED)) : UNLIT));
	}

	int32_t fill = (t->duration ? (int32_t)(((uint64_t)s->elapsed * PROGW) / t->duration) : 0);
	if (fill > PROGW)
		fill = PROGW;
	if (full || fill != shown[idx][BOXPROGRESS]) {
		for (int y = 0; y < PROGH; ++y)
			for (int x = 0; x < PROGW; ++x)
				px[(y * PROGW) + x] = ((x < fill) ? FG : TRACK);
		draw_box(l, buf, BOXPROGRESS, px);
		shown[idx][BOXPROGRESS] = fill;
	}
	int32_t sec = (int32_t)(s->elapsed / 1000);
	if (full || sec != shown[idx][BOXELAPSED]) {
		char b[16];
		drawsurf_t c = {px, ELAPSEDW, ELAPSEDH, ELAPSEDW};
		draw_fill(&c, 0, 0, ELAPSEDW, ELAPSEDH, BG);
		hms(b, sizeof(b), s->elapsed);
		draw_text(&c, &font_rtime18, 0, (draw_baseline(&font_rtime18, 418, 20) - (ELAPSEDY << 6)), FG, b,
			DRAW_TABULAR, 0);
		draw_box(l, buf, BOXELAPSED, px);
		shown[idx][BOXELAPSED] = sec;
	}
	if (full || s->paused != shown[idx][BOXSTATE]) {
		drawfont_t l16 = spaced(&font_rlabel11, LS16);
		drawsurf_t c = {px, STATEW, STATEH, STATEW};
		draw_fill(&c, 0, 0, STATEW, STATEH, BG);
		ctext(&c, &l16, ((STATEW / 2) << 6), (draw_baseline(&font_rtime18, 418, 20) - (STATEY << 6)), MUTED,
			(s->paused ? "PAUSED" : "PLAYING"), 0);
		draw_box(l, buf, BOXSTATE, px);
		shown[idx][BOXSTATE] = s->paused;
	}
}

#endif /* MPLAYER_VIEW == MPLAYER_VIEW_RACK */
