#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
# 20261127 (c) William Fonkou Tambe

# Replace the contents of a memory initialized through $readmemh in a gowin
# design already placed and routed, as ecpbram does for an ecp5 design, such
# that changing them takes neither synthesis nor placement.
# The design is synthesized with the memory initialized from a placeholder of
# random words, which --generate writes, from a fixed seed by default, such
# that synthesis gives the same netlist every time. A bitslice of the
# placeholder, ie: a bit of its words over a range of addresses, lies whole in
# a column of a block ram, ie: a bit of the words of the INIT_RAM_* parameters
# of its cell in the json which nextpnr-himbaechel writes; --from locates each
# bitslice there, to replace it with the same bitslice of the words of --to,
# those past the end of --to being null, then writes the json to --output,
# which gowin_pack packs. Unless every bit of the placeholder is found, and
# every column of a block ram holding some is either found or null, nothing
# is written. rv32-tangnano20k/yosys/makefile runs it, for make and updsram.
#
# Usage:
# 	tools/gowinbram.py --generate placeholder.hex --width 32 --depth 8192
# 	tools/gowinbram.py --from placeholder.hex --to app.32.hex \
# 		--input design_pnr.json --output out_pnr.json

import argparse
import json
import random
import re
import sys

ROWCOUNT = 0x40 # Parameters INIT_RAM_00 to INIT_RAM_3F of a block ram.

# Count of bits below which a bitslice of random words could be found by
# chance in a column holding other contents.
MINSLICE = 64


def fail(msg):
	sys.exit(f"gowinbram.py: {msg}")


# Return the words of a file as $readmemh reads it, ie: hexadecimal words
# separated by whitespace, comments and @address, with the words of the
# addresses which the file does not give null, and the count of digits of
# its longest word.
def readhex(path):
	try:
		with open(path) as f:
			text = f.read()
	except OSError as e:
		fail(f"{path}: {e.strerror}")
	text = re.sub(r"//[^\n]*|/\*.*?\*/", " ", text, flags=re.S)
	words = []
	digits = 0
	addr = 0
	for tok in text.split():
		try:
			if tok.startswith("@"):
				addr = int(tok[1:], 16)
				continue
			v = int(tok.replace("_", ""), 16)
		except ValueError:
			fail(f"{path}: not a hexadecimal word: {tok}")
		if addr >= len(words):
			words.extend([0] * (addr + 1 - len(words)))
		words[addr] = v
		addr += 1
		digits = max(digits, len(tok.replace("_", "")))
	return words, digits


# Return the bitslices of words, ie: for each of their bits, a string of
# "0" and "1" whose character i is that bit of the word i.
def bitslices(words, width):
	return ["".join(("1" if ((w >> b) & 1) else "0") for w in words)
		for b in range(width)]


# Return the value of an integer parameter, which yosys writes in binary.
def toint(v):
	if isinstance(v, int):
		return v
	try:
		return int(v, 2)
	except (TypeError, ValueError):
		return 0


# Return the contents of a block ram as a string of "0" and "1", whose
# character i is the bit i, along with the count of bits of its rows, else
# None when the cell has no INIT_RAM_* parameter.
def cellbits(cell):
	p = cell.get("parameters", {})
	rows = [p.get(f"INIT_RAM_{r:02X}") for r in range(ROWCOUNT)]
	n = max((len(v) for v in rows if isinstance(v, str)), default=0)
	if n == 0:
		return None
	bits = "".join((v if isinstance(v, str) else "").rjust(n, "0")[::-1]
		for v in rows)
	return re.sub(r"[^1]", "0", bits), n


def main():
	p = argparse.ArgumentParser(description=("replace the contents of a "
		"memory in the json of a gowin design placed and routed"))
	p.add_argument("--generate", metavar="path/to/file",
		help="write a placeholder of random words to the file")
	p.add_argument("--width", type=int, help="bits per word of the placeholder")
	p.add_argument("--depth", type=int, help="words of the placeholder")
	p.add_argument("--seed", type=int, default=0,
		help="seed of the random words (default: 0)")
	p.add_argument("--from", dest="frm", metavar="path/to/file",
		help="placeholder with which the design was synthesized")
	p.add_argument("--to", metavar="path/to/file",
		help="words replacing those of the placeholder")
	p.add_argument("--input", metavar="path/to/file",
		help="json written by nextpnr-himbaechel")
	p.add_argument("--output", metavar="path/to/file",
		help="json to write, for gowin_pack")
	args = p.parse_args()

	if args.generate is not None:
		if args.width is None or args.depth is None:
			fail("--generate takes --width and --depth")
		if args.width <= 0 or args.depth <= 0:
			fail("--width and --depth must be positive")
		rng = random.Random(args.seed)
		digits = ((args.width + 3) // 4)
		try:
			with open(args.generate, "w") as f:
				for _ in range(args.depth):
					f.write(f"{rng.getrandbits(args.width):0{digits}x}\n")
		except OSError as e:
			fail(f"{args.generate}: {e.strerror}")
		return

	if None in (args.frm, args.to, args.input, args.output):
		fail("either --generate, else --from, --to, --input and --output")

	frm, digits = readhex(args.frm)
	width = (digits * 4)
	depth = len(frm)
	if depth == 0:
		fail(f"{args.frm}: no word")
	to, _ = readhex(args.to)
	if len(to) > depth:
		fail(f"{args.to}: {len(to)} words, more than the {depth} of the memory")
	if any((w >> width) for w in to):
		fail(f"{args.to}: words wider than the {width} bits of the memory")
	to.extend([0] * (depth - len(to)))

	frmbits = bitslices(frm, width)
	tobits = bitslices(to, width)

	# Bitslices of the placeholder, by count of bits, indexed by contents,
	# each of the column depths found getting its own bitslices.
	slices = {}
	def lookup(col):
		d = len(col)
		if d not in slices:
			idx = {}
			for b in range(width):
				for base in range(0, depth, d):
					s = frmbits[b][base:(base + d)]
					if len(s) >= MINSLICE:
						idx.setdefault(s, []).append((b, base))
			slices[d] = idx
		idx = slices[d]
		for l in sorted({min(d, depth), (depth % d)}, reverse=True):
			if l >= MINSLICE and col[:l] in idx:
				return idx[col[:l]], l
		return None, 0

	try:
		with open(args.input) as f:
			design = json.load(f)
	except OSError as e:
		fail(f"{args.input}: {e.strerror}")
	except ValueError as e:
		fail(f"{args.input}: {e}")

	covered = [bytearray(depth) for _ in range(width)]
	cellcount = 0
	for module in design.get("modules", {}).values():
		for name, cell in module.get("cells", {}).items():
			r = cellbits(cell)
			if r is None:
				continue
			bits, n = r
			total = len(bits)
			# Width of the columns: the BIT_WIDTH* parameters of the cell first.
			prm = cell.get("parameters", {})
			widths = [toint(prm[k]) for k in ("BIT_WIDTH", "BIT_WIDTH_0",
				"BIT_WIDTH_1") if k in prm]
			widths = dict.fromkeys(widths + [1, 2, 4, 8, 9, 16, 18, 32, 36])
			for w in widths:
				if (w <= 0) or (total % w):
					continue
				found = []
				for j in range(w):
					col = bits[j::w]
					m, l = lookup(col)
					if m is not None:
						if len(m) > 1:
							fail(f"{args.frm}: two equal bitslices; generate it "
								"again with another --seed")
						found.append((j, m[0][0], m[0][1], l))
					elif "1" in col:
						found.append((j, None, None, None))
				if any((b is not None) for _, b, _, _ in found):
					break
			else:
				continue
			bad = [j for j, b, _, _ in found if b is None]
			if bad:
				fail(f"{args.input}: {name}: columns {bad} of its {w} hold "
					f"contents other than those of {args.frm}")
			new = list(bits)
			for j, b, base, l in found:
				new[j:(j + (l * w)):w] = tobits[b][base:(base + l)]
				covered[b][base:(base + l)] = (b"\x01" * l)
			new = "".join(new)
			for r in range(ROWCOUNT):
				prm[f"INIT_RAM_{r:02X}"] = new[(r * n):((r + 1) * n)][::-1]
			cellcount += 1

	missing = sum((depth - sum(c)) for c in covered)
	if missing:
		fail(f"{args.input}: {missing} of the {width * depth} bits of "
			f"{args.frm} are in no block ram; was the design synthesized "
			"with it?")

	try:
		with open(args.output, "w") as f:
			json.dump(design, f)
	except OSError as e:
		fail(f"{args.output}: {e.strerror}")
	print(f"gowinbram.py: {args.to}: written into {cellcount} block rams")


if __name__ == "__main__":
	main()
