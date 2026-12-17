#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
# 20261216 (c) William Fonkou Tambe

# The RV32 P instruction table, p-rv32-v0.6.tsv (cf. parse_spec.py), and the
# subset of it which the ftpu implements, PURV32P. Run as a script, it prints
# the count of the instructions by the registers which they read and write.
# The environment variable PSPEC_TSV names another table.
#
# Usage:
# 	pspec.py

import collections
import os

TABLE = os.environ.get("PSPEC_TSV",
	os.path.join(os.path.dirname(os.path.abspath(__file__)), "p-rv32-v0.6.tsv"))


class Insn:
	def __init__(self, line):
		name, match, mask, fields, flags = line.rstrip("\n").split("\t")
		self.name = name
		self.match, self.mask = int(match, 16), int(mask, 16)
		self.fields = {}
		for f in filter(None, fields.split(",")):
			nm, lo, w = f.rsplit(":", 2)
			self.fields[nm] = (int(lo), int(w))
		flags = flags.split(",")
		self.vxsat = "sat" in flags      # sets vxsat
		self.reads_rd = "rdr" in flags   # reads its destination
		self.is_mul = "mul" in flags     # needs a multiplier
		self.rd_p = "rd_p" in self.fields
		self.rs1_p = "rs1_p" in self.fields
		self.rs2_p = "rs2_p" in self.fields
		self.has_rs1 = "rs1" in self.fields or self.rs1_p
		self.has_rs2 = "rs2" in self.fields or self.rs2_p
		self.pair = self.rd_p or self.rs1_p or self.rs2_p
		self.imm_field = None
		for k in self.fields:
			if k.startswith(("uimm", "imm")):
				self.imm_field = k
		# registers the instruction reads and writes
		self.nsrc = (((2 if self.rs1_p else 1) if self.has_rs1 else 0) +
			((2 if self.rs2_p else 1) if self.has_rs2 else 0) +
			((2 if self.rd_p else 1) if self.reads_rd else 0))
		self.ndst = 2 if self.rd_p else 1

	def __repr__(self):
		return f"<{self.name} {self.match:08x}/{self.mask:08x}>"


# Return the instructions of the table, ie: those which apply to RV32.
def load_rv32():
	return [Insn(l) for l in open(TABLE) if l.strip() and not l.startswith("#")]


# Return the instructions which the ftpu implements: those which, like every
# instruction of the pu, read at most two registers and write one. Left out:
# what reads its destination as a third source (mvm, mvmn, merge, slx, srx,
# pabdsumau.b, the multiply-accumulates), and the double-wide instructions, on
# register pairs.
def implemented(insns):
	return [i for i in insns if not i.pair and not i.reads_rd]


# Return a row of the table which main() prints.
def row(*v):
	return f"{v[0]:<6} {v[1]:<6} {v[2]:<8} {v[3]:<18} {v[4]:>5} {v[5]:>5} {v[6]:>7}  {v[7]}"


def main():
	ins = load_rv32()
	impl = implemented(ins)
	names = {i.name for i in impl}
	print(f"RV32 P instructions: {len(ins)} ({sum(i.vxsat for i in ins)} set vxsat, "
		f"{sum(i.reads_rd for i in ins)} read their destination, "
		f"{sum(i.is_mul for i in ins)} need a multiplier)")
	print(f"implemented: {len(impl)}")
	cls = collections.OrderedDict()
	for i in ins:
		k = (f"{i.ndst} dst", f"{i.nsrc} src",
			"rd read" if i.reads_rd else "-",
			" ".join(f for f in ("rd_p", "rs1_p", "rs2_p") if f in i.fields) or "single registers")
		c = cls.setdefault(k, [0, 0, 0, []])
		c[0] += 1
		c[1] += i.is_mul
		c[2] += i.name in names
		c[3].append(i.name.lower())
	print(row("", "", "", "operand fields", "count", "mul", "PURV32P", "examples"))
	for k in sorted(cls):
		c = cls[k]
		print(row(*k, c[0], c[1], c[2], " ".join(c[3][:4])))


if __name__ == "__main__":
	main()
