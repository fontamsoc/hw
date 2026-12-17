#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
# 20261216 (c) William Fonkou Tambe

# Generate a self-checking RV32 program which runs the P instructions of the ftpu
# (PURV32P) against the reference model, pmodel.py. The program is a sequence of
# blocks: each block loads the registers of the pool from a table, runs a few
# instructions emitted as .word, then compares every register of the pool and
# vxsat with the values which the model computed, printing the failing block
# and register otherwise. With --left-out, the program runs instead the
# instructions which the pu leaves out, through the sequences which stand for
# them (pmacros.h, cf. gen_pmacros.py), against the pseudocode of the spec run
# as it is written (pseudo.py).
#
# Usage:
# 	gen_ptest.py <out.S> [--seed N] [--blocks N] [--irq] [--no-zbb] [--only NAME,...]
# 		[--left-out [--macros pmacros.h]]

import argparse
import os
import random
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import pmodel
import pseudo
import pspec

M32 = 0xFFFFFFFF
POOL = [1] + list(range(8, 24))          # x1 and x8..x23

# Seeded by main().
rnd = random.Random()

# Count of the times that each instruction saturated.
satcnt = {}

EDGE8 = [0x00, 0x01, 0x7f, 0x80, 0xff, 0xfe, 0x40, 0xc0]
EDGE16 = [0x0000, 0x0001, 0x7fff, 0x8000, 0xffff, 0x8001, 0x4000, 0xc000, 0x00ff, 0xff00]
EDGE32 = [0, 1, 0x7fffffff, 0x80000000, 0xffffffff, 0x80000001, 0x40000000, 0xc0000000, 0x0000ffff,
	0xffff0000, 0x00010000]


# Return a random value of a register, biased toward edge values of elements.
def rval():
	k = rnd.random()
	if k < 0.35:
		return rnd.getrandbits(32)
	if k < 0.55:
		return sum((rnd.choice(EDGE8) if rnd.random() < 0.7 else rnd.getrandbits(8)) << (8 * i) for i in range(4))
	if k < 0.75:
		return sum((rnd.choice(EDGE16) if rnd.random() < 0.7 else rnd.getrandbits(16)) << (16 * i) for i in range(2))
	if k < 0.87:
		return rnd.choice(EDGE32)
	if k < 0.95:    # small signed values: shift amounts, near-saturation operands
		return rnd.randint(-40, 40) & M32
	return (rnd.getrandbits(24) << 8) | (rnd.randint(-36, 36) & 0xFF)


# Return a random register of the pool, or x0 now and then.
def reg(allow_zero=True):
	if allow_zero and rnd.random() < 0.06:
		return 0
	return rnd.choice(POOL)


class Emit:
	def __init__(self):
		self.code = []      # (word, comment)
		self.X = None
		self.sat = 0

	def base(self, word, cmt):
		self.code.append((word & M32, cmt))


# Place the immediate operand of instruction i into its field.
def enc_imm(i, imm):
	f = i.imm_field
	lo, w = i.fields[f]
	if f == "imm[8:0|9]":          # pli.h: bits 24:16 = imm[8:0], bit 15 = imm[9]
		v = ((imm & 0x1ff) << 1) | ((imm >> 9) & 1)
	elif f == "imm[6|15:7]":       # plui.h: bit 24 = imm16[6], bits 23:15 = imm16[15:7]
		v = ((imm & 1) << 9) | ((imm >> 1) & 0x1ff)
	else:
		v = imm & ((1 << w) - 1)
	return v << lo


# Return a random immediate operand of the instruction i, 0 when it has none.
def imm_range(i):
	f = i.imm_field
	if f is None:
		return 0
	if f.startswith("uimm"):
		return rnd.getrandbits(int(f[4:]))
	if f == "imm[7:0]":
		return rnd.getrandbits(8)
	return rnd.getrandbits(10)


CORNER16 = (0x8000, 0x7FFF, 0x8001, 0x4000, 0xC000, 0xFFFF, 0, 1)
CORNER32 = (0x80000000, 0x7FFFFFFF, 0x80000001, 0x40000000, 0xC0000000, 0x80008000)


# Return a random value of a register which is likely to make an instruction saturate.
def corner():
	if rnd.random() < 0.3:
		return rnd.choice(CORNER32)
	return rnd.choice(CORNER16) << 16 | rnd.choice(CORNER16)


# Emit one P instruction with random operands and apply it to the model state.
def do_p(em, i):
	X = em.X
	imm = imm_range(i)
	word = i.match
	if i.imm_field:
		word |= enc_imm(i, imm)
	rd = reg()
	rs1 = reg() if i.has_rs1 else 0
	rs2 = reg() if i.has_rs2 else 0
	# bias toward operand aliasing, which is what the scoreboard has to get right
	if i.has_rs1 and rnd.random() < 0.15:
		rs1 = rd
	if i.has_rs2 and rnd.random() < 0.15:
		rs2 = rd
	word |= rd << 7
	if i.has_rs1:
		word |= rs1 << 15
	if i.has_rs2:
		word |= rs2 << 20
	if i.vxsat and rnd.random() < 0.2:
		# Operands which make it saturate, when a few tries find some: those of a
		# multiply are too few to be met by chance.
		for _ in range(200):
			a = corner() if rs1 else 0
			b = a if rs2 == rs1 else corner() if rs2 else 0
			if pmodel.exec_single(i.name, a, b, imm)[1]:
				for r, v in ((rs1, a), (rs2, b)):
					if r:
						X[r] = v
						em.code.append((None, f"li   x{r}, 0x{v:08x}"))
				break
	res, sat = pmodel.exec_single(i.name, X[rs1], X[rs2], imm)
	if rd:
		X[rd] = res & M32
	em.sat |= sat
	satcnt[i.name] = satcnt.get(i.name, 0) + sat
	em.code.append((word, f"{i.name.lower()} x{rd}, x{rs1}, x{rs2} imm={imm}"))


PAIRS = [(r, r + 1) for r in range(8, 24, 2)]         # the even-odd pairs of the pool
AMOUNT = re.compile(r"^(?!PADD|PREDSUM).*(S(LL|LA|RL|RA|RAR)$|CLIP|^(SLX|SRX)$|\.D?[BHW]S$)")
EDGES = (0, 1, 2, 7, 8, 9, 15, 16, 17, 30, 31, 32, 33, 47, 48, 62, 63)


# Return a random register pair of the pool, or the pair made of x0 now and then.
def pair():
	return (0, 0) if rnd.random() < 0.04 else rnd.choice(PAIRS)


# Emit the macro of an instruction left out, with random operands, and apply the
# pseudocode of the instruction, which code holds, to the model state; mn names
# the macro of an instruction.
def do_left(em, i, code, mn):
	X, f = em.X, i.fields
	d = pair() if i.rd_p else reg()
	ops, model = [], {"rd": d[0] if i.rd_p else d}
	ops += [f"x{r}" for r in (d if i.rd_p else (d,))]
	for k in ("rs1", "rs2"):
		if k + "_p" in f:
			r = d if (i.rd_p and rnd.random() < 0.25) else pair()
			ops += [f"x{r[0]}", f"x{r[1]}"]
			model[k] = r[0]
		elif k in f:
			r = reg()
			if rnd.random() < 0.25:         # a single source which is also a destination
				r = rnd.choice(d) if i.rd_p else d
			ops.append(f"x{r}")
			model[k] = r
	imm = 0
	if i.imm_field:
		w = f[i.imm_field][1]
		imm = rnd.getrandbits(w)
		if i.imm_field.startswith("uimm") and rnd.random() < 0.5:
			imm = rnd.choice([e for e in EDGES if e < (1 << w)])
		ops.append(f"{imm}")
	if ("rs2" in f and model["rs2"] and AMOUNT.search(i.name)
		and rnd.random() < 0.6):
		# a shift amount: make it one that matters, with noise above the bits which count
		v = (rnd.getrandbits(32) & ~0xff) | rnd.choice(EDGES) | (rnd.choice((0, 0, 0x40, 0x80, 0xc0)))
		r2 = model["rs2"]
		em.code.append((None, f"li   x{r2}, 0x{v:08x}"))
		X[r2] = v
	if i.vxsat and rnd.random() < 0.2:
		# Sources which make it saturate, when a few tries find some.
		srcs = sorted({int(o[1:]) for o in ops[(2 if i.rd_p else 1):] if o.startswith("x")} - {0})
		for _ in range(30):
			Y = list(X)
			for r in srcs:
				Y[r] = corner()
			if pseudo.run(code[i.name], list(Y), imm=imm, **model):
				for r in srcs:
					X[r] = Y[r]
					em.code.append((None, f"li   x{r}, 0x{Y[r]:08x}"))
				break
	sat = pseudo.run(code[i.name], X, imm=imm, **model)
	em.sat |= sat
	satcnt[i.name] = satcnt.get(i.name, 0) + sat
	opstr = ", ".join(ops)
	em.code.append((None, f"{mn(i.name)} {opstr}"))


# A base, M or Zbb instruction, or a read of vxsat, between P instructions. The Zbb
# ones and the shifts are the neighbours of rev, abs, cls and pack in OP and OP-IMM,
# which the decode of those four has to leave alone; with no_zbb, none of Zbb.
def do_base(em, no_zbb):
	X = em.X
	k = rnd.randrange(7)
	if k == 4 and no_zbb:
		k = 2
	rd, rs1, rs2 = reg(), reg(), reg()
	a = X[rs1]
	if k == 0:
		w = 0x00000033 | rd << 7 | rs1 << 15 | rs2 << 20
		v = a + X[rs2]; c = "add"
	elif k == 1:
		w = 0x40000033 | rd << 7 | rs1 << 15 | rs2 << 20
		v = a - X[rs2]; c = "sub"
	elif k == 2:
		w = 0x00004033 | rd << 7 | rs1 << 15 | rs2 << 20
		v = a ^ X[rs2]; c = "xor"
	elif k == 3:
		w = 0x02000033 | rd << 7 | rs1 << 15 | rs2 << 20
		v = a * X[rs2]; c = "mul"
	elif k == 4:
		sh = rnd.randrange(32)
		c, w, v = rnd.choice((
			("min",    0x0a004033 | rs2 << 20, a if pmodel.sx(a, 32) < pmodel.sx(X[rs2], 32) else X[rs2]),
			("clz",    0x60001013, 32 - a.bit_length()),
			("ctz",    0x60101013, (a & -a).bit_length() - 1 if a else 32),
			("cpop",   0x60201013, bin(a).count("1")),
			("sext.b", 0x60401013, pmodel.sx(a & 0xff, 8)),
			("sext.h", 0x60501013, pmodel.sx(a & 0xffff, 16)),
			("rev8",   0x69805013, int.from_bytes(a.to_bytes(4, "little"), "big")),
			("orc.b",  0x28705013, sum(0xff << s for s in (0, 8, 16, 24) if (a >> s) & 0xff)),
			(f"rori {sh}", 0x60005013 | sh << 20, (a >> sh) | (a << (32 - sh)))))
		w |= rd << 7 | rs1 << 15
	elif k == 5:
		sh = rnd.randrange(32)
		c, w, v = rnd.choice((
			(f"slli {sh}", 0x00001013, a << sh),
			(f"srli {sh}", 0x00005013, a >> sh),
			(f"srai {sh}", 0x40005013, pmodel.sx(a, 32) >> sh)))
		w |= rd << 7 | rs1 << 15 | sh << 20
	else:
		w = 0x00902073 | rd << 7            # csrrs rd, vxsat, x0
		v = em.sat; c = "csrr vxsat"
	if rd:
		X[rd] = v & M32
	em.code.append((w, f"{c} x{rd}, x{rs1}, x{rs2}"))


# Machine timer interrupts at pseudo-random intervals: the handler only rearms the timer,
# with x26 and x27, which nothing else uses, and returns; any other trap is reported.
IRQ_SETUP = """	la   x26, irq_handler
	csrw mtvec, x26
	li   x27, 12345
	csrw 0x35d, x0         /* mtimecmp, high word */
	csrr x26, cycle
	addi x26, x26, 100
	csrw 0x34d, x26        /* mtimecmp, low word */
	li   x26, 0x80
	csrw mie, x26          /* MTIE */
	csrsi mstatus, 8       /* MIE */
"""
IRQ_HANDLER = """
	.balign 4
irq_handler:
	csrr x26, mcause
	bgez x26, trap
	addi x25, x25, 1       /* interrupts taken */
	slli x26, x27, 2
	add  x27, x27, x26
	addi x27, x27, 1
	srli x26, x27, 8
	andi x26, x26, 63
	addi x26, x26, 12
	csrw 0x35d, x0
	csrr x27, cycle        /* x27 doubles as the seed: the cycle count is mixed in */
	add  x26, x26, x27
	csrw 0x34d, x26
	mret
trap:
	csrci mstatus, 8
	la   x31, msg_trap
	jal  x5, puts
	csrr x31, mcause
	jal  x5, puthex
	csrr x31, mepc
	jal  x5, puthex
	j    halt
"""


# Return the start of the program, up to its subroutine load_regs.
def prologue(args):
	irq = (IRQ_SETUP if args.irq else "")
	return f"""/* Generated by gen_ptest.py --seed {args.seed} --blocks {args.blocks}; do not edit. */
#define SERIAL 0xf80
	.section .text._start
	.global _start
_start:
	la   tp, table
	li   gp, 0
	li   x25, 0
	csrw 0x009, x0
{irq}	j    blocks

load_regs:"""


# Return the subroutines of the program which follow check_regs, up to its blocks.
def epilogue(args):
	irq = (IRQ_HANDLER if args.irq else "")
	return f"""
/* Print "FAIL <block> <register> <expected> <got>" in hexadecimal and halt. */
fail:
	mv   x29, x6           /* expected */
	la   x31, msg_fail
	jal  x5, puts
	mv   x31, gp
	jal  x5, puthex
	mv   x31, x7
	jal  x5, puthex
	mv   x31, x29
	jal  x5, puthex
	j    halt
puts:
	li   x6, SERIAL
2:	lbu  x30, 0(x31)
	beqz x30, 3f
	sw   x30, 0(x6)
	addi x31, x31, 1
	j    2b
3:	jr   x5
puthex:
	li   x6, SERIAL
	li   x30, 28
4:	srl  x28, x31, x30
	andi x28, x28, 15
	addi x28, x28, -10
	bltz x28, 5f
	addi x28, x28, 39
5:	addi x28, x28, 58
	sw   x28, 0(x6)
	addi x30, x30, -4
	bgez x30, 4b
	li   x28, 32
	sw   x28, 0(x6)
	jr   x5
pass:
	la   x31, msg_pass
	jal  x5, puts
	mv   x31, gp
	jal  x5, puthex
	la   x31, msg_irqs
	jal  x5, puts
	mv   x31, x25
	jal  x5, puthex
halt:
	csrci mstatus, 8
	li   x29, 10
	li   x6, SERIAL
	sw   x29, 0(x6)
	sw   x29, 0(x6)
	csrw mtvec, x0
	ebreak
{irq}
	.section .rodata
msg_fail: .asciz "FAIL block reg expected: "
msg_pass: .asciz "P-EXT PASS blocks: "
msg_trap: .asciz "TRAP mcause mepc: "
msg_irqs: .asciz "interrupts: "
	.section .text._start
blocks:"""


def main():
	p = argparse.ArgumentParser(description="generate a self-checking program of P instructions")
	p.add_argument("out", metavar="out.S")
	p.add_argument("--seed", type=int, default=1)
	p.add_argument("--blocks", type=int, default=3000)
	p.add_argument("--no-zbb", action="store_true",
		help="for a pu built without PURV32ZBB: emit none of its instructions")
	p.add_argument("--only", default="")
	p.add_argument("--irq", action="store_true", help="run under pseudo-random machine timer interrupts")
	p.add_argument("--left-out", action="store_true", help="the instructions left out, through their macros")
	p.add_argument("--macros", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "pmacros.h"))
	args = p.parse_args()
	rnd.seed(args.seed)

	ins = pspec.load_rv32()
	impl = pspec.implemented(ins)
	code, mn = None, None
	if args.left_out:
		# Only now: gen_pmacros checks the sequences of the whole table as it loads.
		import gen_pmacros
		mn = gen_pmacros.mn
		code = pseudo.load()
		have = set(re.findall(r"^\.macro (\S+)", open(args.macros).read(), flags=re.M))
		names = {i.name for i in impl}
		impl = [i for i in ins if i.name not in names and mn(i.name) in have]
	if args.only:
		want = set(args.only.split(","))
		impl = [i for i in impl if i.name in want]
	assert impl

	blocks = []
	count = {}
	REPS = 2 if args.left_out else 4
	for b in range(args.blocks):
		em = Emit()
		init = {r: rval() for r in POOL}
		em.X = [0] * 32
		for r in POOL:
			em.X[r] = init[r]
		if b < len(impl) * REPS:
			n = 1                               # directed: every instruction alone, REPS times
			picks = [impl[b % len(impl)]]
		else:
			n = rnd.randint(2, 5 if args.left_out else 10)
			picks = [rnd.choice(impl) for _ in range(n)]
		for i in picks:
			if n > 1 and rnd.random() < 0.2:
				do_base(em, args.no_zbb)
			if args.left_out:
				do_left(em, i, code, mn)
			else:
				do_p(em, i)
			count[i.name] = count.get(i.name, 0) + 1
		blocks.append((init, em.code, [em.X[r] for r in POOL], em.sat))

	o = [prologue(args)]
	if args.left_out:
		o[0] = o[0].replace("#define SERIAL", "#include \"pmacros.h\"\n#define SERIAL")
	for k, r in enumerate(POOL):
		o.append(f"\tlw   x{r}, {4 * k}(tp)")
	o.append(f"\taddi tp, tp, {4 * len(POOL)}")
	o.append("\tjr   x5")
	o.append("")
	o.append("check_regs:")
	for k, r in enumerate(POOL):
		o.append(f"\tli   x7, {r}")
		o.append(f"\tlw   x6, {4 * k}(tp)")
		o.append(f"\tbne  x6, x{r}, fail")
	o.append("\tli   x7, 99")
	o.append("\tcsrrw x28, 0x009, x0")
	o.append(f"\tlw   x6, {4 * len(POOL)}(tp)")
	o.append("\tbne  x6, x28, fail")
	o.append(f"\taddi tp, tp, {4 * len(POOL) + 4}")
	o.append("\taddi gp, gp, 1")
	o.append("\tjr   x5")
	o.append(epilogue(args))
	for b, (init, words, exp, sat) in enumerate(blocks):
		o.append(f"\tjal  x5, load_regs  /* block {b} */")
		for w, c in words:
			o.append(f"\t{c}" if w is None else f"\t.word 0x{w:08x}  /* {c} */")
		o.append("\tjal  x5, check_regs")
	o.append("\tj    pass")
	o.append("\t.section .rodata")
	o.append("\t.balign 4")
	o.append("table:")
	for b, (init, words, exp, sat) in enumerate(blocks):
		o.append("\t.word " + ", ".join(f"0x{init[r]:08x}" for r in POOL))
		o.append("\t.word " + ", ".join(f"0x{v:08x}" for v in exp) + f", {sat:d}")
	open(args.out, "w").write("\n".join(o) + "\n")
	with open(os.path.splitext(args.out)[0] + ".lst", "w") as f:
		for b, (init, words, exp, sat) in enumerate(blocks):
			f.write(f"block {b} (0x{b:x}) vxsat={sat:d}\n")
			for w, c in words:
				word = ("        " if w is None else f"{w:08x}")
				f.write(f"    {word}  {c}\n")
			for k, r in enumerate(POOL):
				f.write(f"    x{r:<2} {init[r]:08x} -> {exp[k]:08x}\n")
	tot = sum(len(c) for _, c, _, _ in blocks)
	least = min(count.values())
	nsat = sum(1 for b in blocks if b[3])
	sys.stderr.write(f"{len(blocks)} blocks, {tot} instructions, {len(count)} distinct P instructions "
		f"(min {least} uses), {nsat} saturating blocks\n")
	cansat = [i.name for i in impl if i.vxsat and i.name in count]
	if cansat:
		never = [n for n in cansat if not satcnt.get(n)]
		least = min(satcnt.get(n, 0) for n in cansat)
		nev = ((": never " + " ".join(never).lower()) if never else "")
		sys.stderr.write(f"{len(cansat)} of them can set vxsat, the one which did least did {least} times{nev}\n")


if __name__ == "__main__":
	main()
