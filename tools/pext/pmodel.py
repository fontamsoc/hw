#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
# 20261216 (c) William Fonkou Tambe

# Reference model of the RV32 P instructions which the ftpu implements
# (PURV32P), written from the "Operation" pseudocode of riscv-p-spec v0.6; the
# oracle of gen_ptest.py. exec_single() returns (result, vxsat).

M32 = 0xFFFFFFFF


def sx(v, w):
	v &= (1 << w) - 1
	return v - (1 << w) if v >> (w - 1) else v


def elems(x, w):
	return [(x >> (w * i)) & ((1 << w) - 1) for i in range(32 // w)]


def pack(es, w):
	r = 0
	for i, e in enumerate(es):
		r |= (e & ((1 << w) - 1)) << (w * i)
	return r & M32


def ssat(v, w):
	hi = (1 << (w - 1)) - 1
	lo = -(1 << (w - 1))
	if v > hi:
		return hi, 1
	if v < lo:
		return lo, 1
	return v, 0


def usat(v, w):
	hi = (1 << w) - 1
	if v > hi:
		return hi, 1
	if v < 0:
		return 0, 1
	return v, 0


# shift_bits_right_arith on a w-bit vector; amount >= w gives all sign bits.
def sra(v, w, n):
	s = sx(v, w)
	if n >= w:
		n = w - 1
	return (s >> n) & ((1 << w) - 1)


def per_elem(w, f, s1, s2):
	out, sat = [], 0
	for a, b in zip(elems(s1, w), elems(s2, w)):
		r, q = f(a, b)
		out.append(r)
		sat |= q
	return pack(out, w), sat


# ---- OP-32 funct3=000 : add / subtract family ---------------------------------

def _add(w):
	return lambda a, b: (a + b, 0)

def _sub(w):
	return lambda a, b: (a - b, 0)

def _sadd(w):
	return lambda a, b: ssat(sx(a, w) + sx(b, w), w)

def _saddu(w):
	return lambda a, b: usat(a + b, w)

def _ssub(w):
	return lambda a, b: ssat(sx(a, w) - sx(b, w), w)

def _ssubu(w):
	return lambda a, b: usat(a - b, w)

def _aadd(w):
	return lambda a, b: ((sx(a, w) + sx(b, w)) >> 1, 0)

def _aaddu(w):
	return lambda a, b: ((a + b) >> 1, 0)

def _asub(w):
	return lambda a, b: ((sx(a, w) - sx(b, w)) >> 1, 0)

def _asubu(w):
	return lambda a, b: ((a - b) >> 1, 0)

def _abd(w):
	return lambda a, b: ((b - a) if sx(a, w) < sx(b, w) else (a - b), 0)

def _abdu(w):
	return lambda a, b: ((b - a) if a < b else (a - b), 0)

def _min(w):
	return lambda a, b: (a if sx(a, w) < sx(b, w) else b, 0)

def _minu(w):
	return lambda a, b: (a if a < b else b, 0)

def _max(w):
	return lambda a, b: (a if sx(a, w) > sx(b, w) else b, 0)

def _maxu(w):
	return lambda a, b: (a if a > b else b, 0)

def _mseq(w):
	return lambda a, b: (-1 if a == b else 0, 0)

def _mslt(w):
	return lambda a, b: (-1 if sx(a, w) < sx(b, w) else 0, 0)

def _msltu(w):
	return lambda a, b: (-1 if a < b else 0, 0)

def _sh1add(w):
	return lambda a, b: ((a << 1) + b, 0)

def _ssh1sadd(w):
	def f(a, b):
		t, q1 = ssat(sx(a, w) << 1, w)
		r, q2 = ssat(t + sx(b, w), w)
		return r, q1 | q2
	return f


ELEMWISE = {
	"PADD": _add, "PSUB": _sub, "PSADD": _sadd, "PSADDU": _saddu, "PSSUB": _ssub,
	"PSSUBU": _ssubu, "PAADD": _aadd, "PAADDU": _aaddu, "PASUB": _asub, "PASUBU": _asubu,
	"PABD": _abd, "PABDU": _abdu, "PMIN": _min, "PMINU": _minu, "PMAX": _max, "PMAXU": _maxu,
	"PMSEQ": _mseq, "PMSLT": _mslt, "PMSLTU": _msltu, "PSH1ADD": _sh1add, "PSSH1SADD": _ssh1sadd,
	}
# 32-bit ("word") forms that exist on RV32 under scalar names.
WORDFORMS = {
	"SADD": _sadd, "SADDU": _saddu, "SSUB": _ssub, "SSUBU": _ssubu, "AADD": _aadd, "AADDU": _aaddu,
	"ASUB": _asub, "ASUBU": _asubu, "MSEQ": _mseq, "MSLT": _mslt, "MSLTU": _msltu,
	"SSH1SADD": _ssh1sadd,
	}
WIDTH = {"B": 8, "H": 16, "W": 32}


# ---- cross (HX) forms -----------------------------------------------------------

def _hx(even_f, odd_f):
	def f(s1, s2):
		a_e, a_o = s1 & 0xFFFF, (s1 >> 16) & 0xFFFF
		b_e, b_o = s2 & 0xFFFF, (s2 >> 16) & 0xFFFF
		re, q1 = even_f(a_e, b_o)
		ro, q2 = odd_f(a_o, b_e)
		return pack([re, ro], 16), q1 | q2
	return f

HX = {
	"PAS.HX": _hx(_sub(16), _add(16)),      # even: sub, odd: add
	"PSA.HX": _hx(_add(16), _sub(16)),      # even: add, odd: sub
	"PSAS.HX": _hx(_ssub(16), _sadd(16)),
	"PSSA.HX": _hx(_sadd(16), _ssub(16)),
	"PAAS.HX": _hx(_asub(16), _aadd(16)),
	"PASA.HX": _hx(_aadd(16), _asub(16)),
	}


# ---- pair operations -------------------------------------------------------------

def _ppair(w, a_odd, b_odd):
	def f(s1, s2):
		out = []
		ea, eb = elems(s1, w), elems(s2, w)
		for i in range(0, len(ea), 2):
			out.append(ea[i + 1] if a_odd else ea[i])
			out.append(eb[i + 1] if b_odd else eb[i])
		return pack(out, w), 0
	return f

PPAIR = {
	"PPAIRE.B": _ppair(8, 0, 0), "PPAIREO.B": _ppair(8, 0, 1), "PPAIROE.B": _ppair(8, 1, 0),
	"PPAIRO.B": _ppair(8, 1, 1), "PPAIREO.H": _ppair(16, 0, 1), "PPAIROE.H": _ppair(16, 1, 0),
	"PPAIRO.H": _ppair(16, 1, 1),
	}


# ---- shifts ---------------------------------------------------------------------

def _psll(w, s1, sh):
	return pack([(e << sh) for e in elems(s1, w)], w), 0

def _psrl(w, s1, sh):
	return pack([(e >> sh) for e in elems(s1, w)], w), 0

def _psra(w, s1, sh):
	return pack([sra(e, w, sh) for e in elems(s1, w)], w), 0

def _psslai(w, s1, sh):
	out, sat = [], 0
	for e in elems(s1, w):
		r, q = ssat(sx(e, w) << sh, w)
		out.append(r); sat |= q
	return pack(out, w), sat

def _psrari(w, s1, sh):
	out = []
	for e in elems(s1, w):
		shx = sx(e, w) * 2 >> sh            # (e @ 0b0) arithmetic >> sh, as an integer
		out.append((shx + 1) >> 1)
	return pack(out, w), 0

# PSSHA/PSSHAR (.HS) and SSHA/SSHAR: signed saturating shift by signed X[rs2][7:0].
def _pssha(w, s1, s2, rnd):
	ssh = sx(s2 & 0xFF, 8)
	out, sat = [], 0
	for e in elems(s1, w):
		v = sx(e, w)
		if ssh < 0:
			n = -ssh
			if rnd:
				x = v * 2                       # sign_extend(h) @ 0b0
				y = (x >> w) if n >= w else (x >> n)
				r = (y + 1) >> 1
			else:
				r = (v >> (w - 1)) if n >= w else (v >> n)
		else:
			shx = (v << w) if ssh >= w else (v << ssh)
			r, q = ssat(shx, w)
			sat |= q
		out.append(r)
	return pack(out, w), sat

# PSSHL/PSSHLR (.HS) and SSHL/SSHLR: unsigned saturating shift by signed X[rs2][7:0].
def _psshl(w, s1, s2, rnd):
	ssh = sx(s2 & 0xFF, 8)
	out, sat = [], 0
	for e in elems(s1, w):
		if ssh < 0:
			n = -ssh
			if rnd:
				y = ((e * 2) >> n) & ((1 << (w + 1)) - 1)
				r = (y + 1) >> 1
			else:
				r = 0 if n >= w else (e >> n)
		else:
			shx = (e << w) if ssh >= w else (e << ssh)
			r, q = usat(shx, w)
			sat |= q
		out.append(r)
	return pack(out, w), sat


# ---- saturation / clipping -------------------------------------------------------

def _psati(w, s1, n):
	lo, hi = -(1 << n), (1 << n) - 1
	out, sat = [], 0
	for e in elems(s1, w):
		v = sx(e, w)
		if v < lo:
			v = lo; sat = 1
		elif v > hi:
			v = hi; sat = 1
		out.append(v)
	return pack(out, w), sat

def _pusati(w, s1, n):
	hi = (1 << n) - 1
	out, sat = [], 0
	for e in elems(s1, w):
		v = sx(e, w)
		if v < 0:
			v = 0; sat = 1
		elif v > hi:
			v = hi; sat = 1
		out.append(v)
	return pack(out, w), sat

def _psabs(w, s1):
	out, sat = [], 0
	for e in elems(s1, w):
		v = sx(e, w)
		if v == -(1 << (w - 1)):
			v = (1 << (w - 1)) - 1; sat = 1
		elif v < 0:
			v = -v
		out.append(v)
	return pack(out, w), sat


def _cls(v):
	lo = -(1 << 30)
	hi = ~lo
	c = 0
	s = sx(v, 32)
	while c < 31 and lo <= s <= hi:
		c += 1
		s = sx(s << 1, 32)
	return c

# ---- The multiplies which do not accumulate, from their names. ----

# Signedness of what is taken from rs1 and from rs2: '', 'SU' or 'U'.
def _signs(su):
	return {"": (1, 1), "SU": (1, 0), "U": (0, 0)}[su or ""]


def _ext(v, w, signed):
	return sx(v, w) if signed else v


# (value, vxsat) of a multiply, or None when name is not one.
def _mul(name, s1, s2):
	import re
	h1, h2 = elems(s1, 16), elems(s2, 16)

	def bytes_of(h):
		return [h & 0xFF, h >> 8]
	m = re.fullmatch(r"MULHR(SU|U)?", name)
	if m:                                      # the high word of the product, rounded
		sa, sb = _signs(m.group(1))
		return ((_ext(s1, 32, sa) * _ext(s2, 32, sb) + (1 << 31)) >> 32) & M32, 0
	m = re.fullmatch(r"PMULH(R?)(SU|U)?\.H", name)
	if m:                                      # the high halfword of each product
		sa, sb = _signs(m.group(2))
		r = (1 << 15) if m.group(1) else 0
		return pack([(_ext(a, 16, sa) * _ext(b, 16, sb) + r) >> 16 for a, b in zip(h1, h2)], 16), 0
	m = re.fullmatch(r"PMULQ(R?)\.H", name)
	if m:                                      # Q15: twice the product, its high halfword
		out, sat = [], 0
		for a, b in zip(h1, h2):
			if a == 0x8000 and b == 0x8000:
				out.append(0x7FFF)
				sat = 1
			else:
				out.append((sx(a, 16) * sx(b, 16) + ((1 << 14) if m.group(1) else 0)) >> 15)
		return pack(out, 16), sat
	m = re.fullmatch(r"MULQ(R?)", name)
	if m:                                      # Q31
		if s1 == 0x80000000 and s2 == 0x80000000:
			return 0x7FFFFFFF, 1
		return ((sx(s1, 32) * sx(s2, 32) + ((1 << 30) if m.group(1) else 0)) >> 31) & M32, 0
	m = re.fullmatch(r"PMUL(SU|U)?\.H\.B([01])([01])", name)
	if m:                                      # in each halfword, a byte by a byte
		sa, sb = _signs(m.group(1))
		x, y = int(m.group(2)), int(m.group(3))
		return pack([_ext(bytes_of(a)[x], 8, sa) * _ext(bytes_of(b)[y], 8, sb) for a, b in zip(h1, h2)], 16), 0
	m = re.fullmatch(r"MUL(SU|U)?\.H([01])([01])", name)
	if m:                                      # a halfword by a halfword
		sa, sb = _signs(m.group(1))
		return (_ext(h1[int(m.group(2))], 16, sa) * _ext(h2[int(m.group(3))], 16, sb)) & M32, 0
	m = re.fullmatch(r"PMULH(SU)?\.H\.B([01])", name)
	if m:                                      # each halfword by a byte: bits 23 to 8
		sb = not m.group(1)
		k = int(m.group(2))
		return pack([(sx(a, 16) * _ext(bytes_of(b)[k], 8, sb)) >> 8 for a, b in zip(h1, h2)], 16), 0
	m = re.fullmatch(r"MULH(SU)?\.H([01])", name)
	if m:                                      # the word by a halfword: bits 47 to 16
		return ((sx(s1, 32) * _ext(h2[int(m.group(2))], 16, not m.group(1))) >> 16) & M32, 0
	m = re.fullmatch(r"PM2(ADD|SUB|SADD)(SU|U)?\.H(X?)", name)
	if m:                                      # two products of halfwords, summed
		sa, sb = _signs(m.group(2))
		y = (1, 0) if m.group(3) else (0, 1)
		p0 = _ext(h1[0], 16, sa) * _ext(h2[y[0]], 16, sb)
		p1 = _ext(h1[1], 16, sa) * _ext(h2[y[1]], 16, sb)
		if m.group(1) == "SADD":
			v, sat = ssat(p0 + p1, 32)
			return v & M32, sat
		return (p0 - p1 if m.group(1) == "SUB" else p0 + p1) & M32, 0
	m = re.fullmatch(r"PMQ(R?)2ADD\.H", name)
	if m:                                      # two Q15 products, each shifted, summed
		r = (1 << 14) if m.group(1) else 0
		return sum((sx(a, 16) * sx(b, 16) + r) >> 15 for a, b in zip(h1, h2)) & M32, 0
	m = re.fullmatch(r"PM4ADD(SU|U)?\.B", name)
	if m:                                      # four products of bytes, summed
		sa, sb = _signs(m.group(1))
		return sum(_ext(a, 8, sa) * _ext(b, 8, sb) for a, b in zip(elems(s1, 8), elems(s2, 8))) & M32, 0
	return None


# Semantics of one single-register instruction. Returns (X[rd] new value, vxsat).
def exec_single(name, s1=0, s2=0, imm=0):
	s1 &= M32; s2 &= M32
	r = _mul(name, s1, s2)
	if r is not None:
		return r
	base, _, suf = name.partition(".")
	# element-wise two-operand families
	if base in ELEMWISE and suf in WIDTH:
		w = WIDTH[suf]
		return per_elem(w, ELEMWISE[base](w), s1, s2)
	if name in WORDFORMS:
		return per_elem(32, WORDFORMS[name](32), s1, s2)
	if name in HX:
		return HX[name](s1, s2)
	if name in PPAIR:
		return PPAIR[name](s1, s2)
	# scalar second-source forms
	if name in ("PADD.BS", "PADD.HS"):
		w = WIDTH[suf[0]]
		return per_elem(w, _add(w), s1, pack([s2 & ((1 << w) - 1)] * (32 // w), w))
	if name in ("PSLL.BS", "PSLL.HS"):
		return _psll(WIDTH[suf[0]], s1, s2 & 31)
	if name in ("PSRL.BS", "PSRL.HS"):
		return _psrl(WIDTH[suf[0]], s1, s2 & 31)
	if name in ("PSRA.BS", "PSRA.HS"):
		return _psra(WIDTH[suf[0]], s1, s2 & 31)
	if name in ("PSLLI.B", "PSLLI.H"):
		return _psll(WIDTH[suf], s1, imm)
	if name in ("PSRLI.B", "PSRLI.H"):
		return _psrl(WIDTH[suf], s1, imm)
	if name in ("PSRAI.B", "PSRAI.H"):
		return _psra(WIDTH[suf], s1, imm)
	if name == "PSSLAI.H":
		return _psslai(16, s1, imm)
	if name == "SSLAI":
		return _psslai(32, s1, imm)
	if name == "PSRARI.H":
		return _psrari(16, s1, imm)
	if name == "SRARI":
		return _psrari(32, s1, imm)
	if name == "PSSHA.HS":
		return _pssha(16, s1, s2, 0)
	if name == "SSHA":
		return _pssha(32, s1, s2, 0)
	if name == "PSSHAR.HS":
		return _pssha(16, s1, s2, 1)
	if name == "SSHAR":
		return _pssha(32, s1, s2, 1)
	if name == "PSSHL.HS":
		return _psshl(16, s1, s2, 0)
	if name == "SSHL":
		return _psshl(32, s1, s2, 0)
	if name == "PSSHLR.HS":
		return _psshl(16, s1, s2, 1)
	if name == "SSHLR":
		return _psshl(32, s1, s2, 1)
	if name == "PSATI.H":
		return _psati(16, s1, imm)
	if name == "SATI":
		return _psati(32, s1, imm)
	if name == "PUSATI.H":
		return _pusati(16, s1, imm)
	if name == "USATI":
		return _pusati(32, s1, imm)
	if name in ("PSABS.B", "PSABS.H"):
		return _psabs(WIDTH[suf], s1)
	if name == "PSEXT.H.B":
		return pack([sx(e & 0xFF, 8) for e in elems(s1, 16)], 16), 0
	if name == "PLI.B":
		return pack([imm & 0xFF] * 4, 8), 0
	if name == "PLI.H":
		return pack([sx(imm & 0x3FF, 10)] * 2, 16), 0
	if name == "PLUI.H":
		return pack([(imm & 0x3FF) << 6] * 2, 16), 0
	# reductions
	if name in ("PREDSUM.BS", "PREDSUM.HS"):
		w = WIDTH[suf[0]]
		return (s2 + sum(sx(e, w) for e in elems(s1, w))) & M32, 0
	if name in ("PREDSUMU.BS", "PREDSUMU.HS"):
		w = WIDTH[suf[0]]
		return (s2 + sum(elems(s1, w))) & M32, 0
	if name == "PABDSUMU.B":
		return sum(abs(a - b) for a, b in zip(elems(s1, 8), elems(s2, 8))) & M32, 0
	# scalar
	if name == "PACK":
		return ((s2 & 0xFFFF) << 16) | (s1 & 0xFFFF), 0
	if name == "REV":
		return int("{:032b}".format(s1)[::-1], 2), 0
	if name == "ABS":
		return (-sx(s1, 32)) & M32 if sx(s1, 32) < 0 else s1, 0
	if name == "CLS":
		return _cls(s1), 0
	raise KeyError(name)
