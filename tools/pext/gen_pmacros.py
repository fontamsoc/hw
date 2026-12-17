#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
# 20261216 (c) William Fonkou Tambe

# Generate pmacros.h, the assembler macros for the whole of RV32 P on a pu with
# PURV32P, as follow:
# - one macro per instruction which PURV32P has (160), which is its encoding, for
#   an assembler which does not know P;
# - one macro per instruction which it leaves out (286), which is a sequence of
#   the former and of RV32IM, Zba and Zbb instructions with the same effect,
#   vxsat included.
# A macro is named as its instruction, upper case, dots as underscores, and
# takes its operands in the order of the spec; a register pair is given as two
# registers, low then high. Which sequence stands for which instruction is
# decided here; whether it is right is decided by gen_ptest.py --left-out, which
# runs every macro against the pseudocode of the spec (pseudo.py).
#
# Usage:
# 	gen_pmacros.py <pmacros.h>

import argparse
import os
import string
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import pspec

ALL = pspec.load_rv32()
INS = {i.name: i for i in ALL}
IMPL = {i.name for i in pspec.implemented(ALL)}


def mn(name):
	return name.replace(".", "_")


# The parameters of the macro of instruction i.
def params(i):
	ps = []
	for f in ("rd", "rs1", "rs2"):
		if f + "_p" in i.fields:
			ps += [f + "l", f + "h"]
		elif f in i.fields:
			ps.append(f)
	if i.imm_field:
		ps.append("imm")
	return ps


# ---------------------------------------------------------------- the 160: encodings

def wrapper(i):
	op, f3, f7 = i.match & 0x7f, (i.match >> 12) & 7, (i.match >> 25) & 0x7f
	fs = i.fields
	if "rs2" in fs:
		return [f".insn r 0x{op:02x}, {f3}, 0x{f7:02x}, \\rd, \\rs1, \\rs2"]
	if "rs1" in fs:
		hi = (i.match >> 20) & 0xfff
		if i.imm_field:
			lo, w = fs[i.imm_field]
			assert lo == 20
			off = (0x1000 if hi & 0x800 else 0)
			e = f"((0x{hi:03x} | (\\imm)) - 0x{off:x})"
			chk = [f".if ((\\imm) < 0) || ((\\imm) > {(1 << w) - 1})",
				f".error \"{i.name.lower()}: immediate out of range\"", ".endif"]
		else:
			v = (hi - 0x1000 if hi & 0x800 else hi)
			e, chk = f"{v}", []
		return chk + [f".insn i 0x{op:02x}, {f3}, \\rd, \\rs1, {e}"]
	hi20, f = i.match >> 12, i.imm_field
	if f == "imm[7:0]":            # pli.b: insn[23:16]
		e = f"(0x{hi20:05x} | (((\\imm) & 0xff) << 4))"
	elif f == "imm[8:0|9]":        # pli.h: insn[24:16] = imm[8:0], insn[15] = imm[9]
		e = f"(0x{hi20:05x} | (((\\imm) & 0x1ff) << 4) | ((((\\imm) >> 9) & 1) << 3))"
	elif f == "imm[6|15:7]":       # plui.h: the 10 bits imm is bits 15:6 of each halfword
		e = f"(0x{hi20:05x} | ((((\\imm) >> 1) & 0x1ff) << 3) | (((\\imm) & 1) << 12))"
	else:
		raise KeyError(f)
	return [f".insn u 0x{op:02x}, \\rd, {e}"]


# ---------------------------------------------------------------- the 286: sequences

SUBST = dict(D="\\rd", DL="\\rdl", DH="\\rdh", A="\\rs1", AL="\\rs1l", AH="\\rs1h",
	B="\\rs2", BL="\\rs2l", BH="\\rs2h", N="(\\imm)",
	T0="PT0", T1="PT1", T2="PT2", T3="PT3", L=".Lpm\\@")
SEQ = {}


# Give the instructions named (space separated) the sequence text; $X in it are the
# operands (SUBST) and the keywords.
def seq(names, text, **kw):
	text = string.Template(text).safe_substitute(kw)       # a keyword may hold operands itself
	lines = [l.strip() for l in string.Template(text).substitute(SUBST).strip().split("\n") if l.strip()]
	for n in names.split():
		assert n in INS and n not in IMPL and n not in SEQ, n
		SEQ[n] = lines


# The mnemonic of a single-wide operation: a base instruction, or the macro of a P one.
def use(single):
	return mn(single) if single in IMPL else single.lower()


# ---- Double-wide instructions which are the same operation on each register of the pair.

DW = dict(PADD="add", PSUB="sub", PSADD="SADD", PSADDU="SADDU", PSSUB="SSUB", PSSUBU="SSUBU",
	PAADD="AADD", PAADDU="AADDU", PASUB="ASUB", PASUBU="ASUBU", PSH1ADD="sh1add",
	PSSH1SADD="SSH1SADD", PMIN="min", PMINU="minu", PMAX="max", PMAXU="maxu",
	PMSEQ="MSEQ", PMSLT="MSLT", PMSLTU="MSLTU", PSLLI="slli", PSRLI="srli", PSRAI="srai",
	PSATI="SATI", PUSATI="USATI", PSSLAI="SSLAI", PSRARI="SRARI")
DWS = dict(PADD="add", PSLL="sll", PSRL="srl", PSRA="sra", PSSHA="SSHA", PSSHAR="SSHAR",
	PSSHL="SSHL", PSSHLR="SSHLR")


def half_op(name):
	if name == "PSEXT.DH.B":
		return "PSEXT.H.B"
	if name in ("PSEXT.DW.B", "PSEXT.DW.H"):
		return "sext." + name[-1].lower()
	base, _, suf = name.partition(".")
	if name == "PPAIRE.DH":
		return "PACK"
	if suf in ("DB", "DH"):
		return base + "." + suf[1]
	if suf in ("DBS", "DHS"):
		return base + "." + suf[1:]
	if suf == "DHX":
		return base + ".HX"
	if suf == "DW":
		return DW.get(base)
	if suf == "DWS":
		return DWS.get(base)
	return None


for i in ALL:
	s = half_op(i.name)
	if i.name in IMPL or not i.rd_p or s is None or i.reads_rd or i.is_mul:
		continue
	assert s in IMPL or s == s.lower(), (i.name, s)
	f = i.fields
	if "rs2_p" in f:
		seq(i.name, "$OP $DL, $AL, $BL\n$OP $DH, $AH, $BH", OP=use(s))
	elif "rs2" in f:           # a second source which may also be one of the destinations
		seq(i.name, "$OP $T0, $AL, $B\n$OP $DH, $AH, $B\nmv $DL, $T0", OP=use(s))
	elif "rs1_p" in f and i.imm_field:
		seq(i.name, "$OP $DL, $AL, $N\n$OP $DH, $AH, $N", OP=use(s))
	elif "rs1_p" in f:
		seq(i.name, "$OP $DL, $AL\n$OP $DH, $AH", OP=use(s))
	else:
		seq(i.name, "$OP $DL, $N\n$OP $DH, $N", OP=use(s))
HALVES = set(SEQ)
NHALVES = len(SEQ)

# ---- Sums over a pair, 64 bits add and subtract.

for n in ("PREDSUM.DBS", "PREDSUM.DHS", "PREDSUMU.DBS", "PREDSUMU.DHS"):
	seq(n, "$OP $T0, $AL, $B\n$OP $D, $AH, $T0", OP=mn(n.replace(".D", ".")))
seq("ADDD", """
	add  $T0, $AL, $BL
	sltu $T0, $T0, $AL
	add  $T0, $T0, $AH
	add  $DH, $T0, $BH
	add  $DL, $AL, $BL""")
seq("SUBD", """
	sltu $T0, $AL, $BL
	sub  $T1, $AH, $BH
	sub  $DH, $T1, $T0
	sub  $DL, $AL, $BL""")

# ---- Single-register instructions which read their destination.

seq("MVM", "xor $T0, $D, $A\nand $T0, $T0, $B\nxor $D, $D, $T0")
seq("MVMN", "xor $T0, $D, $A\nand $T0, $T0, $B\nxor $D, $A, $T0")
seq("MERGE", "xor $T0, $A, $B\nand $T0, $T0, $D\nxor $D, $A, $T0")
seq("SLX", """
	srli $T0, $A, 1
	not  $T1, $B
	srl  $T0, $T0, $T1
	sll  $T1, $D, $B
	or   $D, $T1, $T0""")
seq("SRX", """
	slli $T0, $A, 1
	not  $T1, $B
	sll  $T0, $T0, $T1
	srl  $T1, $D, $B
	or   $D, $T1, $T0""")
seq("PABDSUMAU.B", "PABDSUMU_B $T0, $A, $B\nadd $D, $D, $T0")

# ---- Widening add and subtract. A byte is widened where it stands in its halfword: the
# even ones by psext.h.b, the odd ones by a shift right by 8; pack and ppairo.h then put
# the even and odd halfwords of the results back in order.

REPAIR = "PACK $DL, $T0, $T1\nPPAIRO_H $DH, $T0, $T1"
for n, op in (("PWADD.B", "PADD_H"), ("PWSUB.B", "PSUB_H")):
	seq(n, """
		PSEXT_H_B $T0, $A
		PSEXT_H_B $T1, $B
		$OP $T0, $T0, $T1
		PSRAI_H $T1, $A, 8
		PSRAI_H $T2, $B, 8
		$OP $T1, $T1, $T2
		""" + REPAIR, OP=op)
for n, op in (("PWADDU.B", "PADD_H"), ("PWSUBU.B", "PSUB_H")):
	# The even bytes: the halfwords less the odd bytes, which are computed first.
	seq(n, """
		PSRLI_H $T0, $A, 8
		PSRLI_H $T1, $B, 8
		$OP $T1, $T0, $T1
		$OP $T0, $A, $B
		PSLLI_H $T2, $T1, 8
		PSUB_H $T0, $T0, $T2
		""" + REPAIR, OP=op)
for n, op, lo, hi in (("PWADD.H", "add", "sext.h", "srai"), ("PWSUB.H", "sub", "sext.h", "srai"),
	("PWADDU.H", "add", "zext.h", "srli"), ("PWSUBU.H", "sub", "zext.h", "srli")):
	seq(n, """
		$LO $T0, $A
		$LO $T1, $B
		$HI $T2, $A, 16
		$HI $T3, $B, 16
		$OP $DL, $T0, $T1
		$OP $DH, $T2, $T3""", OP=op, LO=lo, HI=hi)
# The high word of a 33 bits sum or difference is the sign, or the carry, of its half.
for n, avg, op, sh in (("WADD", "AADD", "add", "srai"), ("WADDU", "AADDU", "add", "srli"),
	("WSUB", "ASUB", "sub", "srai"), ("WSUBU", "ASUBU", "sub", "srai")):
	seq(n, "$AVG $T0, $A, $B\n$OP $T1, $A, $B\n$SH $DH, $T0, 31\nmv $DL, $T1", AVG=avg, OP=op, SH=sh)

# ---- Widening shifts.

seq("PWSLLI.B", """
	.if $N < 8
	PSLLI_H $T0, $A, 8
	PSRLI_H $T0, $T0, 8 - $N
	.else
	PSLLI_H $T0, $A, $N
	.endif
	PSRLI_H $T1, $A, 8
	.if $N != 0
	PSLLI_H $T1, $T1, $N
	.endif
	""" + REPAIR)
seq("PWSLAI.B", """
	PSEXT_H_B $T0, $A
	PSRAI_H $T1, $A, 8
	.if $N != 0
	PSLLI_H $T0, $T0, $N
	PSLLI_H $T1, $T1, $N
	.endif
	""" + REPAIR)
seq("PWSLL.BS", """
	PSLLI_H $T0, $A, 8
	PSRLI_H $T0, $T0, 8
	PSLL_HS $T0, $T0, $B
	PSRLI_H $T1, $A, 8
	PSLL_HS $T1, $T1, $B
	""" + REPAIR)
seq("PWSLA.BS", """
	PSEXT_H_B $T0, $A
	PSLL_HS $T0, $T0, $B
	PSRAI_H $T1, $A, 8
	PSLL_HS $T1, $T1, $B
	""" + REPAIR)
for n, lo, hi in (("PWSLLI.H", "zext.h", "srli"), ("PWSLAI.H", "sext.h", "srai")):
	seq(n, "$LO $T0, $A\n$HI $T1, $A, 16\nslli $DL, $T0, $N\nslli $DH, $T1, $N", LO=lo, HI=hi)
for n, lo, hi in (("PWSLL.HS", "zext.h", "srli"), ("PWSLA.HS", "sext.h", "srai")):
	seq(n, "$LO $T0, $A\n$HI $T1, $A, 16\nsll $T0, $T0, $B\nsll $DH, $T1, $B\nmv $DL, $T0", LO=lo, HI=hi)
for n, sh in (("WSLLI", "srli"), ("WSLAI", "srai")):
	seq(n, """
		.if $N == 0
		$ZERO
		.elseif $N < 32
		$SH $T0, $A, 32 - $N
		slli $DL, $A, $N
		mv   $DH, $T0
		.else
		slli $DH, $A, $N - 32
		li   $DL, 0
		.endif""", SH=sh,
		ZERO="mv $DL, $A\nli $DH, 0" if n == "WSLLI" else "srai $T0, $A, 31\nmv $DL, $A\nmv $DH, $T0")
# By a register: both words for an amount below 32, then the choice on its bit 5.
for n, sh1, sh in (("WSLL", "srli", "srl"), ("WSLA", "srai", "sra")):
	seq(n, """
		sll  $T0, $A, $B
		$SH1 $T1, $A, 1
		not  $T2, $B
		$SH  $T1, $T1, $T2
		slli $T2, $B, 26
		srai $T2, $T2, 31
		xor  $T3, $T1, $T0
		and  $T3, $T3, $T2
		xor  $DH, $T1, $T3
		andn $DL, $T0, $T2""", SH1=sh1, SH=sh)
seq("WZIP16P", "PACK $T0, $A, $B\nPPAIRO_H $DH, $A, $B\nmv $DL, $T0")
seq("WZIP8P", "PPAIRE_B $T0, $A, $B\nPPAIRO_B $T1, $A, $B\n" + REPAIR)

# ---- Widening add and subtract into an accumulator.

ACCB = "PACK $T2, $T0, $T1\nPPAIRO_H $T0, $T0, $T1\nPADD_H $DL, $DL, $T2\nPADD_H $DH, $DH, $T0"
for n in ("PWADDA.B", "PWSUBA.B", "PWADDAU.B", "PWSUBAU.B"):      # the six first lines of pwadd.b, ...
	seq(n, "\n".join(SEQ[n.replace("A.", ".").replace("AU.", "U.")][:6]) + "\n" + ACCB)
for n, op, lo, hi in (("PWADDA.H", "add", "sext.h", "srai"), ("PWSUBA.H", "sub", "sext.h", "srai"),
	("PWADDAU.H", "add", "zext.h", "srli"), ("PWSUBAU.H", "sub", "zext.h", "srli")):
	seq(n, """
		$LO $T0, $A
		$LO $T1, $B
		$OP $T0, $T0, $T1
		$HI $T1, $A, 16
		$HI $T2, $B, 16
		$OP $T1, $T1, $T2
		add $DL, $DL, $T0
		add $DH, $DH, $T1""", OP=op, LO=lo, HI=hi)
ADD64 = "add $DL, $DL, $T0\nsltu $T0, $DL, $T0\nadd $T1, $T1, $T0\nadd $DH, $DH, $T1"
for n, avg, op, sh in (("WADDA", "AADD", "add", "srai"), ("WADDAU", "AADDU", "add", "srli"),
	("WSUBA", "ASUB", "sub", "srai"), ("WSUBAU", "ASUBU", "sub", "srai")):
	seq(n, "$OP $T0, $A, $B\n$AVG $T1, $A, $B\n$SH $T1, $T1, 31\n" + ADD64, AVG=avg, OP=op, SH=sh)

# ---- Narrowing shifts. From words to halfwords, pack takes the low halves; from
# halfwords to bytes, NARROW_B takes the low bytes of the four halfwords of T0 and T1.

NARROW_B = "PACK $T2, $T0, $T1\nPPAIRO_H $T0, $T0, $T1\nPPAIRE_B $D, $T2, $T0"
NEGAMT = "andi $T3, $B, 31\nneg $T3, $T3"      # a rounding shift right is sshar by minus the amount
for n, op in (("PNSRLI.H", "srli"), ("PNSRAI.H", "srai"), ("PNSRARI.H", "SRARI")):
	seq(n, "$OP $T0, $AL, $N\n$OP $T1, $AH, $N\nPACK $D, $T0, $T1", OP=op)
for n, op in (("PNSRL.HS", "srl"), ("PNSRA.HS", "sra")):
	seq(n, "$OP $T0, $AL, $B\n$OP $T1, $AH, $B\nPACK $D, $T0, $T1", OP=op)
seq("PNSRAR.HS", NEGAMT + "\nSSHAR $T0, $AL, $T3\nSSHAR $T1, $AH, $T3\nPACK $D, $T0, $T1")
for n, op in (("PNSRLI.B", "PSRLI_H"), ("PNSRAI.B", "PSRAI_H"), ("PNSRARI.B", "PSRARI_H")):
	seq(n, "$OP $T0, $AL, $N\n$OP $T1, $AH, $N\n" + NARROW_B, OP=op)
for n, op in (("PNSRL.BS", "PSRL_HS"), ("PNSRA.BS", "PSRA_HS")):
	seq(n, "$OP $T0, $AL, $B\n$OP $T1, $AH, $B\n" + NARROW_B, OP=op)
seq("PNSRAR.BS", NEGAMT + "\nPSSHAR_HS $T0, $AL, $T3\nPSSHAR_HS $T1, $AH, $T3\n" + NARROW_B)

# The low word of a pair shifted right by an immediate below 32, into T0.
LOW = "srli $T0, $AL, $N\nslli $T1, $AH, 32 - $N\nor $T0, $T0, $T1"
for n, sh in (("NSRLI", "srli"), ("NSRAI", "srai")):
	seq(n, """
		.if $N == 0
		mv   $D, $AL
		.elseif $N < 32
		srli $T0, $AL, $N
		slli $T1, $AH, 32 - $N
		or   $D, $T0, $T1
		.else
		$SH  $D, $AH, $N - 32
		.endif""", SH=sh)
seq("NSRARI", """
	.if $N == 0
	mv   $D, $AL
	.elseif $N < 32
	""" + LOW + """
	srli $T1, $AL, $N - 1
	andi $T1, $T1, 1
	add  $D, $T0, $T1
	.elseif $N == 32
	srli $T0, $AL, 31
	add  $D, $AH, $T0
	.else
	SRARI $D, $AH, $N - 32
	.endif""")
# By a register: the low word for an amount below 32 into T0, the high word shifted by
# the low 5 bits of the amount into T1, which is the result from 32 up; T2 says which.
FUNNEL = """
	srl  $T0, $AL, $B
	slli $T1, $AH, 1
	not  $T2, $B
	sll  $T1, $T1, $T2
	or   $T0, $T0, $T1
	$SH  $T1, $AH, $B
	slli $T2, $B, 26
	srai $T2, $T2, 31"""
PICK = "xor $T1, $T1, $T0\nand $T1, $T1, $T2\nxor $X, $T0, $T1"
for n, sh in (("NSRL", "srl"), ("NSRA", "sra")):
	seq(n, FUNNEL + "\n" + PICK, SH=sh, X=SUBST["D"])
# Rounded: plus the last bit shifted out, which is bit (amount - 1) of the pair.
seq("NSRAR", FUNNEL + "\n" + PICK + """
	andi $T3, $B, 63
	beqz $T3, ${L}b
	addi $T3, $T3, -1
	srl  $T1, $AL, $T3
	andi $T2, $T3, 32
	beqz $T2, ${L}a
	srl  $T1, $AH, $T3
${L}a:
	andi $T1, $T1, 1
	add  $T0, $T0, $T1
${L}b:
	mv   $D, $T0""", SH="sra", X=SUBST["T0"])


# ---- Narrowing clips. sati and usati clip a word, psati.h and pusati.h a halfword, and
# set vxsat as the instruction would. usati takes its source as signed: a value which
# may have its top bit set is first brought below it by a minimum with GUARD, which
# is large enough to still be clipped.

GUARD = "PLI_H $T2, 511"


# The text for the low register into T0, then for the high one into T1.
def two(s):
	return s.replace("#", "0").replace("@", "L") + "\n" + s.replace("#", "1").replace("@", "H")


for sfx, sh, shr, shv, sat, satn, mn_, usat, usatn, narrow, shlr, sshar in (
	("H", "srai", "SRARI", "sra", "SATI", 15, "minu", "USATI", 16, "PACK $D, $T0, $T1", "SSHLR", "SSHAR"),
	("B", "PSRAI_H", "PSRARI_H", "PSRA_HS", "PSATI_H", 7, "PMINU_H", "PUSATI_H", 8, NARROW_B, "PSSHLR_HS", "PSSHAR_HS")):
	lsh = "srli" if sfx == "H" else "PSRLI_H"
	lshv = "srl" if sfx == "H" else "PSRL_HS"
	kw = dict(SAT=sat, SATN=satn, USAT=usat, USATN=usatn, MIN=mn_, NARROW=narrow)
	S = two("$SH $T#, $A@, $X\n$SAT $T#, $T#, $SATN") + "\n$NARROW"
	seq("PNCLIPI." + sfx, S, SH=sh, X="$N", **kw)
	seq("PNCLIPRI." + sfx, S, SH=shr, X="$N", **kw)
	seq(f"PNCLIP.{sfx}S", S, SH=shv, X="$B", **kw)
	seq(f"PNCLIPR.{sfx}S", NEGAMT + "\n" + S, SH=sshar, X="$T3", **kw)
	U = two("$SH $T#, $A@, $X\n$USAT $T#, $T#, $USATN") + "\n$NARROW"
	U0 = GUARD + "\n" + two("$MIN $T#, $A@, $T2\n$USAT $T#, $T#, $USATN") + "\n$NARROW"
	UG = GUARD + "\n" + two("$SH $T#, $A@, $X\n$MIN $T#, $T#, $T2\n$USAT $T#, $T#, $USATN") + "\n$NARROW"
	seq("PNCLIPIU." + sfx, ".if $N == 0\n" + U0 + "\n.else\n" + U + "\n.endif", SH=lsh, X="$N", **kw)
	seq(f"PNCLIPU.{sfx}S", UG, SH=lshv, X="$B", **kw)
	# Rounded and unsigned: by 2 or more, a shift by 1 then an arithmetic rounding one;
	# by 1 or by a register, sshlr by minus the amount, which can reach the top bit.
	seq("PNCLIPRIU." + sfx, ".if $N == 0\n" + U0 + "\n.elseif $N == 1\nli $T3, -1\n"
		+ UG.replace("$X", "$T3").replace("$SH", shlr) + "\n.else\n"
		+ two("$SH $T#, $A@, 1\n$SHR $T#, $T#, $N - 1\n$USAT $T#, $T#, $USATN") + "\n$NARROW\n.endif",
		SH=lsh, SHR=shr, **kw)
	seq(f"PNCLIPRU.{sfx}S", NEGAMT + "\n" + UG, SH=shlr, X="$T3", **kw)

# From a pair to a word. SAT64 clips the 64 bits value whose low word is in T0.
SAT64 = """
	srai $T2, $T0, 31
	beq  $HI, $T2, ${L}s
	srai $T0, $HI, 31
	lui  $T2, 0x80000
	xnor $T0, $T0, $T2
	csrsi 0x009, 1
${L}s:
	mv   $D, $T0"""
USAT64 = "snez $T1, $HI\ncsrs 0x009, $T1\nneg $T1, $T1\nor $D, $LO, $T1"
ROUND = "add $T0, $T0, $T2\nsltu $T2, $T0, $T2\nadd $T1, $T1, $T2"   # T2: the bit which rounds
seq("NCLIPI", """
	.if $N == 0
	mv   $T0, $AL""" + SAT64 + """
	.elseif $N < 32
	""" + LOW + """
	srai $T1, $AH, $N""" + SAT64.replace("$HI", "$T1").replace("${L}s", "${L}t") + """
	.else
	srai $D, $AH, $N - 32
	.endif""", HI="$AH")
seq("NCLIPRI", """
	.if $N == 0
	mv   $T0, $AL""" + SAT64 + """
	.elseif $N < 32
	""" + LOW + """
	srli $T2, $AL, $N - 1
	andi $T2, $T2, 1
	srai $T1, $AH, $N
	""" + ROUND + SAT64.replace("$HI", "$T1").replace("${L}s", "${L}t") + """
	.elseif $N == 32
	srli $T2, $AL, 31
	mv   $T0, $AH
	srai $T1, $AH, 31
	""" + ROUND + SAT64.replace("$HI", "$T1").replace("${L}s", "${L}u") + """
	.else
	SRARI $D, $AH, $N - 32
	.endif""", HI="$AH")
seq("NCLIPIU", """
	.if $N == 0
	""" + USAT64.replace("$HI", "$AH").replace("$LO", "$AL") + """
	.elseif $N < 32
	""" + LOW + """
	srli $T1, $AH, $N
	""" + USAT64.replace("$HI", "$T1").replace("$LO", "$T0") + """
	.else
	srli $D, $AH, $N - 32
	.endif""")
seq("NCLIPRIU", """
	.if $N == 0
	""" + USAT64.replace("$HI", "$AH").replace("$LO", "$AL") + """
	.elseif $N < 32
	""" + LOW + """
	srli $T2, $AL, $N - 1
	andi $T2, $T2, 1
	srli $T1, $AH, $N
	""" + ROUND + "\n" + USAT64.replace("$HI", "$T1").replace("$LO", "$T0") + """
	.elseif $N == 32
	srli $T2, $AL, 31
	add  $T0, $AH, $T2
	sltu $T1, $T0, $T2
	csrs 0x009, $T1
	neg  $T1, $T1
	or   $D, $T0, $T1
	.else
	li   $T3, 32 - $N
	SSHLR $D, $AH, $T3
	.endif""")
# By a register: below 32 the low word comes from both, from 32 up from the high one.
LOWV = "srl $T0, $AL, $B\nslli $T1, $AH, 1\nnot $T2, $B\nsll $T1, $T1, $T2\nor $T0, $T0, $T1"
BIG = "andi $T3, $B, 32\nbnez $T3, ${L}b"
seq("NCLIP", BIG + "\n" + LOWV + """
	sra  $T1, $AH, $B
	srai $T2, $T0, 31
	beq  $T1, $T2, ${L}e
	srai $T0, $T1, 31
	lui  $T2, 0x80000
	xnor $T0, $T0, $T2
	csrsi 0x009, 1
	j    ${L}e
${L}b:
	sra  $T0, $AH, $B
${L}e:
	mv   $D, $T0""")
seq("NCLIPU", BIG + "\n" + LOWV + """
	srl  $T1, $AH, $B
	snez $T1, $T1
	csrs 0x009, $T1
	neg  $T1, $T1
	or   $T0, $T0, $T1
	j    ${L}e
${L}b:
	srl  $T0, $AH, $B
${L}e:
	mv   $D, $T0""")
# Rounded: T2 gets, in its bit 0, the last bit shifted out, none for an amount of 0.
RNDV = BIG + "\n" + LOWV + """
	$SH  $T1, $AH, $B
	slli $T2, $AL, 1
	srl  $T2, $T2, $B
	j    ${L}r
${L}b:
	slli $T2, $AH, 1
	srli $T3, $AL, 31
	or   $T2, $T2, $T3
	srl  $T2, $T2, $B
	$SH  $T0, $AH, $B
	$TOP
${L}r:
	andi $T2, $T2, 1
	""" + ROUND
seq("NCLIPR", RNDV + SAT64, SH="sra", TOP="srai $T1, $AH, 31", HI="$T1")
seq("NCLIPRU", RNDV + "\n" + USAT64, SH="srl", TOP="li $T1, 0", HI="$T1", LO="$T0")

# ---- Multiplies. The pu has those which neither accumulate nor write a pair. The
# others are one of those, or two, and an add; the ones of whole words are mul and
# mulh of M.

for sfx, mh in (("", "mulh"), ("SU", "mulhsu"), ("U", "mulhu")):
	kw = dict(S=sfx, MH=mh)
	seq(f"PMHACC{sfx}.H", "PMULH${S}_H $T0, $A, $B\nPADD_H $D, $D, $T0", **kw)
	seq(f"PMHRACC{sfx}.H", "PMULHR${S}_H $T0, $A, $B\nPADD_H $D, $D, $T0", **kw)
	seq("MHACC" + sfx, "$MH $T0, $A, $B\nadd $D, $D, $T0", **kw)
	seq("MHRACC" + sfx, "MULHR${S} $T0, $A, $B\nadd $D, $D, $T0", **kw)
	seq(f"PM4ADDA{sfx}.B", "PM4ADD${S}_B $T0, $A, $B\nadd $D, $D, $T0", **kw)
	for xy in ("00", "01", "11"):
		if f"MACC{sfx}.H{xy}" in INS:
			seq(f"MACC{sfx}.H{xy}", "MUL${S}_H${XY} $T0, $A, $B\nadd $D, $D, $T0", XY=xy, **kw)
	if sfx != "U":
		for k in "01":
			seq(f"MHACC{sfx}.H{k}", "MULH${S}_H${K} $T0, $A, $B\nadd $D, $D, $T0", K=k, **kw)
			seq(f"PMHACC{sfx}.H.B{k}", "PMULH${S}_H_B${K} $T0, $A, $B\nPADD_H $D, $D, $T0", K=k, **kw)
	# Widened: the products of the low and of the high halfwords are a word each; those
	# of the even and of the odd bytes are put back in order as for pwadd.b.
	seq(f"PWMUL{sfx}.H", "MUL${S}_H00 $T0, $A, $B\nMUL${S}_H11 $DH, $A, $B\nmv $DL, $T0", **kw)
	seq(f"PWMACC{sfx}.H", "MUL${S}_H00 $T0, $A, $B\nMUL${S}_H11 $T1, $A, $B\nadd $DL, $DL, $T0\nadd $DH, $DH, $T1", **kw)
	seq(f"PWMUL{sfx}.B", "PMUL${S}_H_B00 $T0, $A, $B\nPMUL${S}_H_B11 $T1, $A, $B\n" + REPAIR, **kw)
	seq("WMUL" + sfx, "$MH $T0, $A, $B\nmul $DL, $A, $B\nmv $DH, $T0", **kw)
	seq("WMACC" + sfx, "mul $T0, $A, $B\n$MH $T1, $A, $B\n" + ADD64, **kw)

# Q15 into an accumulator: the product shifted right by 15, rounded or not.
for r, sh in (("", "srai"), ("R", "SRARI")):
	for xy in ("00", "01", "11"):
		seq(f"MQ{r}ACC.H{xy}", "MUL_H${XY} $T0, $A, $B\n$SH $T0, $T0, 15\nadd $D, $D, $T0", XY=xy, SH=sh)
	seq(f"PMQ{r}2ADDA.H", "PMQ${R}2ADD_H $T0, $A, $B\nadd $D, $D, $T0", R=r)
	seq(f"PMQ{r}WACC.H", """
		MUL_H00 $T0, $A, $B
		$SH $T0, $T0, 15
		MUL_H11 $T1, $A, $B
		$SH $T1, $T1, 15
		add $DL, $DL, $T0
		add $DH, $DH, $T1""", SH=sh)
# Q31 into a 64 bits accumulator: the 64 bits product shifted right by 31.
Q64 = "srli $T0, $T0, 31\nslli $T2, $T1, 1\nor $T0, $T0, $T2\nsrai $T1, $T1, 31\n" + ADD64
seq("MQWACC", "mul $T0, $A, $B\nmulh $T1, $A, $B\n" + Q64)
seq("MQRWACC", "mul $T0, $A, $B\nmulh $T1, $A, $B\nlui $T2, 0x40000\nadd $T0, $T0, $T2\nsltu $T2, $T0, $T2\n"
	"add $T1, $T1, $T2\n" + Q64)

# Sums of two products of halfwords: into an accumulator, the instruction and an add;
# widened, the two products as words, the high word of their sum being the sign, or
# the carry, of half of it (cf. wadd).
for n, sfx, cross, op in (("PM2ADD.H", "", 0, "add"), ("PM2ADDSU.H", "SU", 0, "add"), ("PM2ADDU.H", "U", 0, "add"),
	("PM2ADD.HX", "", 1, "add"), ("PM2SUB.H", "", 0, "sub"), ("PM2SUB.HX", "", 1, "sub")):
	acc = lambda s: s.replace("ADD", "ADDA").replace("SUB", "SUBA")
	seq(acc(n), "$I $T0, $A, $B\nadd $D, $D, $T0", I=mn(n))
	P = "MUL_H01 $T0, $A, $B\nMUL_H01 $T1, $B, $A" if cross else "MUL${S}_H00 $T0, $A, $B\nMUL${S}_H11 $T1, $A, $B"
	avg, sh = ("ASUB", "srai") if op == "sub" else ("AADDU", "srli") if sfx == "U" else ("AADD", "srai")
	w = n.replace("PM2", "PM2W")
	kw = dict(S=sfx, OP=op, AVG=avg, SH=sh)
	seq(w, P + "\n$AVG $T2, $T0, $T1\n$OP $DL, $T0, $T1\n$SH $DH, $T2, 31", **kw)
	seq(acc(w), P + "\n$AVG $T2, $T0, $T1\n$OP $T0, $T0, $T1\n$SH $T1, $T2, 31\n" + ADD64, **kw)


def out(path):
	o = []
	o.append(f"""/* SPDX-License-Identifier: GPL-2.0-only */
/* Generated by tools/pext/gen_pmacros.py from riscv-p-spec v0.6; do not edit.
 *
 * RV32 P for a pu with PURV32P, for assembly sources that the C preprocessor reads.
 * - The {len(IMPL)} instructions that the pu has: a macro which is their encoding.
 * - The {len(ALL) - len(IMPL)} that it leaves out: a macro which is a sequence of the former and of RV32IM,
 *   Zba and Zbb instructions (-march=rv32im_zba_zbb_zicsr) with the same result and
 *   the same effect on vxsat.
 * A macro is named as its instruction, upper case, dots as underscores, and takes its
 * operands in the order of the spec; a register pair is given as two registers, low
 * then high, which need not be an even and odd one: PADD_DH a0, a1, a2, a3, a4, a5.
 *
 * - The sequences use PT0 to PT3 as scratch; none may be an operand.
 * - A destination may be a source, as for the instruction. Two pairs are either the
 *   same registers, low for low and high for high, or share none; a single register
 *   may be either register of a pair. The pair made of x0 and x0 reads as zero and is
 *   not written.
 * - A sequence is not atomic: an interrupt can see it half done.
 */
#ifndef PT0
#define PT0 t3
#endif
#ifndef PT1
#define PT1 t4
#endif
#ifndef PT2
#define PT2 t5
#endif
#ifndef PT3
#define PT3 t6
#endif
""")
	o.append("/* ---- The instructions of PURV32P. ---- */\n")
	for i in ALL:
		if i.name in IMPL:
			ps = ", ".join(params(i))
			o.append(f".macro {mn(i.name)} {ps}")
			o.extend("\t" + l for l in wrapper(i))
			o.append(".endm")
	o.append("\n/* ---- The instructions which it leaves out. ---- */\n")
	for i in ALL:
		if i.name in SEQ:
			ps = ", ".join(params(i))
			o.append(f".macro {mn(i.name)} {ps}")
			o.extend(("" if l.endswith(":") else "\t") + l for l in SEQ[i.name])
			o.append(".endm")
	open(path, "w").write("\n".join(o) + "\n")


def main():
	p = argparse.ArgumentParser(description="generate pmacros.h")
	p.add_argument("out", metavar="pmacros.h")
	args = p.parse_args()
	out(args.out)
	missing = [i.name for i in ALL if i.name not in IMPL and i.name not in SEQ]
	sys.stderr.write(f"{len(IMPL)} encodings, {len(SEQ)} sequences ({NHALVES} of them the same operation "
		f"on each register), {len(missing)} without one\n")
	if missing:
		sys.stderr.write(" ".join(missing) + "\n")


if __name__ == "__main__":
	main()
