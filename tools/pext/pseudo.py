#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
# 20261216 (c) William Fonkou Tambe

# Run the pseudocode of riscv-p-spec as it is written. The spec gives every
# instruction an "Operation" block in a small notation of its own. This turns a
# block into Python and executes it on a register file, so that the reference
# for an instruction is the text of the spec and not a reading of it, ie:
# 	code = pseudo.load()  # {name: pseudocode}, cf. parse_spec.py
# 	sat = pseudo.run(code["WADD"], X, rd=10, rs1=12, rs2=13)  # X: 32 values, updated
# Register pairs are named by their even register (rd=10 is x10 and x11); run()
# returns whether the instruction set vxsat. What the notation leaves to its
# reader is decided here, in five places:
# - a bit vector in a plain comparison is signed (class V);
# - two bit vectors of different widths meet as unsigned values of the wider
#   (class V);
# - the zero which stands for the register pair 0 is 64 bits (translate);
# - "sign_extend(32, 1 << n)  // -(2^n)" is what its comment says (translate);
# - "if t overflows signed16", said of t = a << 1, is the shift having lost the
#   sign of a (translate).
# With these the pseudocode agrees with pmodel.py on every instruction which the
# pu has (check_pseudo.py). A block written in a way which is not known here
# raises an error.

import json
import os
import re

M32 = 0xFFFFFFFF
PSEUDO = os.environ.get("PSPEC_PSEUDO", os.path.join(os.path.dirname(os.path.abspath(__file__)),
	"p-rv32-v0.6-pseudocode.json"))


def load(path=PSEUDO):
	return json.load(open(path))


MIXED = [0]


# a |OP| b, for the comparisons that the notation writes <_s, >_u, ...
class Infix:
	def __init__(self, f):
		self.f = f

	def __ror__(self, a):
		return Infix(lambda b: self.f(a, b))

	def __or__(self, b):
		return self.f(b)


# A value of the notation: a mathematical integer (w is None), or w bits.
#
# - arithmetic between two bit vectors of the same width, or a bit vector and an
#   integer, is modulo that width; between integers it is exact;
# - a hexadecimal or binary literal has the width of its digits when concatenated,
#   and otherwise takes the width of what it meets ("soft");
# - x[hi:lo] takes bits of the two's complement of x; assigning to it sets them;
# - plain <, <=, >, >= compare integers as such, and read a bit vector as signed:
#   only psslai.dh and psslai.dw depend on that, which compare a sign-extended
#   value with negative bounds and which the spec says are sslai on each register;
# - two bit vectors of different widths meet as unsigned values of the wider one
#   (MIXED counts it: the spec does so to add a rounding bit).
class V:
	__slots__ = ("v", "w", "soft")

	def __init__(self, v, w=None, soft=False):
		self.w, self.soft = w, soft
		self.v = (int(v) & ((1 << w) - 1)) if w is not None else int(v)

	def __index__(self):
		return self.v
	__int__ = __index__

	def __bool__(self):
		return self.v != 0

	def __repr__(self):
		return f"V({self.v:#x}, {self.w})"

	@staticmethod
	def of(o):
		return o if isinstance(o, V) else V(int(o))

	def _width(self, o):
		a = None if (self.w is None or self.soft) else self.w
		b = None if (o.w is None or o.soft) else o.w
		if a is not None and b is not None and a != b:
			MIXED[0] += 1                     # ie: a 16 bits value plus a rounding bit
			return max(a, b)
		return a if a is not None else b

	def _bin(self, o, f):
		if isinstance(o, Infix):
			return NotImplemented
		o = V.of(o)
		return V(f(self.v, o.v), self._width(o))

	def __add__(self, o): return self._bin(o, lambda a, b: a + b)
	def __radd__(self, o): return V.of(o) + self
	def __sub__(self, o): return self._bin(o, lambda a, b: a - b)
	def __rsub__(self, o): return V.of(o) - self
	def __mul__(self, o): return self._bin(o, lambda a, b: a * b)
	def __rmul__(self, o): return V.of(o) * self
	def __and__(self, o): return self._bin(o, lambda a, b: a & b)
	def __rand__(self, o): return V.of(o) & self
	def __or__(self, o): return self._bin(o, lambda a, b: a | b)
	def __xor__(self, o): return self._bin(o, lambda a, b: a ^ b)
	def __floordiv__(self, o): return V(self.v // int(o))
	def __pow__(self, o): return V(self.v ** int(o))
	def __rpow__(self, o): return V(int(o) ** self.v)
	def __neg__(self): return V(-self.v, self.w)
	def __invert__(self): return V(~self.v, self.w)

	def __lshift__(self, n):
		return V(self.v << int(n), None if self.soft else self.w)

	def __rshift__(self, n):
		return V(self.v >> int(n), None if self.soft else self.w)

	def __matmul__(self, o):
		o = V.of(o)
		if self.w is None or o.w is None:
			raise TypeError("concatenation of a value without a width")
		return V((self.v << o.w) | o.v, self.w + o.w)

	def __eq__(self, o): return self.v == int(o)
	def __ne__(self, o): return self.v != int(o)
	def _num(self):
		if self.w is None or self.soft:
			return self.v
		return self.v - (1 << self.w) if self.v >> (self.w - 1) else self.v

	def __lt__(self, o): return self._num() < V.of(o)._num()
	def __le__(self, o): return self._num() <= V.of(o)._num()
	def __gt__(self, o): return self._num() > V.of(o)._num()
	def __ge__(self, o): return self._num() >= V.of(o)._num()
	__hash__ = None

	def __getitem__(self, k):
		if isinstance(k, slice):
			hi, lo = int(k.start), int(k.stop)
		else:
			hi = lo = int(k)
		assert hi >= lo >= 0, (hi, lo)
		return V(self.v >> lo, hi - lo + 1)

	def __setitem__(self, k, val):
		hi, lo = (int(k.start), int(k.stop)) if isinstance(k, slice) else (int(k), int(k))
		m = ((1 << (hi - lo + 1)) - 1) << lo
		self.v = (self.v & ~m) | ((int(val) << lo) & m)


def _signed(x):
	x = V.of(x)
	if x.w is None:
		return V(x.v)
	return V(x.v - (1 << x.w) if x.v >> (x.w - 1) else x.v)


def _ext(sign):
	def f(n, x):
		x = V.of(x)
		if x.w is None:
			return V(x.v, int(n))
		return V(_signed(x).v if sign else x.v, int(n))
	return f


def _cmp(f, sign):
	def g(a, b):
		a, b = V.of(a), V.of(b)
		if not sign:
			w = a._width(b)
			m = (1 << w) - 1 if w is not None else -1
			return f(a.v & m, b.v & m)
		w = a._width(b)
		return f(_signed(V(a.v, w)).v, _signed(V(b.v, w)).v)
	return Infix(g)


def _sra(x, n):
	x = V.of(x)
	return V(_signed(x).v >> int(n), x.w)


class Regs:
	def __init__(self, X):
		self.X = X

	def __getitem__(self, i):
		return V(self.X[int(i)], 32)

	def __setitem__(self, i, val):
		if int(i):
			self.X[int(i)] = int(val) & M32


ENV = {
	"V": V, "to_bits": lambda n, x: V(int(x), int(n)), "signed": _signed,
	"unsigned": lambda x: V(V.of(x).v), "sext": _ext(True), "zext": _ext(False),
	"sign_extend": _ext(True), "zero_extend": _ext(False), "shift_bits_right_arith": _sra,
	"log2": lambda n: V(int(n).bit_length() - 1), "XLEN": V(32),
	"SLT": _cmp(lambda a, b: a < b, True), "SGT": _cmp(lambda a, b: a > b, True),
	"SLE": _cmp(lambda a, b: a <= b, True), "SGE": _cmp(lambda a, b: a >= b, True),
	"ULT": _cmp(lambda a, b: a < b, False), "UGT": _cmp(lambda a, b: a > b, False),
	"ULE": _cmp(lambda a, b: a <= b, False), "UGE": _cmp(lambda a, b: a >= b, False),
	}

_LIT = re.compile(r"(?<![A-Za-z_0-9.])(0x[0-9A-Fa-f_]+|0b[01_]+|\d+)(?![A-Za-z_0-9])")
_CMPS = (("<=_s", "SLE"), (">=_s", "SGE"), ("<_s", "SLT"), (">_s", "SGT"),
	("<=_u", "ULE"), (">=_u", "UGE"), ("<_u", "ULT"), (">_u", "UGT"))


def _lit(m):
	t = m.group(1).replace("_", "")
	if t.startswith("0x"):
		return f"V({t}, {4 * (len(t) - 2)}, True)"
	if t.startswith("0b"):
		return f"V({t}, {len(t) - 2}, True)"
	return f"V({t})"


# Position and text of the first of seps outside of brackets, or (-1, None).
def _split_top(s, seps):
	depth = 0
	i = 0
	while i < len(s):
		c = s[i]
		if c in "([":
			depth += 1
		elif c in ")]":
			depth -= 1
		elif depth == 0:
			for sep in seps:
				if s.startswith(sep, i) and (not sep.isalpha() or (
					(i == 0 or not (s[i - 1].isalnum() or s[i - 1] == "_")) and
					not (s[i + len(sep):i + len(sep) + 1].isalnum() or s[i + len(sep):i + len(sep) + 1] == "_"))):
					return i, sep
		i += 1
	return -1, None


# An expression of the notation as Python: the conditionals, then inside brackets.
def _expr(s):
	s = s.strip()
	# c ? a : b
	i, _ = _split_top(s, ("?",))
	if i >= 0:
		j, _ = _split_top(s[i + 1:], (":",))
		assert j >= 0, s
		return f"(({_expr(s[i + 1:i + 1 + j])}) if ({_expr(s[:i])}) else ({_expr(s[i + 2 + j:])}))"
	# if c then a else b
	if re.match(r"if\b", s):
		i, _ = _split_top(s, ("then",))
		if i >= 0:
			j, _ = _split_top(s[i + 4:], ("else",))
			assert j >= 0, s
			return f"(({_expr(s[i + 4:i + 4 + j])}) if ({_expr(s[2:i])}) else ({_expr(s[i + 8 + j:])}))"
	out, i = [], 0
	while i < len(s):
		if s[i] == "(":
			depth, j = 1, i + 1
			while depth:
				depth += {"(": 1, ")": -1}.get(s[j], 0)
				j += 1
			inner = s[i + 1:j - 1]
			parts, k = [], 0
			while True:                       # arguments of a call are expressions each
				p, _ = _split_top(inner[k:], (",",))
				if p < 0:
					parts.append(_expr(inner[k:]))
					break
				parts.append(_expr(inner[k:k + p]))
				k += p + 1
			out.append("(" + ", ".join(parts) + ")")
			i = j
		else:
			out.append(s[i])
			i += 1
	return "".join(out)


def _ops(s):
	for a, b in _CMPS:
		s = s.replace(a, f" |{b}| ")
	s = re.sub(r"\b([sz])ext_?(\d+)\s*\(", r"\1ext(\2, ", s)
	s = s.replace("^", "**")
	s = re.sub(r"(?<![/])/(?![/])", "//", s)
	return _LIT.sub(_lit, s)


# The Python source of a pseudocode block.
def translate(code):
	raw = [re.sub(r"//.*", "", l).rstrip() for l in code.split("\n")]
	raw = [l for l in raw if l.strip()]
	# "sign_extend(32, 1 << n)  // -(2^n)": the comment is what is meant (psati.dw).
	raw = [re.sub(r"sign_extend\((\d+),\s*1\s*<<\s*(\w+)\)", r"to_bits(\1, -(1 << \2))", l) for l in raw]
	# "(rs1_p == 0) ? 0 : X[..] @ X[..]": the zero which stands for the pair is 64 bits.
	raw = [re.sub(r"(_p\s*==\s*0\)\s*(?:\?|then))\s*0\s*(?=:|else\b|$)", r"\1 to_bits(64, 0) ", l) for l in raw]
	# Join the lines which continue an expression.
	lines = []
	for l in raw:
		if lines:
			p = lines[-1]
			depth = sum(p.count(c) for c in "([") - sum(p.count(c) for c in ")]")
			if (depth > 0 or re.search(r"(=|\?|\+|-|\*|@|&|\|)\s*$", p) and not p.rstrip().endswith(":")
				or re.match(r"\s*[:?+\-*@&|]", l)
				or (re.match(r"\s*else\b", l) and re.search(r"\bthen\b", p))):
				lines[-1] = p + " " + l.strip()
				continue
		lines.append(l)
	out, shl1 = [], {}
	for l in lines:
		ind = l[:len(l) - len(l.lstrip())]
		l = re.sub(r"\{\s*vxsat\s*=\s*1\s*;\s*([^{}]*?)\s*\}", r"SAT(\1)", l)   # { vxsat = 1; value }
		stmts, s, k = [], l.strip(), 0
		while True:                           # a; b
			p, _ = _split_top(s[k:], (";",))
			if p < 0:
				stmts.append(s[k:])
				break
			stmts.append(s[k:k + p])
			k += p + 1
		for s in (x.strip() for x in stmts if x.strip()):
			m = re.match(r"for\s+(\w+)\s*=\s*(.*?)\s*\.\.\s*(.*?)\s*:$", s)
			if m:
				out.append(f"{ind}for {m.group(1)} in range(int({_ops(_expr(m.group(2)))}), int({_ops(_expr(m.group(3)))}) + 1):")
				continue
			m = re.match(r"while\s*(.*?)\s*do$", s)
			if m:
				out.append(f"{ind}while {_ops(_expr(m.group(1)))}:")
				continue
			# The one place where the notation is English: "if t overflows signed16",
			# said of t = a << 1; read as the shift having lost the sign of a.
			m = re.match(r"(\w+)\s*=\s*(\w+)\s*<<\s*1$", s)
			if m:
				shl1[m.group(1)] = m.group(2)
			s = re.sub(r"\b(\w+) overflows signed\d+",
				lambda m: f"(signed({shl1[m.group(1)]}) * 2 != signed({m.group(1)}))", s)
			m = re.match(r"(else\s+if|elif|if)\b\s*(.*?)\s*:?$", s)
			if m and _split_top(m.group(2), ("then",))[0] < 0:
				kw = ("if" if m.group(1) == "if" else "elif")
				out.append(f"{ind}{kw} {_ops(_expr(m.group(2)))}:")
				continue
			if re.match(r"else\s*:?$", s):
				out.append(ind + "else:")
				continue
			m = re.match(r"(\w+)\s*:\s*bits\((\d+)\)\s*=\s*(.*)$", s)     # name : bits(n) = value
			if m:
				out.append(f"{ind}{m.group(1)} = to_bits({m.group(2)}, {_ops(_expr(m.group(3)))})")
				continue
			p, sep = _split_top(s, ("+=", "-=", "="))
			if p >= 0 and not s[p:p + 2] == "==" and s[p - 1:p] not in ("!", "<", ">", "="):
				out.append(f"{ind}{_ops(_expr(s[:p]))} {sep} {_ops(_expr(s[p + len(sep):]))}")
			else:
				out.append(ind + _ops(_expr(s)))
	return "\n".join(out)


_cache = {}


# Execute a pseudocode block on X; regs are rd, rs1, rs2 by register number.
def run(code, X, imm=0, **regs):
	if code not in _cache:
		_cache[code] = compile(translate(code), "<pseudocode>", "exec")
	env = dict(ENV)
	env["X"] = Regs(X)
	env["vxsat"] = 0
	env["d"] = V(0)

	def sat(x):
		env["vxsat"] = 1
		return x
	env["SAT"] = sat
	for k in ("rd", "rs1", "rs2"):
		r = regs.get(k, 0)
		env[k] = r
		env[k + "_p"] = r // 2
	for k in set(re.findall(r"\b(?:u|s)?imm\w*", code)):
		env[k] = V(imm)
	exec(_cache[code], env)
	return 1 if int(env["vxsat"]) else 0
