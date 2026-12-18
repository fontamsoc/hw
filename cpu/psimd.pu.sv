// SPDX-License-Identifier: GPL-2.0-only
// 20261216 (c) William Fonkou Tambe

wire opPsimd_stb = (iD_opPsimd_stb && iD_insn_valid);

// The operation, decoded here at iD, as zbb's, by psimd_dec, into the control
// word which the unit computes from, cf. PSIMDCTLBITSZ in psimd.sv; it feeds
// only the capture registers of the unit. It is decoded from the major opcode,
// 0: OP-32, 1: OP-IMM-32, 2: OP, 3: OP-IMM, then insn[31:12], ie: funct7,
// funct3 and the rs2 and rs1 fields, as pli and plui hold immediate bits in both.
localparam OPPSIMDCTLBITSZ = 88;
wire [OPPSIMDCTLBITSZ -1 : 0] opPsimd_ctl;
psimd_dec opPsimdDec (
	 .fld_i ({!iD_insn[3], !iD_insn[5], iD_insn[31:25], iD_func3, iD_insn[24:20], iD_insn[19:15]})
	,.ctl_o (opPsimd_ctl)
);

// args = {ctl, rdId, rs1, rs2}.
wire [(((WORDBITSZ*2)+CLOG2GPRCNT)+OPPSIMDCTLBITSZ) -1 : 0] opPsimd_args =
	{opPsimd_ctl, iD_rdId, iD_rs1, iD_rs2};

wire opPsimd_rdy;
assign iD_opPsimd_bsy = !opPsimd_rdy;

wire [WORDBITSZ -1 : 0]   opPsimd_rslt;
wire [CLOG2GPRCNT -1 : 0] opPsimd_rIdx;
wire                      opPsimd_sat;
wire                      opPsimd_done;

// Restrict PSIMDCNT to 1 or 2: a second instance only takes back the cycle after a multiply.
localparam OPPSIMDCNT = ((PSIMDCNT != 2) ? 1 : PSIMDCNT);

oppsimd #(
	 .WORDBITSZ (WORDBITSZ)
	,.GPRCNT    (GPRCNT)
	,.INSTCNT   (OPPSIMDCNT)
) opPsimd (

	 .rst_i (rst_i)

	,.clk_i (clk_i)

	,.stb_i  (opPsimd_stb)
	,.args_i (opPsimd_args)
	,.rdy_o  (opPsimd_rdy)
	,.busy_o (opPsimd_busy)

	,.ostb_i  (rW_opPsimd_done)
	,.rslt_o  (opPsimd_rslt)
	,.gprid_o (opPsimd_rIdx)
	,.sat_o   (opPsimd_sat)
	,.ordy_o  (opPsimd_done)
);
