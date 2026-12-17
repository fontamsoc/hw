#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
# 20261216 (c) William Fonkou Tambe

# Check pseudo.py, which runs the pseudocode of the spec, against pmodel.py, the
# model written by hand which the pu is tested against, on the instructions
# which both have. Every pseudocode block of the table is also run, to show that
# it can be. What agrees here is the reading of the notation (class V of
# pseudo.py), on which the reference for the instructions which the pu leaves
# out depends (gen_ptest.py --left-out).
#
# Usage:
# 	check_pseudo.py [--cases N] [--seed N]

import argparse
import os
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import pmodel
import pseudo
import pspec

EDGE = [0, 1, 0x7f, 0x80, 0xff, 0x7fff, 0x8000, 0xffff, 0x7fffffff, 0x80000000, 0xffffffff,
	0x80008000, 0x7fff7fff, 0x80808080, 0x7f7f7f7f, 0x40004000, 0xc000c000]


# Return a random operand, biased toward edge values and shift amounts.
def val(rnd):
	r = rnd.random()
	if r < 0.3:
		return rnd.choice(EDGE)
	if r < 0.45:
		return (rnd.getrandbits(32) & ~0xff) | (rnd.randint(-40, 40) & 0xff)     # shift amounts
	if r < 0.6:
		return sum(rnd.choice((0, 1, 0x7f, 0x80, 0xff, rnd.getrandbits(8))) << (8 * k) for k in range(4))
	return rnd.getrandbits(32)


def main():
	p = argparse.ArgumentParser(description="check pseudo.py against pmodel.py")
	p.add_argument("--cases", type=int, default=2000)
	p.add_argument("--seed", type=int, default=1)
	args = p.parse_args()
	rnd = random.Random(args.seed)
	code = pseudo.load()
	ins = pspec.load_rv32()
	impl = pspec.implemented(ins)
	bad = []
	for i in impl:
		for t in range(args.cases):
			X = [0] + [val(rnd) for _ in range(31)]
			rd, rs1, rs2 = rnd.choice((10, 0)) if t % 50 == 49 else 10, rnd.choice((11, 10, 0)), rnd.choice((12, 10, 11))
			imm = rnd.getrandbits(i.fields[i.imm_field][1]) if i.imm_field else 0
			want, wsat = pmodel.exec_single(i.name, X[rs1], X[rs2], imm)
			sat = pseudo.run(code[i.name], X, imm=imm, rd=rd, rs1=rs1, rs2=rs2)
			if (rd and X[rd] != want) or sat != wsat:
				bad.append(i.name)
				break
	ran = 0
	for i in ins:
		for t in range(20):
			X = [0] + [val(rnd) for _ in range(31)]
			pseudo.run(code[i.name], X, imm=rnd.getrandbits(i.fields[i.imm_field][1]) if i.imm_field else 0,
				rd=10, rs1=rnd.choice((12, 0)), rs2=14)
		ran += 1
	print(f"pseudocode and model agree on {len(impl) - len(bad)} of {len(impl)} instructions, "
		f"{args.cases} cases each; {ran} of {len(ins)} blocks run")
	if bad:
		print("differ:", " ".join(bad))
		sys.exit(1)


if __name__ == "__main__":
	main()
