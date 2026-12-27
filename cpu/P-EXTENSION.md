# "P" packed-SIMD on the ftpu: analysis and partial implementation

Status: partial by decision, not a conformant implementation. `PURV32P` implements the
160 of the 446 RV32 instructions of
[riscv-p-spec](https://github.com/riscv/riscv-p-spec) v0.6 which read at most two
registers and write one, which is all that an instruction of this pu can be. The 286
others do not trap: their behavior is undefined, within stated bounds (4.2). Each of
them has a sequence of the 160 and of base instructions which stands for it, as an
assembler macro tested against the pseudocode of the spec (4.4). It is validated in
`rv32-sim` only. Everything below which is measured says so.

## 1. Which P

"P Extension for Packed-SIMD Instructions, Version 0.2" is the title of the placeholder
chapter of the ISA manual; it has no instructions and says a task group is defining the
new P. That work is riscv-p-spec, whose drafts were numbered 0.19, 0.20 and 0.21 in
March 2026 and which was renumbered 0.6 on 2026-09-29 when it reached the "Developed"
state. 0.21 added 19 entries to 0.20, 9 of which apply to RV32: `pack`, which took
the place of `ppaire.h` there, and the unsigned saturating shifts `sshl`, `sshlr`,
`psshl.hs`, `psshlr.hs` with their four double-wide forms; the others are RV64 only
(`psshl.ws`, `psshlr.ws`, `shl`, `shlr`, and the six narrowing clips of two registers
`pnclipp`, `pnclipup`). 0.6 is 0.21 with corrections, no instruction added or
removed. The numbers here are for the tag `v0.6`. The spec still says that an
implementation of this version will likely not conform to the ratified standard, which
is why the tests are generated from a table of it (`tools/pext`).

The old Andes proposal (0.9.x) had `bpick rd, rs1, rs2, rc`, four register fields. The
new P has none: every encoding has at most `rd`, `rs1`, `rs2`. That is the sense in
which it has no 4-operand instruction, and it is true. It does not mean that every
instruction touches at most three registers: on RV32, 235 of the 446 name a register
pair. On RV64 none does, and all 312 instructions are plain rd, rs1, rs2.

## 2. What RV32 P asks of a pipeline

446 instructions apply to RV32 (153 shared with RV64, 293 RV32 only). 94 set `vxsat`,
79 read their destination, 126 need a multiplier, and 235 name even-odd register pairs
through 4 bits fields (`rd_p`, `rs1_p`, `rs2_p`), which is how RV32 holds the 64 bits
operands that RV64 holds in one register. Counting registers rather than fields
(`python3 tools/pext/pspec.py`):

| Written | Read | Operand fields | Count | Multiply | In `PURV32P` | Examples |
|---|---|---|---:|---:|---:|---|
| 1 | 0 to 2 | single registers | 160 | 50 | 160 | `padd.h` `psati.h` `pli.b` `pm2add.h` |
| 1 | 3, one is rd | single registers | 51 | 45 | 0 | `mvm` `merge` `slx` `pmhacc.h` |
| 1 | 2 or 3 | `rs1_p` | 46 | 0 | 0 | `nsrli` `pnclip.bs` `predsum.dbs` |
| 2 | 0 to 2 | `rd_p` | 44 | 15 | 0 | `wadd` `wmul` `wzip8p` `pli.db` |
| 2 | 2 or 3 | `rd_p rs1_p` | 42 | 0 | 0 | `pslli.dh` `padd.dbs` |
| 2 | 4 | `rd_p rs1_p rs2_p` | 75 | 0 | 0 | `padd.dw` `pmin.db` `addd` `subd` |
| 2 | 4, two are rd | `rd_p` | 28 | 16 | 0 | `wmacc` `pwadda.h` |

So: 160 instructions fit the three operand patterns that the ftpu already has, 51 need
the value of rd as well, and 235 write two registers or read up to four. The pair made
of x0 and x1 is special: as a source it reads null, x1 included, and as a destination
nothing is written.

P also depends on Zmmul, Zba and Zbb, defines no load or store, and recommends, without
requiring it, that misaligned accesses be efficient.

## 3. What the ftpu offers

From `pu.sv` and the `*.pu.sv` it includes:

- **Operand patterns.** `iF_is3OprndD12`, `iF_is2OprndD1`, `iF_is2Oprnd12`,
  `iF_is1OprndD`: at most rd, rs1, rs2. The destination counts as an operand: an
  instruction stalls at ID until its rd has no writer in flight (`iD_needsRd`), which
  is the single-writer invariant of the scoreboard. Nothing has a fourth operand (the
  Zfinx decode leaves FMA unimplemented).
- **Register file.** `gprDat` has two registered read ports, re-read every cycle from
  `_iF_rs1Id`/`_iF_rs2Id` (the ids that ID holds next), one write port driven by the
  WriteBack arbiter, and one lock bit per register, set as an instruction enters ID
  and cleared by its write.
- **Forwarding.** Two sources per operand, the EX result (or the arbiter itself under
  `PUFWDALL`) and the previous write, then the register file. The comparators exist
  for rd as well, for its ready test; its value is not read.
- **Late results.** Loads, mul, div, clmul, zbb and the fpu leave EX with their rd
  locked, compute in a unit of their own behind a `stb`/`rdy` handshake taking
  `{type, rdId, rs1, rs2}`, and retire through the arbiter when the pipeline yields the
  slot. `zbb.sv` says why even single-cycle logic is put there: in EX it lands on the
  scoreboard and forwarding cone (OrangeCrab, about 49 to 33 MHz).
- **Flags.** `fflags` accumulates as an fpu result retires, and an access to it waits
  at ID until the fpu is empty.
- **Traps.** An asynchronous trap flushes the instruction at ID and restarts it later;
  it is held while a completed late result waits to retire (`rW_multicyclePending`).
- **Decode.** Predecode at IF. OP-32 and OP-IMM-32 are unused and trap illegal. Inside
  OP and OP-IMM the decode is permissive: an encoding that no enabled extension claims
  runs as a base ALU operation rather than trapping.

The pattern for adding an extension is therefore well worn: a predicate at IF, a strobe
latched at ID, a unit, a leg of the arbiter. What P asks beyond it is a third value, a
sticky flag, and instructions that are more than one write. The first and the last are
declined (4.2).

## 4. The implementation (`PURV32P`)

### 4.1 The `psimd` unit

`psimd.sv` is built as `clmul.sv` is: it accepts an instruction every cycle while those
before it are in flight, and its results queue for WriteBack in a fifo, of 4 here. What
it adds is a saturation bit with the result, which `sys.pu.sv` ORs into a new `vxsat`
csr (0x009) as the result retires, an access to `vxsat` waiting at ID until the unit is
empty, exactly as `fflags` does. Like `fflags`, `vxsat` is a csr of the hart, which
underLineOS switches with each thread. As zbb's, the operation is decoded at ID, here by
`psimd_dec`, a module of `psimd.sv`, into a control word of 88 bits which the unit
captures with its operands, rs1 and rs2: its controls are registers, and none of the
decode is on its register-to-register paths (4.3). It covers 160 instructions. 110 do
not multiply: 35 on bytes, 51 on halfwords, 20 on the word (`sadd`, `aadd`, `mseq`,
`ssha`, `sslai`, `srari`, `sati`, ...), and `rev`, `abs`, `cls`, `pack`. 50 multiply.

The add/subtract and the shift families are each computed once for every width of
element. One adder serves the first: it holds a byte of each operand every 9 bits, the
9th being a separator which, at the boundary of two elements, takes the carry out of the
byte below and gives the element above its carry in, the one of a subtract, and which
inside an element lets the carry through; the top bit of the exact sum of each element
follows from its carry out. A second adder of the same layout negates, after the first,
the elements of an absolute difference (4.3 says why not beside it). One shifter of the
word serves the second: in each element, the bits which come from another element are
among its n lowest for a shift left, and among its n highest for a shift right, where
the fill replaces them, and its n highest are also the bits which a shift left takes out
of it; a third adder of the same layout adds the rounding bit of each element. The
clips, the reductions and the unary operations keep a copy for each width.

The multiplies have four 17 by 17 bits signed multipliers of their own in the unit,
four MULT18X18D on the ECP5, which is as many as `PUIMULDSP` uses for its 32 by 32, but
with their products apart and not summed. Each takes its operands from where the
instruction says: halfwords or bytes of rs1 and rs2, extended as signed or unsigned.
They are the four partial products of a word by a word (`mulhr`, `mulq`), two for a
word by a halfword (`mulh.h0`), one for each halfword of a packed multiply (`pmulh.h`,
`pmul.h.b00`, `pm2add.h`), and the four products of bytes of `pm4add.b`. The products
are registered, and the rounding, the sums and the saturation are computed from those
on the next clockedge: a multiply takes one cycle more than the rest of the unit, in a
second stage. The instruction accepted right after a multiply would push its result on
the same clockedge as it, hence none is: the unit accepts nothing in the cycle which
follows a multiply.

OP-32 and OP-IMM-32, which the pu left unused, are decoded by their major opcode
alone: every encoding of theirs is issued to the unit, and one which is not among the
160 is undefined (4.2) instead of trapping, which is what the pu already does inside OP
and OP-IMM. No logic is spent on telling them apart. The four P instructions of OP and
OP-IMM are matched in full, as `rev8` and `orc.b` are, because their neighbours are
instructions: `rev` is next to `rev8`, `abs` and `cls` are among the unary encodings
that the Zbb decode claims, and `pack` with rs2 x0 is `zext.h`; for those the P decode
takes precedence over Zbb. A P instruction is issued to the unit even when rd is x0, as
a load is, so that it still sets `vxsat`.

The pipeline is otherwise as it was: the register file, the scoreboard, the
forwarding, the trap logic and `instret` are untouched. What is added to it is a
predicate at IF with its operand-pattern, legality and late-result terms, a strobe at
ID, a stall term for the unit and one for `vxsat`, and a leg of the arbiter.

### 4.2 What is left out, and why

Two decisions keep P within what an instruction of this pu already is. Both
mechanisms that they decline were prototyped, validated with the tests of 4.3, and
removed.

**Instructions reading their destination** (51): `mvm`, `mvmn`, `merge`, `slx`, `srx`,
`pabdsumau.b`, and the 45 multiply-accumulates (`pmhacc.h`, `macc.h00`, `mqacc.h00`,
`pm2adda.h`, `pm4adda.b` and their variants). A pu instruction reads two registers.
What the third read would buy is one instruction each: in all 51 the accumulation is
a modular add and none sets `vxsat`, so each is its form which does not accumulate,
into a temporary, followed by `add` or `padd.h`; the masked moves are three base logic
instructions, `slx` and `srx` five (4.4). The prototype was a
third registered read of the register file, of rd, behind the bypass of rs1 and rs2.

**Double-wide instructions** (235), whose operands are even-odd register pairs. A pu
instruction writes one register.

- 118 are two independent halves: the same single-wide operation on the even
  registers, then on the odd ones. For 101 that operation is a P instruction which
  stays; for 17 it is a base or Zbb instruction, or `pack`. Nothing is lost in
  capability, and nothing in speed on this pu: the prototype took 6 cycles for a
  double-wide instruction, and two single-wide ones take 3 each. The cost is one more
  instruction of code.
- 117 are not: the widening adds, shifts and multiplies (`wadd`, `wmul`, `wmacc`),
  the narrowing shifts and clips, the reductions over a pair, `addd` and `subd`.
  They were not prototyped.

The prototype issued a double-wide instruction twice from ID, for its even registers
and then, the stage being held, for its odd ones, each issue being an ordinary
single-destination instruction to the scoreboard, the forwarding, the unit and the
arbiter. It had to hold asynchronous traps between the two issues (the first has
written, so the instruction can no longer be restarted), keep a copy of a second
source which is a single register (the first issue may overwrite it), null the odd id
of the pair made of x0 and x1, clear the sticky ready bits of ID between the issues,
and count the instruction once in `instret`.

**None of it traps.** As OP-32 and OP-IMM-32 are decoded by their major opcode alone,
these 286 instructions, the instructions which are RV64 only and the encodings which
the spec leaves unused all run in the unit. Their behavior
is undefined, within these bounds:

- no trap is taken;
- the register that insn[11:7] names gets an unspecified value, which depends on
  nothing but the instruction and the general registers;
- `vxsat` may get set;
- nothing else changes, and the instruction takes the time of an instruction of the
  unit.

A later pu may give any of them its meaning. The price is that software built for the
whole of P fails silently instead of trapping, and that what is left out cannot be
emulated from a trap handler. The spec defines no subset without it, so the toolchain
has to be kept from emitting it.

What each mechanism cost, in the pu of 4.3 before it had the multiplies, and when its
decoder still matched each of the instructions exactly, which was 195 LUT4 more than
without, as measured on the prototypes before their removal, by the flow of 4.3 in
earlier runs, which give the pu without P 63 to 66 MHz where those of 4.3 give 60 to 65,
the median being 62.8 (the last step includes what the unit computed only for the
halves; for Fmax see the caution of 4.3):

| `PURV32P` with | LUT4 | FF | Register-file RAM cells | Fmax |
|---|---:|---:|---:|---:|
| third read and double-wide (234 instructions) | 11154 | 2427 | 112 | 52 to 53 MHz |
| double-wide only (228) | 10778 | 2363 | 96 | 57 to 58 MHz |
| neither (110, no multiply) | 9749 | 2328 | 96 | 55 to 59 MHz |
| no P | 6429 | 2230 | 96 | 63 to 66 MHz |

### 4.3 What was measured

*Function.* `tools/pext/gen_ptest.py` emits blocks of random instructions on a pool of
17 registers (x1, x8 to x23), biased toward operand aliasing, x0 and saturating values,
with operands found to saturate given to the instructions which can, as those of a
multiply are too few to be met by chance, interleaved with `vxsat` reads and with base,
M and Zbb instructions, among them the neighbours of `rev`, `abs`, `cls` and `pack` in
OP and OP-IMM (`xor`, the shifts, `min`, `clz`, `ctz`, `cpop`, `sext.b`, `sext.h`,
`rev8`, `orc.b`, `rori`); every block is checked against `pmodel.py`, an independent
model written from the pseudocode of the spec. Programs of 5000 blocks (about 34000
instructions, each of the 160 at least 130 times, each of the 38 which can set `vxsat`
doing so at least 12 times) pass, with and without machine timer interrupts at
pseudo-random intervals (about 20000 to 36000 taken per run), on seven builds: the
`rv32-sim` defaults; two unit instances; `SIMULATION_MONITOR`; without `PUFWDALL`, early
redirect and fill bypass but with the dcache request and response registered, with one
and two instances; `XWORDBITSZ` 64; and M plus P alone. The scoreboard monitor reports
nothing. The output of `isatests` is identical to that of the unpatched pu.

*Undefined encodings.* `gen_pcheck.py` runs 2064 encodings of OP-32 and OP-IMM-32, 16
picked from what is left out and 2048 random words, with their rd forced to one
register: none traps and none of 23 other registers changes, while an unknown major
opcode still traps. That memory and the csrs other than `vxsat` are left alone is by
construction (the unit returns a value, a register id and a flag), not by test.

*Mutants.* Twenty-seven each fail. Eleven are of the pipeline and its decode: a `vxsat`
access which does not wait for the unit, `vxsat` following the last result instead of
accumulating, an instruction whose rd is x0 not issued to the unit, the Zbb decode
keeping `abs`, `cls` and `pack`, each of `rev`, `abs`, `cls` and `pack` missing from
the decode, and the match of `rev`, of `abs` and of `pack` widened until it takes a
neighbour (`rev8`, the unary operations of Zbb, `xor`). Sixteen are of the multiplies:
each of the three saturations removed, each of the two rounding constants, the
rounding of one product of `pmqr2add.h`, the signedness of an operand in four places,
the sign of a partial product, the crossed products, the subtraction, the choice of
an element, the cycle of the products skipped, and the decode taking `pabdsumu.b` for
a multiply. The three saturations first passed: the
pu was right, but no program reached the operands which saturate a multiply, and the
tests were changed to look for them.

*Speed* (`gen_pcheck.py`, cycles per instruction in a warm loop, the destination being
rewritten every time, which makes each instruction wait for the one before; one unit,
two giving the same):

| | `PUFWDALL` | without |
|---|---:|---:|
| `add` | 1 | 1 |
| `min` (zbb unit) | 3 | 3 |
| `padd.h`, `pabdsumu.b` | 2 | 3 |
| `pmulh.h`, `pm2add.h`, `pm4add.b`, `mulhr`, `mulq`, `mul.h00` | 3 | 4 |
| `mul` (imul unit) | 2 | 3 |

Before the unit accepted an instruction every cycle, one took 3, and 4 when it
multiplies, with `PUFWDALL` as without, and two units took what one takes now.

*Size and timing* (Yosys 0.71 `synth_ecp5`, then nextpnr-ecp5 0.11.1 out of context on
an LFE5U-85F speed 8; the median Fmax over 16 seeds, 4 for the pu without P, 1 for the
`zbb` unit, 15 for the pu with P (below); the `psimd` unit with its decode, the fields
of the instruction registered as ID holds them, 22 of its flip-flops; estimates, not
sign-off):

| | LUT4 | FF | Fmax |
|---|---:|---:|---:|
| `zbb` unit | 563 | 75 | 83.1 MHz |
| `psimd` unit | 3103 | 348 | 65.0 MHz |
| `pu`, OrangeCrab defines (M, predictors), 256-set caches | 6429 | 2230 | 62.8 MHz |
| the same with `PURV32P` | 9356 | 2554 | 60.3 MHz |

Before the unit accepted an instruction every cycle, over the same 16 seeds, it was 3074
LUT4 and 313 flip-flops at 66.1 MHz, and the pu with P 9022 LUT4 and 2528 flip-flops at
60.0 MHz; before the decode moved to ID, the unit, which decoded the captured fields
itself, 3474 LUT4 and 229 flip-flops at 58.3 MHz, and the pu with P 8732 and 2465 at
55.5; before the add/subtract and the shift families were shared by the widths (4.1),
5823 LUT4 at 60.3 MHz and 10955 at 56.4.

`PURV32P` adds 2927 LUT4, 324 flip-flops, four MULT18X18D, which that pu had four of,
and ten TRELLIS_DPR16X4, its result fifo: 46% of its LUT4 again. Of that, in the earlier
runs (4.2), the multiplies were 1396 LUT4 and 137 flip-flops, the four products of 34
bits being most of them, and the four multipliers. By module before flattening, the unit
is 4136 LUT4 and its decode 169: 672 for the shift family and 596 for the add/subtract
family, which were 2960 and 2488 when every width had a copy of its own, 552 for the
clips, 37 for the fifo, and 2279 for the rest (the multiplies, the reductions, the pair
operations, the result selection), which was 2268 with the decode in it; its flip-flops
are 329, which were 296 before it accepted an instruction every cycle and 229 before the
decode moved, the control word which it captures being 88 bits where the fields were 22.
That count is the stable one, the flattened ones moving by hundreds of LUT4 between
equivalent netlists. With `PURV32P` the critical path is in the pipeline for every seed,
from the registers of ID which select the bypass to the scoreboard or to the pc of
fetch, about 12 ns of it routing for 5 ns of logic; with the decode in the unit, it was
in the unit for one seed of 16, and before the sharing for 10. That of the unit alone
started at the captured fields for every seed when it decoded them; it starts now at its
control word or its operands, and ends at the write of its result fifo. Without P, it is
in the data cache. Two other forms of the absolute difference, equivalent and of the
same size by module, were measured with the decode in the unit: computing b - a beside
the first adder rather than negating after it gives the unit 3939 LUT4 at 60.9 MHz, and
the pu 9641 LUT4 at 52.1 MHz; splitting the negation in two halfwords, which no
instruction on the word needs, gives the unit 3474 LUT4 at 53.8 MHz, and the pu 9394
LUT4. These are single netlists each, whose differences are within the caution below.

On the OrangeCrab top itself, which leaves P out, built with `PURV32P` defined in a copy
of it and placed with its constraints, the sharing took the top from 15428 to 13116
LUT4, and the median Fmax of its core clock over 16 seeds from 46.6 to 50.3 MHz: 15
seeds of 16 met the 48 MHz at which the board runs it, rather than 4. In neither is the
critical path in the unit: before the sharing, it went from the registers of ID to the
addresses of the branch predictor and of the instruction cache; after it, to the
scoreboard, the register file, ID and the requests of the data cache. These are single
netlists again, and out of context the pu went the other way. The decode at ID then took
the top to 13349 LUT4 and 57.8 MHz, every seed meeting 48 MHz and every seed above the
best before it, the critical path being in the caches, the fetch, the clock enables of
the SRAM of the SoC or the scoreboard, never in the unit. Accepting an instruction every
cycle then took it to 13258 LUT4 and 60.3 MHz over the 15 seeds which nextpnr's router1
routed; it did not route the 16th, which router2 routes in seconds, nor one seed of the
pu out of context, which router2 routes too: the only placements in these notes which
were not routed. The critical path is then in the caches, but for 3 seeds of 15, from
the first stage of the unit to the write of its result fifo.

A caution on Fmax. In the earlier runs of 4.2, with the decoder which matched each of
the 110 instructions, and so made the rest trap, the same flow gave 55 to 59 MHz over
eight seeds; with the decode by major opcode it gave 50 to 54, on a path which the
decode is not on, its logic delay the same and its routing longer. Mapped with
`-nowidelut` instead, the two were alike: 52 to 54 and 49 to 53 over three seeds. And
with the multiplies added it gave 54 to 57 over four seeds, more than without them, and
54.8 to 58.6 over the 16 of the runs of 4.3, before the sharing. So in this flow a
change which is not on the critical path can move the estimate by 5 MHz, which is more
than its seeds do, and no Fmax in these notes is known better than that.

### 4.4 Sequences for what is left out

`tools/pext/pmacros.h` has an assembler macro for each of the 446 instructions. For the
160 it is the encoding, for an assembler which does not know P. For the 286 left out it
is a sequence of the former and of RV32IM, Zba and Zbb instructions, with the same
result and the same effect on `vxsat`. A register pair is given as two registers, which
need not be an even and odd one. A sequence uses up to four scratch registers (t3 to
t6 unless told otherwise), works when a destination is also a source, as the
instruction does, and is not atomic: an interrupt can find it half done.

*Reference.* The 286 have no model written by hand. `pseudo.py` runs the pseudocode of
the spec as it is written, each block translated to Python. Five things which the
notation leaves to its reader are decided there, and listed in it: a bit vector in a
plain comparison is signed, on which only `psslai.dh` and `psslai.dw` depend; a
rounding bit added to a wider vector is extended with zeros; the zero which stands for
pair 0 is 64 bits; `sign_extend(32, 1 << n)` in `psati.dw` is the -(2^n) of its
comment; and "t overflows signed16", the one condition in English, is the shift having
lost the sign. Run on the 160, the pseudocode agrees with `pmodel.py` on every one,
3000 cases each (`check_pseudo.py`), which is also the check of that model against
something other than a reading of the spec.

*Test.* `gen_ptest.py --left-out` emits blocks of macros with random operands, among
them pairs, x0, destinations which are sources, shift amounts around 0, 16, 32 and 63,
and sources found to saturate, and checks every register of the pool and `vxsat`
against the pseudocode. Sixteen programs of 6000 blocks pass, each macro run at least
1000 times over them, every value of every immediate used, and each of the 56 which
can set `vxsat` doing so at least 13 times in a program; four of them, two under
interrupts (about 28000 to 49000 taken per run), on six builds: those of 4.3 less M
plus P alone, as the sequences need Zbb. Fourteen macros broken on purpose each fail:
a wrong borrow, `vxsat` not set, a sign, a rounding bit, a shift amount, a constant,
halves in the wrong order, and orders of writes which only matter when a destination
is a source.

*Cost* (`pmacros_size.py` for the instructions of each sequence, both sides of a branch
counted, the median being that of the largest size of each macro; `gen_pcheck.py` for
the cycles, in a warm loop with one unit, as `rv32-sim` builds it, with `PUFWDALL`):

| Left out | Count | Instructions | Cycles, for example |
|---|---:|---|---|
| Double-wide, the same operation on each register | 118 | 2; 3 when the second source is a single register | `padd.dh` 2, `psll.dhs` 3 |
| Sums over a pair; `addd`, `subd` | 6 | 2 to 5 | |
| `mvm`, `mvmn`, `merge`, `slx`, `srx`, `pabdsumau.b` | 6 | 2 to 5 | |
| Widening add, subtract, shift, zip, of a word | 14 | 2 to 10, median 4 | `wadd` 5 |
| The same, of elements | 24 | 4 to 10, median 8 | `pwadd.b` 11 |
| Narrowing shifts, of elements | 12 | 3 to 7, median 5 | `pnsrli.b` 7 |
| Narrowing shifts, of a pair to a word | 6 | 1 to 21, median 11 | |
| Narrowing clips, of elements | 16 | 5 to 12, median 8 | `pnclipi.h` 6 |
| Narrowing clips, of a pair to a word | 8 | 1 to 28, median 16 | `nclipi` by 8: 11 |
| Multiplies of a word, or of halfwords of it | 32 | 2 to 14, median 2 | `wmul` 4, `mqacc.h00` 5 |
| Multiplies of elements | 44 | 2 to 9, median 3 | `pm2adda.h` 4, `pmhacc.h` 4, `pm2wadd.h` 9, `pwmul.b` 7 |

Before the unit accepted an instruction every cycle, the sequences made of its
instructions took up to twice as long with one unit (`padd.dh` 6, `pwadd.b` 24,
`pwmul.b` 14), and about what one takes now with two (`padd.dh` 3, `pwadd.b` 13); where
an instruction follows a multiply, one unit now loses the cycle which follows it
(`pm2wadd.h` 9, which two units took in 8, as two do now). The 76 multiplies left out
are now short: an accumulation is the multiply and an add, a widened product is two
multiplies. Before the pu had the 50 multiplies they were plain RV32IM code, an element
at a time: the 77 of elements took 6 to 20 instructions, `pm2add.h` 11 cycles and
`pm4add.b` 25, which are 3 now. The long ones which remain are the shifts and clips of a
pair by an amount in a register, which are a 64 bits shift on a 32 bits pu.

## 5. What could still be added

Within the two decisions of 4.2, nothing: the 160 are every instruction of RV32 P
which reads at most two registers and writes one. What is beyond them is what those
decisions decline, the third read (51 instructions, one instruction saved each) and
the register pairs (235).

In what is there, three things:

- **The unit.** The clips, the reductions and the unary operations could be computed
  once for every width, as the add/subtract and the shift families are (4.1). The cycle
  which follows a multiply is taken back by a second instance, `PSIMDCNT` 2, for no
  multiplier and no measurable area: both capture what is accepted on every clockedge,
  hence synthesis merges their datapaths, and only the second fifo and the control of
  each remain apart. It takes a cycle off `pwmul.b` and `pm2wadd.h` (4.4), and nothing
  off the rest, nor do more instances, hence `PSIMDCNT` is 1 or 2; over 16 seeds it read
  57.2 MHz on the OrangeCrab, 3.1 below one instance, and 61.8 out of context, 1.5
  above, both within the caution of 4.3. The
  multipliers could be those of `imul`, at the price of the two units waiting on each
  other.
- **The oracle.** The model and the RTL were written by the same reader of the spec.
  That the pseudocode of the spec, run as it is written, agrees with the model on the
  160 (4.4) removes a misreading of what an instruction does; it leaves the reading of
  the notation, the encodings, and the pseudocode itself, which is not the normative
  text. The check that removes those is a run against the QEMU or Sail model;
  riscv-p-spec lists gcc, binutils and qemu forks at 0.21, and LLVM's `experimental-p`
  follows the drafts.
- **Loads.** The ftpu traps misaligned loads and stores, and the spec expects packed
  code to make them often.

Also left out: `misa` has no bit for P, `vcsr` is not provided, and the FPGA tops are
untouched, P being enabled in `rv32-sim` only.

## 6. Files

| File | |
|---|---|
| `cpu/psimd.sv` | The unit, its decode `psimd_dec` and its `oppsimd` wrapper. |
| `cpu/psimd.pu.sv` | Its instantiation, and its decode at ID. |
| `cpu/pu.sv`, `cpu/sys.pu.sv` | Decode, the strobe and its stall terms, the leg of the arbiter, `vxsat`; all under `PURV32P`. |
| `tools/pext/pmacros.h` | Generated: a macro for each of the 446 instructions (4.4). |
| `tools/pext/` | Spec table and pseudocode, reference model, the interpreter of the pseudocode, generators. |
| `rv32-sim/apps/ptest/` | `make`, then `make -C ../.. SRAM_INITFILE=apps/ptest/ptest.32.hex sim run`; `make -C ../.. clean` before running `pcheck.32.hex` or `pxtest.32.hex`, the program being built into the simulator. |
