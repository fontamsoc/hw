# tools/pext

The scripts, run on the host, of the partial "P" (packed-SIMD) implementation of the ftpu,
`PURV32P`. The design notes are in [`cpu/P-EXTENSION.md`](../../cpu/P-EXTENSION.md).

| File | Purpose |
|---|---|
| `parse_spec.py` | Extracts the RV32 instruction table from `P-ext-proposal.adoc` of [riscv-p-spec](https://github.com/riscv/riscv-p-spec): name, fixed bits, operand fields, and whether the pseudocode sets `vxsat`, reads the destination, or is in a multiply section. |
| `p-rv32-v0.6.tsv` | That table for the tag `v0.6` of the spec (446 instructions). |
| `pspec.py` | Loads the table; `implemented()` is the subset that `PURV32P` covers. Run it to print the breakdown by registers read and written. |
| `p-rv32-v0.6-pseudocode.json` | The pseudocode of each of those instructions, as it is in the spec. |
| `pmodel.py` | Reference model of the implemented instructions, written from the pseudocode of the spec. |
| `pseudo.py` | Runs the pseudocode of the spec as it is written; the reference for the instructions left out. |
| `check_pseudo.py` | Checks `pseudo.py` against `pmodel.py` on the implemented instructions. |
| `gen_pmacros.py` | Generates `pmacros.h`. |
| `pmacros.h` | Assembler macros: the encoding of each implemented instruction, and for each one left out a sequence of implemented and base instructions with the same effect. |
| `pmacros_size.py` | The size of each of those sequences, by assembling it. |
| `gen_ptest.py` | Generates a self-checking program of random P instructions, interleaved with their neighbours of the base ISA and of Zbb (`rv32-sim/apps/ptest`); with `--left-out`, of the macros of the instructions left out, checked against `pseudo.py`. |
| `gen_pcheck.py` | Generates directed checks: that the encodings left out, which are undefined, neither trap nor change a register other than their rd; cycles per instruction, and per sequence for some of the macros. |

The table and the pseudocode are extracted from
[riscv-p-spec](https://github.com/riscv/riscv-p-spec), tag `v0.6`, which is licensed under
the Creative Commons Attribution 4.0 International license (CC-BY-4.0);
`parse_spec.py` regenerates both, byte for byte, from `P-ext-proposal.adoc` of that tag.

To follow a new draft of the spec:

```
python3 parse_spec.py /path/to/riscv-p-spec/P-ext-proposal.adoc p-rv32-v0.6.tsv p-rv32-v0.6-pseudocode.json
python3 pspec.py                              # what changed, by class
python3 check_pseudo.py                       # the pseudocode still runs, and agrees with pmodel.py
python3 gen_pmacros.py pmacros.h              # then pmacros_size.py for the table of the notes
make -C ../../rv32-sim/apps/ptest clean all   # then run it under rv32-sim
```

The pu decodes OP-32 and OP-IMM-32 by their major opcode alone, and `cpu/psimd.sv`
decodes the operation by hand: an instruction whose encoding moved needs `psimd.sv`
edited, one whose semantics changed needs `pmodel.py` as well. The table drives the
tests, which say whether the edit is right; it does not drive the decode.

An instruction left out whose semantics changed needs its sequence in `gen_pmacros.py`
looked at; `gen_ptest.py --left-out` says whether it still stands for it. Where the
pseudocode of a new draft is written in a way that `pseudo.py` does not know, it stops
on it and does not guess.
