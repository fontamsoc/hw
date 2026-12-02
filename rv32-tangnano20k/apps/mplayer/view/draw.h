// SPDX-License-Identifier: GPL-2.0-only
// 20261202 (c) William Fonkou Tambe

#ifndef VIEW_DRAW_H
#define VIEW_DRAW_H

#include <stdint.h>

// The frames, as hwdrvfbuf.h describes them: DRAW_W x DRAW_H pixels, each
// pixel word | X: 8 bits | blue: 8 bits | green: 8 bits | red: 8 bits |, a
// pixel word filling ((X+2)&0xff) pixels.
//
// A view draws a frame once, at each track change, into a canvas of
// DRAW_W x DRAW_H items, each either a color 0x00BBGGRR or a tag:
// - DRAW_SLOT(id): the pixels of a slot, which keep their place but change
//   color from frame to frame; on each line, the pixels of a slot follow each
//   other, and take a single pixel word, or one per 255 pixels;
// - DRAW_BOX(id): the pixels of a box, a rectangle redrawn whole when it
//   changes, ie: a time, a label, a progress bar; each of its pixels takes a
//   pixel word of its own.
// draw_encode() then encodes the canvas into a buffer, runs of pixels of a
// same color taking a single pixel word, no run spanning across lines, and
// records where the pixel words of the slots and boxes are; draw_slot() and
// draw_box() rewrite them in a buffer encoded so.

#define DRAW_W 640
#define DRAW_H 480

#define DRAW_RGB(R,G,B) ((uint32_t)((((uint32_t)(B) & 0xffu) << 16) | \
	(((uint32_t)(G) & 0xffu) << 8) | ((uint32_t)(R) & 0xffu)))
// A color from its CSS notation 0xRRGGBB.
#define DRAW_HEX(C) DRAW_RGB(((C) >> 16), ((C) >> 8), (C))

#define DRAW_SLOT(ID) ((uint32_t)(0x80000000u | (ID)))
#define DRAW_BOX(ID) ((uint32_t)(0x40000000u | (ID)))

#ifndef DRAW_MAXSLOT
#define DRAW_MAXSLOT 10240 // Slots per layout.
#endif
#ifndef DRAW_MAXREC
#define DRAW_MAXREC 32768 // Pixel words of the slots per layout.
#endif
#ifndef DRAW_MAXBOX
#define DRAW_MAXBOX 8 // Boxes per layout.
#endif

// A glyph of a font table, which view/mkfont.py generates: its code point,
// its advance in 1/64 px, its bitmap's width and height in pixels, the left
// and top offsets of the bitmap from the pen position on the baseline (top
// positive upwards), and the offset of the bitmap in the font's bits[]: two
// 4-bit coverages per byte, the left pixel in the 4 lsb, each row starting
// on a byte.
typedef struct {
	uint32_t cp;
	uint16_t adv;
	uint8_t w, h;
	int8_t left, top;
	uint32_t off;
} drawglyph_t;

// A font table: its glyphs sorted by code point, their bitmaps, the count of
// glyphs, the ascender and descender in 1/64 px, and the letter-spacing which
// the design gives the text of this font, in 1/64 px; the advance which
// DRAW_TABULAR gives each digit, in 1/64 px: the widest digit's.
typedef struct {
	const drawglyph_t *glyphs;
	const uint8_t *bits;
	uint16_t count;
	uint16_t ascender, descender;
	int16_t spacing;
	uint16_t digitadv;
} drawfont_t;

// A surface of colors: the canvas, or the pixels of a box.
typedef struct {
	uint32_t *px;
	int w, h, stride;
} drawsurf_t;

// Where the pixel words of the slots and boxes of a layout are: for the slot
// id, the records slotrec[slotfirst[id]..slotfirst[id+1]-1], each the offset
// in a buffer of a pixel word in its 24 lsb and its X field in its 8 msb; for
// the box id, its size and the offset in a buffer of the first pixel word of
// each of its lines.
typedef struct {
	int x, y, w, h;
	uint32_t *lineoff;
} drawboxrec_t;
typedef struct {
	uint32_t nslot; // 1 + the largest slot id.
	uint32_t slotfirst[DRAW_MAXSLOT + 1];
	uint32_t slotrec[DRAW_MAXREC];
	drawboxrec_t box[DRAW_MAXBOX];
	uint32_t lineoff[DRAW_MAXBOX * DRAW_H];
	uint32_t words; // Pixel words of the frame.
} drawlayout_t;

// Text flags: digits take the advance of the widest one, as CSS's
// "font-variant-numeric: tabular-nums" does; the text is cut, an ellipsis
// ending it, so as not to exceed the width given.
#define DRAW_TABULAR 1
#define DRAW_ELLIPSIS 2

// The baseline, in 1/64 px, of the text of font f in a CSS line box lh px
// high from top px: the half-leading, then the ascender.
static inline int32_t draw_baseline (const drawfont_t *f, int top, int lh) {
	return ((top << 6) + ((((int32_t)lh << 6) - (f->ascender + f->descender)) / 2) + f->ascender);
}

// Fill a rectangle of a surface with an item, a color or a tag, clipped.
void draw_fill (drawsurf_t *s, int x, int y, int w, int h, uint32_t item);

// The width in 1/64 px of the UTF-8 text, which draw_text() would draw.
int32_t draw_textwidth (const drawfont_t *f, const char *utf8, int flags);

// Draw the UTF-8 text in color on a surface, its pen at x and its baseline at
// y, in 1/64 px; within maxw (1/64 px) when flags has DRAW_ELLIPSIS; glyphs
// missing from the font draw as '?'; return the width drawn, in 1/64 px.
// Each glyph is blended over the colors below it, rounded to whole pixels.
int32_t draw_text (drawsurf_t *s, const drawfont_t *f, int32_t x, int32_t y, uint32_t color,
	const char *utf8, int flags, int32_t maxw);

// Encode the canvas c into buf, recording in l where the slots and boxes are;
// return the count of pixel words, or 0 when l has no room for them, buf then
// holding a part of the frame.
uint32_t draw_encode (drawlayout_t *l, const drawsurf_t *c, uint32_t *buf);

// When not null, called at each text drawn, and every 16 lines of a fill and
// of an encoding: the thread drawing a layout may give way there to another,
// ie: the decoding running short of samples.
extern void (*draw_yield) (void);

// Rewrite in buf, encoded with l, the pixel words of slot id with color.
static inline void draw_slot (const drawlayout_t *l, uint32_t *buf, uint32_t id, uint32_t color) {
	const uint32_t *r = &l->slotrec[l->slotfirst[id]], *e = &l->slotrec[l->slotfirst[id + 1]];
	while (r < e) {
		uint32_t v = *r++;
		buf[v & 0xffffff] = ((v & 0xff000000u) | color);
	}
}

// Rewrite in buf, encoded with l, the pixel words of box id with the colors
// of px, its w x h pixels.
void draw_box (const drawlayout_t *l, uint32_t *buf, uint32_t id, const uint32_t *px);

#endif /* VIEW_DRAW_H */
