#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
# 20261202 (c) William Fonkou Tambe

# Rasterize glyphs of a TrueType font into a table of view/draw.h: each glyph
# an anti-aliased bitmap of 4-bit coverages, 0 to 15, the exact area of the
# outline over each pixel, without hinting, its pen on a whole pixel. Only the
# Python standard library is used, and the output is the same on every host:
# the arithmetic is IEEE-754 double precision, in a fixed order. The fonts'
# outlines are quadratic (glyf), simple or composite; cmap formats 4 and 12.
#
# Usage:
#   mkfont.py <font.ttf> <px> <name> <chars> [<letter-spacing px>] > font_<name>.c
#     writes the table font_<name>: the glyphs of <chars>, a list separated by
#     commas of "ascii" (U+0020-U+007E), "latin" (ascii, U+00A0-U+017F and the
#     punctuation U+2018 U+2019 U+201C U+201D U+2013 U+2014 U+2026), ranges
#     "U+00B7" or "U+0030-U+0039", or characters as UTF-8; those the font lacks
#     are left out, the view drawing '?' for them; the table's header comment
#     gives the copyright notice and the license description of the font;
#   mkfont.py --png <out.png> <font.ttf> <px> <text> [<letter-spacing px>]
#     renders a line of text, white on black, for a look.

import math
import struct
import sys
import textwrap
import zlib

class Font:
	def __init__ (self, path):
		self.d = open(path, "rb").read()
		d = self.d
		ntab = struct.unpack(">H", d[4:6])[0]
		self.t = {}
		for i in range(ntab):
			tag, _, off, ln = struct.unpack(">4sIII", d[12 + 16 * i:28 + 16 * i])
			self.t[tag.decode("latin-1")] = (off, ln)
		h = self.t["head"][0]
		self.upem = struct.unpack(">H", d[h + 18:h + 20])[0]
		self.locfmt = struct.unpack(">h", d[h + 50:h + 52])[0]
		self.nglyphs = struct.unpack(">H", d[self.t["maxp"][0] + 4:self.t["maxp"][0] + 6])[0]
		hh = self.t["hhea"][0]
		self.ascender, self.descender, self.linegap = struct.unpack(">hhh", d[hh + 4:hh + 10])
		self.nhm = struct.unpack(">H", d[hh + 34:hh + 36])[0]
		self.cmap = self._cmap()

	# The string nid of the name table, Windows Unicode English, else "".
	def name (self, nid):
		d = self.d
		o = self.t["name"][0]
		n, so = struct.unpack(">HH", d[o + 2:o + 6])
		for i in range(n):
			pid, eid, lid, k, ln, off = struct.unpack(">HHHHHH", d[o + 6 + 12 * i:o + 18 + 12 * i])
			if pid == 3 and eid == 1 and lid == 0x409 and k == nid:
				return d[o + so + off:o + so + off + ln].decode("utf-16-be")
		return ""

	def _cmap (self):
		d = self.d
		c = self.t["cmap"][0]
		n = struct.unpack(">H", d[c + 2:c + 4])[0]
		subs = {}
		for i in range(n):
			pid, eid, off = struct.unpack(">HHI", d[c + 4 + 8 * i:c + 12 + 8 * i])
			subs[(pid, eid)] = c + off
		m = {}
		for key in ((3, 10), (0, 4), (3, 1), (0, 3)):
			if key not in subs:
				continue
			o = subs[key]
			fmt = struct.unpack(">H", d[o:o + 2])[0]
			if fmt == 12:
				ng = struct.unpack(">I", d[o + 12:o + 16])[0]
				for j in range(ng):
					s, e, g = struct.unpack(">III", d[o + 16 + 12 * j:o + 28 + 12 * j])
					for cp in range(s, e + 1):
						m[cp] = g + (cp - s)
				return m
			if fmt == 4:
				segx2 = struct.unpack(">H", d[o + 6:o + 8])[0]
				seg = segx2 // 2
				ends = struct.unpack(">%dH" % seg, d[o + 14:o + 14 + segx2])
				starts = struct.unpack(">%dH" % seg, d[o + 16 + segx2:o + 16 + 2 * segx2])
				deltas = struct.unpack(">%dh" % seg, d[o + 16 + 2 * segx2:o + 16 + 3 * segx2])
				roff = o + 16 + 3 * segx2
				ranges = struct.unpack(">%dH" % seg, d[roff:roff + segx2])
				for j in range(seg):
					for cp in range(starts[j], ends[j] + 1):
						if cp == 0xffff:
							continue
						if ranges[j] == 0:
							g = (cp + deltas[j]) & 0xffff
						else:
							a = roff + 2 * j + ranges[j] + 2 * (cp - starts[j])
							g = struct.unpack(">H", d[a:a + 2])[0]
							if g:
								g = (g + deltas[j]) & 0xffff
						if g:
							m[cp] = g
				return m
		raise SystemExit("mkfont.py: no usable cmap subtable")

	def advance (self, g):
		hm = self.t["hmtx"][0]
		i = min(g, self.nhm - 1)
		return struct.unpack(">H", self.d[hm + 4 * i:hm + 4 * i + 2])[0]

	def _loca (self, g):
		lo = self.t["loca"][0]
		if self.locfmt == 0:
			a, b = struct.unpack(">HH", self.d[lo + 2 * g:lo + 2 * g + 4])
			return (2 * a, 2 * b)
		return struct.unpack(">II", self.d[lo + 4 * g:lo + 4 * g + 8])

	# The contours of glyph g, in font units: lists of (x, y, oncurve).
	def contours (self, g, depth=0):
		if depth > 8:
			raise SystemExit("mkfont.py: composite glyphs nested too deep")
		a, b = self._loca(g)
		if a == b:
			return []
		d = self.d
		o = self.t["glyf"][0] + a
		nc = struct.unpack(">h", d[o:o + 2])[0]
		if nc >= 0:
			ends = struct.unpack(">%dH" % nc, d[o + 10:o + 10 + 2 * nc])
			npts = (ends[-1] + 1) if nc else 0
			p = o + 10 + 2 * nc
			ilen = struct.unpack(">H", d[p:p + 2])[0]
			p += 2 + ilen
			flags = []
			while len(flags) < npts:
				f = d[p]
				p += 1
				flags.append(f)
				if f & 8:
					r = d[p]
					p += 1
					flags.extend([f] * r)
			xs = []
			v = 0
			for f in flags:
				if f & 2:
					dx = d[p]
					p += 1
					v += (dx if (f & 16) else -dx)
				elif not (f & 16):
					v += struct.unpack(">h", d[p:p + 2])[0]
					p += 2
				xs.append(v)
			ys = []
			v = 0
			for f in flags:
				if f & 4:
					dy = d[p]
					p += 1
					v += (dy if (f & 32) else -dy)
				elif not (f & 32):
					v += struct.unpack(">h", d[p:p + 2])[0]
					p += 2
				ys.append(v)
			out = []
			s = 0
			for e in ends:
				out.append([(float(xs[i]), float(ys[i]), bool(flags[i] & 1)) for i in range(s, e + 1)])
				s = e + 1
			return out
		# A composite glyph.
		p = o + 10
		out = []
		while True:
			fl, gi = struct.unpack(">HH", d[p:p + 4])
			p += 4
			if fl & 1:
				a1, a2 = struct.unpack(">hh", d[p:p + 4])
				p += 4
			else:
				a1, a2 = struct.unpack(">bb", d[p:p + 2])
				p += 2
			m00, m01, m10, m11 = 1.0, 0.0, 0.0, 1.0
			if fl & 8:
				m00 = m11 = struct.unpack(">h", d[p:p + 2])[0] / 16384.0
				p += 2
			elif fl & 0x40:
				m00, m11 = [v / 16384.0 for v in struct.unpack(">hh", d[p:p + 4])]
				p += 4
			elif fl & 0x80:
				m00, m01, m10, m11 = [v / 16384.0 for v in struct.unpack(">hhhh", d[p:p + 8])]
				p += 8
			if not (fl & 2):
				raise SystemExit("mkfont.py: composite glyph %d anchors by points, which is unsupported" % g)
			dx, dy = float(a1), float(a2)
			for c in self.contours(gi, depth + 1):
				out.append([((x * m00) + (y * m10) + dx, (x * m01) + (y * m11) + dy, on) for (x, y, on) in c])
			if not (fl & 0x20):
				break
		return out

# Flatten the contours, scaled by s and translated by (tx, ty) in pixels, y
# down, into line segments.
def segments (contours, s, tx, ty):
	segs = []
	for c in contours:
		if not c:
			continue
		pts = [((x * s) + tx, ty - (y * s), on) for (x, y, on) in c]
		# Start on an on-curve point, inserting implied ones.
		n = len(pts)
		start = next((i for i in range(n) if pts[i][2]), None)
		if start is None:
			a, b = pts[0], pts[1 % n]
			pts.insert(0, ((a[0] + b[0]) / 2.0, (a[1] + b[1]) / 2.0, True))
			start = 0
			n += 1
		seq = pts[start:] + pts[:start]
		cur = seq[0]
		ctrl = None
		def quad (p0, p1, p2):
			dd = (abs(p0[0] - 2 * p1[0] + p2[0]) + abs(p0[1] - 2 * p1[1] + p2[1]))
			k = max(1, int(math.ceil(math.sqrt(dd * 4.0))))
			prev = p0
			for i in range(1, k + 1):
				t = i / float(k)
				u = 1.0 - t
				q = ((u * u * p0[0]) + (2 * u * t * p1[0]) + (t * t * p2[0]),
					(u * u * p0[1]) + (2 * u * t * p1[1]) + (t * t * p2[1]))
				segs.append((prev, q))
				prev = q
		for p in seq[1:] + [seq[0]]:
			if p[2]:
				if ctrl is None:
					segs.append(((cur[0], cur[1]), (p[0], p[1])))
				else:
					quad((cur[0], cur[1]), ctrl, (p[0], p[1]))
				cur = p
				ctrl = None
			else:
				if ctrl is None:
					ctrl = (p[0], p[1])
				else:
					mid = ((ctrl[0] + p[0]) / 2.0, (ctrl[1] + p[1]) / 2.0)
					quad((cur[0], cur[1]), ctrl, mid)
					cur = (mid[0], mid[1], True)
					ctrl = (p[0], p[1])
	return segs

# The coverage, from 0 to 1, of each pixel of a w x h bitmap by the outline
# whose segments are given, the absolute value of its winding number clamped
# to 1: the exact signed areas which the segments cover, accumulated per pixel
# then summed along each row (Raph Levien's font-rs algorithm).
def coverage (segs, w, h):
	a = [0.0] * ((w * h) + 4)
	for (p0, p1) in segs:
		x0, y0 = p0
		x1, y1 = p1
		if y0 == y1:
			continue
		if y0 < y1:
			dirn = 1.0
		else:
			dirn = -1.0
			x0, y0, x1, y1 = x1, y1, x0, y0
		dxdy = (x1 - x0) / (y1 - y0)
		x = x0
		if y0 < 0.0:
			x -= y0 * dxdy
		yi0 = max(0, int(math.floor(y0)))
		yi1 = min(h, int(math.ceil(y1)))
		for y in range(yi0, yi1):
			ls = y * w
			dy = min(float(y + 1), y1) - max(float(y), y0)
			xn = x + (dxdy * dy)
			dd = dy * dirn
			xa, xb = (x, xn) if x < xn else (xn, x)
			xaf = math.floor(xa)
			xai = int(xaf)
			xbc = math.ceil(xb)
			xbi = int(xbc)
			if xbi <= xai + 1:
				xmf = (0.5 * (x + xn)) - xaf
				a[ls + xai] += dd - (dd * xmf)
				a[ls + xai + 1] += dd * xmf
			else:
				sr = 1.0 / (xb - xa)
				x0f = xa - xaf
				a0 = 0.5 * sr * (1.0 - x0f) * (1.0 - x0f)
				x1f = xb - xbc + 1.0
				am = 0.5 * sr * x1f * x1f
				a[ls + xai] += dd * a0
				if xbi == xai + 2:
					a[ls + xai + 1] += dd * (1.0 - a0 - am)
				else:
					a1 = sr * (1.5 - x0f)
					a[ls + xai + 1] += dd * (a1 - a0)
					for xi in range(xai + 2, xbi - 1):
						a[ls + xi] += dd * sr
					a2 = a1 + ((xbi - xai - 3) * sr)
					a[ls + xbi - 1] += dd * (1.0 - a2 - am)
				a[ls + xbi] += dd * am
			x = xn
	out = []
	for y in range(h):
		acc = 0.0
		row = []
		for xx in range(w):
			acc += a[(y * w) + xx]
			row.append(min(1.0, abs(acc)))
		out.append(row)
	return out

# A glyph at pixel size px, its pen at a fractional x offset fx: the bitmap's
# 4-bit coverages, its left and top offsets, its width and height, the empty
# rows and columns around it trimmed.
def raster (font, g, px, fx=0.0):
	s = px / float(font.upem)
	cs = font.contours(g)
	if not cs:
		return ([], 0, 0, 0, 0)
	xs = [p[0] for c in cs for p in c]
	ys = [p[1] for c in cs for p in c]
	left = int(math.floor((min(xs) * s) + fx))
	right = int(math.ceil((max(xs) * s) + fx))
	top = int(math.ceil(max(ys) * s))
	bottom = int(math.floor(min(ys) * s))
	w = max(1, right - left)
	h = max(1, top - bottom)
	segs = segments(cs, s, fx - left, float(top))
	cov = coverage(segs, w + 2, h)
	bits = [[int(math.floor((v * 15.0) + 0.5)) for v in row[:w]] for row in cov]
	# Trim empty columns and rows.
	while bits and not any(bits[0]):
		bits.pop(0)
		top -= 1
	while bits and not any(bits[-1]):
		bits.pop()
	if not bits:
		return ([], 0, 0, 0, 0)
	while all(r[0] == 0 for r in bits):
		bits = [r[1:] for r in bits]
		left += 1
	while all(r[-1] == 0 for r in bits):
		bits = [r[:-1] for r in bits]
	return (bits, left, top, len(bits[0]), len(bits))

# The characters of "latin".
LATIN = list(range(0x20, 0x7f)) + list(range(0xa0, 0x180)) + [0x2018, 0x2019, 0x201c, 0x201d, 0x2013, 0x2014, 0x2026]

def charset (spec):
	out = set()
	for part in spec.split(","):
		if part == "ascii":
			out.update(range(0x20, 0x7f))
		elif part == "latin":
			out.update(LATIN)
		elif part.startswith("U+") and "-" in part:
			a, b = part.split("-")
			out.update(range(int(a[2:], 16), int(b[2:], 16) + 1))
		elif part.startswith("U+"):
			out.add(int(part[2:], 16))
		else:
			out.update(ord(ch) for ch in part)
	return sorted(out)

# A grayscale PNG of rows of 8-bit values.
def png (path, rows):
	h = len(rows)
	w = len(rows[0])
	raw = b"".join(b"\0" + bytes(r) for r in rows)
	def chunk (t, b):
		return struct.pack(">I", len(b)) + t + b + struct.pack(">I", zlib.crc32(t + b) & 0xffffffff)
	data = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 0, 0, 0, 0)) +
		chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))
	open(path, "wb").write(data)

# A line of text, its pen at a fractional position kept from glyph to glyph.
def render_line (font, px, text, ls=0.0):
	asc = int(math.ceil(font.ascender * px / float(font.upem)))
	desc = int(math.ceil(-font.descender * px / float(font.upem)))
	pen = 2.0
	glyphs = []
	for ch in text:
		g = font.cmap.get(ord(ch), 0)
		x0 = math.floor(pen)
		bits, left, top, w, h = raster(font, g, px, pen - x0)
		glyphs.append((int(x0), bits, left, top, w, h))
		pen += (font.advance(g) * px / float(font.upem)) + ls
	W = int(math.ceil(pen)) + 4
	H = asc + desc + 4
	img = [[0] * W for _ in range(H)]
	base = asc + 2
	for (x0, bits, left, top, w, h) in glyphs:
		for yy in range(h):
			for xx in range(w):
				X = x0 + left + xx
				Y = base - top + yy
				if 0 <= X < W and 0 <= Y < H:
					img[Y][X] = min(255, img[Y][X] + bits[yy][xx] * 17)
	return img

def main ():
	if sys.argv[1] == "--png":
		out, path, px, text = sys.argv[2], sys.argv[3], float(sys.argv[4]), sys.argv[5]
		ls = float(sys.argv[6]) if len(sys.argv) > 6 else 0.0
		png(out, render_line(Font(path), px, text, ls))
		return
	path, px, name, spec = sys.argv[1], float(sys.argv[2]), sys.argv[3], sys.argv[4]
	ls = float(sys.argv[5]) if len(sys.argv) > 5 else 0.0
	f = Font(path)
	cps = [cp for cp in charset(spec) if cp in f.cmap]
	bits = bytearray()
	ents = []
	for cp in cps:
		g = f.cmap[cp]
		adv = int(round(f.advance(g) * px * 64.0 / f.upem))
		b, left, top, w, h = raster(f, g, px)
		off = len(bits)
		for row in b:
			rb = bytearray((w + 1) // 2)
			for i, v in enumerate(row):
				rb[i >> 1] |= (v << (4 * (i & 1)))
			bits += rb
		ents.append((cp, adv, w, h, left, top, off))
	if max(max(e[2], e[3]) for e in ents) > 255 or min(min(e[4], e[5]) for e in ents) < -128 or \
			max(max(e[4], e[5]) for e in ents) > 127:
		sys.exit("mkfont.py: a glyph does not fit the table's fields")
	asc = int(round(f.ascender * px * 64.0 / f.upem))
	desc = int(round(-f.descender * px * 64.0 / f.upem))
	digits = [e[1] for e in ents if 0x30 <= e[0] <= 0x39]
	lines = []
	lines.append("// Generated by view/mkfont.py from %s at %g px: do not edit." % (path.rsplit("/", 1)[-1], px))
	lines.append("// " + " ".join(sys.argv[1:]).replace(path, path.rsplit("/", 1)[-1]))
	for nid in (0, 13): # Copyright notice, license description.
		lines += ["// " + l for l in textwrap.wrap(f.name(nid), 77)]
	lines.append("")
	lines.append("#include \"draw.h\"")
	lines.append("")
	lines.append("static const drawglyph_t glyphs[%d] = {" % len(ents))
	for e in ents:
		lines.append("\t{0x%04x, %d, %d, %d, %d, %d, %d}," % e)
	lines.append("};")
	lines.append("")
	lines.append("static const uint8_t bits[%d] = {" % max(1, len(bits)))
	for i in range(0, len(bits), 16):
		lines.append("\t" + " ".join("0x%02x," % v for v in bits[i:i + 16]))
	if not bits:
		lines.append("\t0,")
	lines.append("};")
	lines.append("")
	lines.append("const drawfont_t font_%s = {glyphs, bits, %d, %d, %d, %d, %d};" % (name, len(ents), asc, desc,
		int(round(ls * 64.0)), max(digits) if digits else 0))
	sys.stdout.write("\n".join(lines) + "\n")

main()
