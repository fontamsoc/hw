#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
# 20261216 (c) William Fonkou Tambe

# Print the size of each macro of pmacros.h, in instructions, by assembling it.
# A macro whose sequence depends on its immediate is assembled for every value
# of it, and its smallest and largest sizes are given. The size is that of the
# code, both sides of a branch included. Without --each, the summary by kind
# which cpu/P-EXTENSION.md quotes.
#
# Usage:
# 	pmacros_size.py [--cc riscv32-unknown-elf-gcc] [--each]

import argparse
import collections
import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import gen_pmacros
import pspec

REG = dict(rd="a0", rdl="a0", rdh="a1", rs1="a2", rs1l="a2", rs1h="a3", rs2="a4", rs2l="a4", rs2h="a5")


# Return the kind of the instruction i, as the summary groups them.
def kind(i):
	packed = i.name.startswith("P")
	if i.is_mul:
		return "multiplies of elements of registers" if packed else "multiplies of a word, or of halfwords of it"
	if i.name in gen_pmacros.HALVES:
		return "double-wide, the same operation on each register"
	if i.name.startswith(("PREDSUM", "ADDD", "SUBD")):
		return "sums over a pair, addd and subd"
	if not i.pair:
		return "mvm, mvmn, merge, slx, srx, pabdsumau.b"
	n = i.name.split(".")[0]
	if "CLIP" in n:
		return "narrowing clips, " + ("of elements" if packed else "of a pair to a word")
	if n.lstrip("P").startswith("NSR"):
		return "narrowing shifts, " + ("of elements" if packed else "of a pair to a word")
	return "widening add, subtract, shift, zip, " + ("of elements" if packed else "of a word")


def main():
	p = argparse.ArgumentParser(description="print the size of each macro of pmacros.h")
	p.add_argument("--cc", default="riscv32-unknown-elf-gcc")
	p.add_argument("--each", action="store_true")
	args = p.parse_args()
	ins = pspec.load_rv32()
	left = [i for i in ins if i.name not in gen_pmacros.IMPL]
	src, labels = ["#include \"pmacros.h\"", "\t.text"], []
	for i in left:
		imms = range(1 << i.fields[i.imm_field][1]) if i.imm_field else (None,)
		base = re.sub(r"\W", "_", i.name)
		for v in imms:
			l = f"L_{base}_{v}"
			labels.append((i.name, l))
			ops = ", ".join(REG[p] if p != "imm" else str(v) for p in gen_pmacros.params(i))
			src.append(f"{l}:\n\t{gen_pmacros.mn(i.name)} {ops}")
	src.append("L_end:")
	with tempfile.TemporaryDirectory() as d:
		open(d + "/s.S", "w").write("\n".join(src) + "\n")
		subprocess.run([args.cc, "-march=rv32im_zba_zbb_zicsr", "-mabi=ilp32", "-mno-relax", "-c", "-I" + HERE,
			"-o", d + "/s.o", d + "/s.S"], check=True)
		nm = subprocess.run([args.cc.replace("gcc", "nm"), d + "/s.o"], check=True, capture_output=True,
			text=True).stdout
	addr = {l.split()[2]: int(l.split()[0], 16) for l in nm.split("\n") if len(l.split()) == 3}
	order = [l for _, l in labels] + ["L_end"]
	size = collections.OrderedDict()
	for k, (name, l) in enumerate(labels):
		size.setdefault(name, []).append((addr[order[k + 1]] - addr[l]) // 4)
	if args.each:
		for i in left:
			s = size[i.name]
			print(f"{i.name.lower():<14} {min(s):3} {max(s):3}  {kind(i)}")
	else:
		g = collections.OrderedDict()
		for i in left:
			g.setdefault(kind(i), []).append(size[i.name])
		tot = 0
		for k, v in g.items():
			lo, hi = min(min(s) for s in v), max(max(s) for s in v)
			typ = sorted(max(s) for s in v)[len(v) // 2]
			print(f"{k:<58} {len(v):3}   {lo:2} to {hi:2}, median {typ:2}")
			tot += len(v)
		print("total".ljust(58), f"{tot:3}")


if __name__ == "__main__":
	main()
