// SPDX-License-Identifier: GPL-2.0-only
// 20261202 (c) William Fonkou Tambe

// The fixed-layout run encoding of the frames, and text; draw.h describes it.

#include <stddef.h>
#include <stdint.h>

#include "draw.h"

void (*draw_yield) (void);

void draw_fill (drawsurf_t *s, int x, int y, int w, int h, uint32_t item) {
	if (x < 0) {
		w += x;
		x = 0;
	}
	if (y < 0) {
		h += y;
		y = 0;
	}
	if ((x + w) > s->w)
		w = (s->w - x);
	if ((y + h) > s->h)
		h = (s->h - y);
	for (int j = 0; j < h; ++j) {
		if (draw_yield && !(j & 15))
			draw_yield();
		uint32_t *p = &s->px[((y + j) * s->stride) + x];
		for (int i = 0; i < w; ++i)
			p[i] = item;
	}
}

// The next code point of a UTF-8 string, U+FFFD for an invalid sequence.
static uint32_t utf8next (const char **sp) {
	const uint8_t *s = (const uint8_t *)*sp;
	uint32_t c = *s++, n, cp;
	if (c < 0x80) {
		*sp = (const char *)s;
		return c;
	}
	if (c >= 0xf0 && c < 0xf8) {
		n = 3;
		cp = (c & 0x07);
	} else if (c >= 0xe0) {
		n = 2;
		cp = (c & 0x0f);
	} else if (c >= 0xc2 && c < 0xe0) {
		n = 1;
		cp = (c & 0x1f);
	} else {
		*sp = (const char *)s;
		return 0xfffd;
	}
	for (uint32_t i = 0; i < n; ++i) {
		if ((*s & 0xc0) != 0x80) {
			*sp = (const char *)s;
			return 0xfffd;
		}
		cp = ((cp << 6) | (*s++ & 0x3f));
	}
	*sp = (const char *)s;
	return cp;
}

static const drawglyph_t *glyph (const drawfont_t *f, uint32_t cp) {
	int lo = 0, hi = ((int)f->count - 1);
	while (lo <= hi) {
		int m = ((lo + hi) >> 1);
		uint32_t v = f->glyphs[m].cp;
		if (v == cp)
			return &f->glyphs[m];
		if (v < cp)
			lo = (m + 1);
		else
			hi = (m - 1);
	}
	return NULL;
}

// The glyph drawn for cp: '?' when cp has none, then a space.
static const drawglyph_t *glyphor (const drawfont_t *f, uint32_t cp) {
	const drawglyph_t *g = glyph(f, cp);
	if (!g)
		g = glyph(f, '?');
	if (!g)
		g = glyph(f, ' ');
	return g;
}

static inline int isdig (uint32_t cp) {
	return (cp >= '0' && cp <= '9');
}

// The advance of a glyph of cp, letter-spacing included, in 1/64 px.
static int32_t advance (const drawfont_t *f, const drawglyph_t *g, uint32_t cp, int flags) {
	if (!g)
		return 0;
	int32_t a = (((flags & DRAW_TABULAR) && isdig(cp)) ? f->digitadv : g->adv);
	return (a + f->spacing);
}

int32_t draw_textwidth (const drawfont_t *f, const char *utf8, int flags) {
	int32_t w = 0;
	while (*utf8) {
		uint32_t cp = utf8next(&utf8);
		w += advance(f, glyphor(f, cp), cp, flags);
	}
	return w;
}

static inline uint32_t blend (uint32_t bg, uint32_t fg, uint32_t c) {
	uint32_t o = 0;
	for (int sh = 0; sh < 24; sh += 8) {
		int32_t b = ((bg >> sh) & 0xff), d = ((int32_t)((fg >> sh) & 0xff) - b);
		int32_t v = (b + (((d * (int32_t)c * 4369) + 32768) >> 16));
		o |= ((uint32_t)v << sh);
	}
	return o;
}

// Draw a glyph, its pen at x and baseline at y, in 1/64 px.
static void drawglyph (drawsurf_t *s, const drawfont_t *f, const drawglyph_t *g, int32_t x, int32_t y,
	uint32_t color) {
	int px = (int)((x + 32) >> 6) + g->left, py = (int)((y + 32) >> 6) - g->top;
	const uint8_t *b = &f->bits[g->off];
	int rb = ((g->w + 1) >> 1);
	for (int j = 0; j < g->h; ++j, b += rb) {
		int yy = (py + j);
		if (yy < 0 || yy >= s->h)
			continue;
		uint32_t *row = &s->px[yy * s->stride];
		for (int i = 0; i < g->w; ++i) {
			int xx = (px + i);
			uint32_t c = ((b[i >> 1] >> ((i & 1) * 4)) & 0xf);
			if (!c || xx < 0 || xx >= s->w || (row[xx] & 0xc0000000u))
				continue;
			row[xx] = ((c == 15) ? color : blend(row[xx], color, c));
		}
	}
}

int32_t draw_text (drawsurf_t *s, const drawfont_t *f, int32_t x, int32_t y, uint32_t color,
	const char *utf8, int flags, int32_t maxw) {
	if (draw_yield)
		draw_yield();
	const char *stop = NULL;
	const drawglyph_t *ell = NULL;
	if ((flags & DRAW_ELLIPSIS) && draw_textwidth(f, utf8, flags) > maxw) {
		// The longest start of the text which leaves room for an ellipsis.
		ell = glyph(f, 0x2026);
		int32_t ew = (ell ? advance(f, ell, 0x2026, flags) : (3 * advance(f, glyphor(f, '.'), '.', flags)));
		int32_t w = 0;
		const char *p = utf8;
		stop = utf8;
		while (*p) {
			uint32_t cp = utf8next(&p);
			w += advance(f, glyphor(f, cp), cp, flags);
			if ((w + ew) > maxw)
				break;
			stop = p;
		}
	}
	int32_t x0 = x;
	while (*utf8 && (!stop || utf8 < stop)) {
		uint32_t cp = utf8next(&utf8);
		const drawglyph_t *g = glyphor(f, cp);
		if (!g)
			continue;
		int32_t a = advance(f, g, cp, flags);
		int32_t gx = x;
		if ((flags & DRAW_TABULAR) && isdig(cp))
			gx += ((f->digitadv - g->adv) / 2);
		drawglyph(s, f, g, gx, y, color);
		x += a;
	}
	if (stop) {
		if (ell) {
			drawglyph(s, f, ell, x, y, color);
			x += advance(f, ell, 0x2026, flags);
		} else {
			const drawglyph_t *d = glyphor(f, '.');
			for (int k = 0; k < 3 && d; ++k) {
				drawglyph(s, f, d, x, y, color);
				x += advance(f, d, '.', flags);
			}
		}
	}
	return (x - x0);
}

// The pixel word of a run of n pixels, 1 to 255, of color c.
#define WORD(n, c) (((((uint32_t)(n) - 2) & 0xff) << 24) | ((c) & 0xffffff))

// The canvas is read once: the records of the slots are kept in the order of
// the frame, each with its slot, then sorted by slot into l->slotrec[], the
// records of a slot keeping their order.
uint32_t draw_encode (drawlayout_t *l, const drawsurf_t *c, uint32_t *buf) {
	static uint32_t cnt[DRAW_MAXSLOT], rec[2 * DRAW_MAXREC];
	uint32_t o = 0, nrec = 0, nslot = 0;
	for (uint32_t i = 0; i < DRAW_MAXSLOT; ++i)
		cnt[i] = 0;
	for (int b = 0; b < DRAW_MAXBOX; ++b)
		l->box[b].h = 0;
	for (int y = 0; y < c->h; ++y) {
		if (draw_yield && !(y & 15))
			draw_yield();
		const uint32_t *row = &c->px[y * c->stride];
		int x = 0;
		while (x < c->w) {
			uint32_t it = row[x];
			int n = 1;
			while ((x + n) < c->w && row[x + n] == it)
				++n;
			if (it & 0x80000000u) {
				uint32_t id = (it & 0xffffff);
				if (id >= DRAW_MAXSLOT)
					return 0;
				for (int k = 0; k < n; k += 255) {
					int m = (((n - k) > 255) ? 255 : (n - k));
					if (nrec == DRAW_MAXREC)
						return 0;
					buf[o] = WORD(m, 0);
					rec[2 * nrec] = id;
					rec[(2 * nrec) + 1] = (((uint32_t)WORD(m, 0) & 0xff000000u) | o);
					++nrec;
					++cnt[id];
					++o;
				}
				if ((id + 1) > nslot)
					nslot = (id + 1);
			} else if (it & 0x40000000u) {
				uint32_t id = (it & 0xffff);
				drawboxrec_t *bx = &l->box[(id < DRAW_MAXBOX) ? id : 0];
				if (id >= DRAW_MAXBOX || (bx->h && (bx->x != x || bx->w != n || (bx->y + bx->h) != y)))
					return 0;
				if (!bx->h) {
					bx->x = x;
					bx->y = y;
					bx->w = n;
					bx->lineoff = &l->lineoff[id * DRAW_H];
				}
				bx->lineoff[bx->h++] = o;
				for (int k = 0; k < n; ++k)
					buf[o++] = WORD(1, 0);
			} else {
				for (int k = 0; k < n; k += 255) {
					int m = (((n - k) > 255) ? 255 : (n - k));
					buf[o++] = WORD(m, it);
				}
			}
			x += n;
		}
	}
	uint32_t first = 0;
	for (uint32_t i = 0; i < nslot; ++i) {
		l->slotfirst[i] = first;
		first += cnt[i];
		cnt[i] = l->slotfirst[i];
	}
	l->slotfirst[nslot] = first;
	for (uint32_t k = 0; k < nrec; ++k)
		l->slotrec[cnt[rec[2 * k]]++] = rec[(2 * k) + 1];
	l->nslot = nslot;
	l->words = o;
	return o;
}

void draw_box (const drawlayout_t *l, uint32_t *buf, uint32_t id, const uint32_t *px) {
	const drawboxrec_t *b = &l->box[id];
	for (int j = 0; j < b->h; ++j) {
		uint32_t *d = &buf[b->lineoff[j]];
		const uint32_t *s = &px[j * b->w];
		for (int i = 0; i < b->w; ++i)
			d[i] = (0xff000000u | s[i]);
	}
}
