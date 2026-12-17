// SPDX-License-Identifier: GPL-2.0-only
// 20261216 (c) William Fonkou Tambe

// RISC-V "P" packed-SIMD extension, partial (cf. cpu/P-EXTENSION.md), as a
// multi-cycle unit modeled on the zbb/clmul units: stb latches the operands,
// the next clockedge registers the result computed from them, and rdy_o rises
// with it, so that the only pipeline coupling is the stb/rdy + ostb/ordy
// handshake and the whole P datapath is a register-to-register path of its
// own, off the scoreboard/forwarding cone.
//
// What differs from zbb: a saturation flag which accumulates in the vxsat csr
// when the result retires, and the decode of the operation, which is done here
// from the captured instruction fields rather than at iD: nothing but this
// unit consumes it. The operands are rs1 and rs2, as for zbb.
//
// Covered: the 160 single-register RV32 instructions of riscv-p-spec v0.6
// which do not read their destination, ie: all that an instruction of this pu
// can be, which reads two registers and writes one. 110 of them do not
// multiply: 35 on bytes, 51 on halfwords, 20 on the word, and rev, abs, cls,
// pack; 50 do, and take a cycle more.
// Not covered:
// - the instructions which read their destination as a third source (mvm,
//   mvmn, merge, slx, srx, pabdsumau.b and every multiply-accumulate);
// - the double-wide instructions, whose operands are even-odd register pairs.

// One element of the add/subtract family. Everything is derived from a single
// (W+1) bits add or subtract of the operands extended by one bit, which holds
// the exact result whether the operands are signed or unsigned.
module psimd_elem (
	 a_i
	,b_i
	,sub_i
	,uns_i
	,mode_i
	,sh1_i
	,r_o
	,sat_o
);

parameter W = 8;
// Null leaves out the absolute difference, the minimum and the maximum, which no
// instruction asks of the word: on RV32 those are the base sub and the Zbb min/max.
parameter MINMAXABD = 1;

localparam MODEWRAP = 3'd0; // modular result.
localparam MODESAT  = 3'd1; // saturated result.
localparam MODEAVG  = 3'd2; // result halved, rounding toward minus infinity.
localparam MODEABD  = 3'd3; // absolute difference; sub_i must be high.
localparam MODEMIN  = 3'd4; // minimum; sub_i must be high.
localparam MODEMAX  = 3'd5; // maximum; sub_i must be high.
localparam MODEMEQ  = 3'd6; // all ones when equal.
localparam MODEMLT  = 3'd7; // all ones when less than; sub_i must be high.

input wire [W -1 : 0] a_i;
input wire [W -1 : 0] b_i;
input wire            sub_i;  // 0/1 means add/subtract.
input wire            uns_i;  // 0/1 means signed/unsigned operands.
input wire [3 -1 : 0] mode_i;
input wire [2 -1 : 0] sh1_i;  // 1: a_i shifted left by one; 2: same, saturated.

output reg [W -1 : 0] r_o;   // ### comb-block-reg.
output reg            sat_o; // ### comb-block-reg.

wire [W -1 : 0] smin = {1'b1, {(W-1){1'b0}}};
wire [W -1 : 0] smax = {1'b0, {(W-1){1'b1}}};

wire            sh1Ovf = (a_i[W-1] != a_i[W-2]);
wire [W -1 : 0] aSh1   = {a_i[W-2:0], 1'b0};
wire [W -1 : 0] a = (
	(sh1_i == 2'd2) ? (sh1Ovf ? (a_i[W-1] ? smin : smax) : aSh1) :
	(sh1_i == 2'd1) ? aSh1 : a_i);

wire [(W+1) -1 : 0] ax  = {(!uns_i && a[W-1]),   a};
wire [(W+1) -1 : 0] bx  = {(!uns_i && b_i[W-1]), b_i};
wire [(W+1) -1 : 0] sum = (sub_i ? (ax - bx) : (ax + bx));

wire ovfS = (sum[W] != sum[W-1]); // Out of the signed range.
wire ovfU = sum[W];               // Carry of the add, or borrow of the subtract.
wire lt   = sum[W];               // a < b, when subtracting.

always_comb begin
	r_o   = sum[W-1:0];
	sat_o = 1'b0;
	case (mode_i)
	MODESAT: begin
		if (uns_i) begin
			if (ovfU) begin
				r_o   = {W{!sub_i}};
				sat_o = 1'b1;
			end
		end else if (ovfS) begin
			r_o   = (sum[W] ? smin : smax);
			sat_o = 1'b1;
		end
	end
	MODEAVG: r_o = sum[W:1];
	MODEABD: if (MINMAXABD) r_o = (lt ? (~sum[W-1:0] + 1'b1) : sum[W-1:0]);
	MODEMIN: if (MINMAXABD) r_o = (lt ? a_i : b_i);
	MODEMAX: if (MINMAXABD) r_o = (lt ? b_i : a_i);
	MODEMEQ: r_o = {W{(a_i == b_i)}};
	MODEMLT: r_o = {W{lt}};
	default: ;
	endcase
	if (sh1_i == 2'd2 && sh1Ovf)
		sat_o = 1'b1;
end

endmodule

// One element of the shift family: logical and arithmetic shift right,
// optionally rounded, and shift left, optionally saturated to the signed or
// unsigned range. n_i is a magnitude: the instructions shifting by a signed
// amount resolve its sign to right_i ahead of this module.
module psimd_shift (
	 a_i
	,n_i
	,right_i
	,arith_i
	,rnd_i
	,sat_i
	,r_o
	,sat_o
);

parameter W = 8;

input wire [W -1 : 0] a_i;
input wire [8 -1 : 0] n_i;     // 0 to 128.
input wire            right_i; // 0/1 means shift left/right.
input wire            arith_i; // a_i is signed.
input wire            rnd_i;   // Round the shift right to nearest, ties toward plus infinity.
input wire            sat_i;   // Saturate the shift left.

output wire [W -1 : 0] r_o;
output wire            sat_o;

// A shift right by more than W gives what a shift by (W+1) gives, and a shift left
// by more than W what a shift by W gives.
wire [8 -1 : 0] nR = ((n_i > W) ? (W+1) : n_i);
wire [8 -1 : 0] nL = ((n_i > W) ? W     : n_i);

// The shift right is done on the value extended by a bit on the right, which is
// the rounding bit, and by a sign bit on the left.
wire signed [(W+2) -1 : 0] xR = {(arith_i && a_i[W-1]), a_i, 1'b0};
wire signed [(W+2) -1 : 0] yR = (xR >>> nR);
wire        [(W+1) -1 : 0] yRnd = (yR[W:0] + 1'b1);
wire        [W     -1 : 0] rR = (rnd_i ? yRnd[W:1] : yR[W:1]);

// The shift left is done on the value extended to twice its width; the bits which
// it pushes out of the element say whether the result is out of range.
wire [(W*2) -1 : 0] xL = {{W{(arith_i && a_i[W-1])}}, a_i};
wire [(W*2) -1 : 0] yL = (xL << nL);
wire ovfL = (arith_i ?
	(yL[(W*2)-1 : W-1] != {(W+1){1'b0}} && yL[(W*2)-1 : W-1] != {(W+1){1'b1}}) :
	(yL[(W*2)-1 : W] != {W{1'b0}}));
wire [W -1 : 0] satL = (arith_i ? {a_i[W-1], {(W-1){!a_i[W-1]}}} : {W{1'b1}});
wire [W -1 : 0] rL = ((sat_i && ovfL) ? satL : yL[W-1:0]);

assign r_o   = (right_i ? rR : rL);
assign sat_o = (!right_i && sat_i && ovfL);

endmodule

// One element of the clip family: a signed value clipped to the signed range of
// (n+1) bits, or to the unsigned range of n bits.
module psimd_clip (
	 a_i
	,n_i
	,uns_i
	,r_o
	,sat_o
);

parameter W = 16;

input wire [W -1 : 0] a_i;
input wire [5 -1 : 0] n_i;
input wire            uns_i;

output wire [W -1 : 0] r_o;
output wire            sat_o;

wire [W -1 : 0] m = ~({W{1'b1}} << n_i); // (2**n)-1, the highest value in range.

wire neg  = a_i[W-1];
wire hiOk = ((a_i & ~m) == {W{1'b0}});
wire loOk = ((a_i |  m) == {W{1'b1}});

wire [W -1 : 0] sClip = (neg ? (loOk ? a_i : ~m) : (hiOk ? a_i : m));
wire [W -1 : 0] uClip = (neg ? {W{1'b0}} : (hiOk ? a_i : m));

assign r_o   = (uns_i ? uClip : sClip);
assign sat_o = (uns_i ? (neg || !hiOk) : (neg ? !loOk : !hiOk));

endmodule

module psimd (

	 rst_i

	,clk_i

	,stb_i

	,args_i
	,rslt_o
	,gprid_o
	,sat_o

	,rdy_o
);

`include "lib/clog2.sv"

parameter WORDBITSZ = 32; // Only 32 is supported.
parameter GPRCNT    = 32;

localparam CLOG2GPRCNT = clog2(GPRCNT);

// ctl field within args_i: {maj[1:0], insn[31:25], insn[14:12], insn[24:20], insn[19:15]}.
// maj is the major opcode, 0: OP-32, 1: OP-IMM-32, 2: OP, 3: OP-IMM.
localparam PSIMDCTLBITSZ = 22;

input wire rst_i;

input wire clk_i;

input wire stb_i;

// bits[...+PSIMDCTLBITSZ-1 : ...] = ctl,
// bits[((WORDBITSZ*2)+CLOG2GPRCNT)-1 : WORDBITSZ*2] = destination gpr id,
// bits[(WORDBITSZ*2)-1 : WORDBITSZ] = rs1, bits[WORDBITSZ-1 : 0] = rs2.
input wire [(((WORDBITSZ*2)+CLOG2GPRCNT)+PSIMDCTLBITSZ) -1 : 0] args_i;

// Registered result, as in zbb.sv; rs1Slot doubles as the result register.
output wire [WORDBITSZ -1 : 0] rslt_o;

output wire [CLOG2GPRCNT -1 : 0] gprid_o;

// High with the result when it saturated; accumulates into the vxsat csr.
output reg sat_o;

output reg rdy_o;

reg [PSIMDCTLBITSZ -1 : 0] ctlSlot;
reg [CLOG2GPRCNT   -1 : 0] gpridSlot;
reg [WORDBITSZ     -1 : 0] rs1Slot; // ### pipeline reg: rs1, then the result (clocked below).
reg [WORDBITSZ     -1 : 0] rs2Slot;

reg mulStage; // High once the products of a multiply are registered.

assign rslt_o  = rs1Slot;
assign gprid_o = gpridSlot;

wire [WORDBITSZ -1 : 0] rs1 = rs1Slot;
wire [WORDBITSZ -1 : 0] rs2 = rs2Slot;

wire [2 -1 : 0] maj = ctlSlot[21:20];
wire [7 -1 : 0] f7  = ctlSlot[19:13]; // insn[31:25].
wire [3 -1 : 0] f3  = ctlSlot[12:10]; // insn[14:12].
wire [5 -1 : 0] i5  = ctlSlot[9:5];   // insn[24:20].
wire [5 -1 : 0] r1  = ctlSlot[4:0];   // insn[19:15].

wire isOp32    = (maj == 2'd0);
wire isOpImm32 = (maj == 2'd1);
wire isOp      = (maj == 2'd2);
wire isOpImm   = (maj == 2'd3);

wire [4 -1 : 0] f4  = f7[5:2]; // insn[30:27].
wire [3 -1 : 0] f3b = f7[5:3]; // insn[30:28].
wire            b27 = f7[2];   // insn[27]: R in OP-32, register second source in OP-IMM-32.
wire [2 -1 : 0] wf  = f7[1:0]; // insn[26:25].

// Element width, one-hot: bytes, halfwords, the word. The word is the element of the
// scalar saturating and averaging add/subtracts, mask compares, saturating and
// rounding shifts, and clips (sadd, aadd, mseq, ssha, sslai, srari, sati, ...).
// - OP-32, and OP-IMM-32 with a register second source: wf is 10/00/01.
// - OP-IMM-32 with an immediate: the width is the position of the highest bit of
//   insn[26:20] which is high, the bits below it being the immediate, ie:
//   0001iii/001iiii/01iiiii.
// - The pair operations of OP-32 funct3 100 encode bytes/halfwords as wf 00/01.
// - The unary operations of OP-IMM-32 funct3 010 f 110 encode it as OP-32 does.
wire isScalar2 = (isOpImm32 && b27);
wire isImmForm = (isOpImm32 && !b27);
wire isUnaryF  = (isImmForm && f3 == 3'b010 && f3b == 3'b110);
wire isPairF   = (isOp32 && f3 == 3'b100);

reg wB, wH, wW; // ### comb-block-reg.
always_comb begin
	if (isOp32 && f3 == 3'b110 && !f7[5]) begin
		// The crossed add-subtracts are halfword only; their wf selects the operation.
		wB = 1'b0;
		wH = 1'b1;
		wW = 1'b0;
	end else if (isPairF) begin
		wB = (wf == 2'b00);
		wH = (wf == 2'b01);
		wW = 1'b0;
	end else if (isImmForm && !isUnaryF) begin
		wW = (wf == 2'b01);
		wH = (wf == 2'b00 &&  i5[4]);
		wB = (wf == 2'b00 && !i5[4] && i5[3]);
	end else begin
		wB = (wf == 2'b10);
		wH = (wf == 2'b00);
		wW = (wf == 2'b01);
	end
end

// The immediate of the OP-IMM-32 immediate forms, as wide as the element allows.
wire [5 -1 : 0] uimm = (wW ? i5 : wH ? {1'b0, i5[3:0]} : {2'b00, i5[2:0]});

// ---- Add/subtract family ----

// OP-32 funct3 000: f4 = {subtract, unsigned, kind}, kind 00 modular, 10 saturating,
//   11 averaging, and 01 the absolute difference, which subtracts.
// OP-32 funct3 010: 0100 psh1add, 0110 pssh1sadd.
// OP-32 funct3 110, f4[3] null: the crossed halfword add-subtracts, kind as above,
//   wf[1] null meaning subtract in the even element and add in the odd one.
// OP-32 funct3 110, f4[3] high: 1000 mseq, 101u mslt, 110u min, 111u max.
// OP-IMM-32 funct3 010 f 001 with a register second source: padd.*s.
// pabdsumu.b, OP-32 funct3 001 f 011 with R null, sums the unsigned absolute differences.
wire isAddSub  = (isOp32 && f3 == 3'b000);
wire isSh1Add  = (isOp32 && f3 == 3'b010);
wire isCross   = (isOp32 && f3 == 3'b110 && !f4[3]);
wire isCmp     = (isOp32 && f3 == 3'b110 &&  f4[3]);
wire isAddS    = (isScalar2 && f3 == 3'b010 && f3b == 3'b001);
wire isAbdSum  = (isOp32 && f3 == 3'b001 && f3b == 3'b011 && !b27 && wf == 2'b10);
wire isElem    = (isAddSub || isSh1Add || isCross || isCmp || isAddS || isAbdSum);

reg            elSub, elUns; // ### comb-block-reg.
reg [3 -1 : 0] elMode;       // ### comb-block-reg.
reg [2 -1 : 0] elSh1;        // ### comb-block-reg.
always_comb begin
	elSub  = 1'b0;
	elUns  = 1'b0;
	elMode = 3'd0;
	elSh1  = 2'd0;
	if (isAddSub) begin
		elSub  = f4[3];
		elUns  = f4[2];
		elMode = (
			(f4[1:0] == 2'b10) ? 3'd1 : // saturating.
			(f4[1:0] == 2'b11) ? 3'd2 : // averaging.
			(f4[1:0] == 2'b01) ? 3'd3 : // absolute difference.
			                     3'd0); // modular.
	end else if (isSh1Add) begin
		elSh1  = (f4[1] ? 2'd2 : 2'd1);
		elMode = (f4[1] ? 3'd1 : 3'd0);
	end else if (isCross) begin
		elMode = ((f4[1:0] == 2'b10) ? 3'd1 : (f4[1:0] == 2'b11) ? 3'd2 : 3'd0);
	end else if (isCmp) begin
		elSub  = 1'b1;
		elUns  = f4[0];
		elMode = (
			(f4[2:1] == 2'b00) ? 3'd6 : // mseq.
			(f4[2:1] == 2'b01) ? 3'd7 : // mslt.
			(f4[2:1] == 2'b10) ? 3'd4 : // min.
			                     3'd5); // max.
	end else if (isAbdSum) begin
		elSub  = 1'b1;
		elUns  = 1'b1;
		elMode = 3'd3;
	end
end

// The second operand: the second source, or its lowest element replicated, or its
// halfwords swapped.
wire [WORDBITSZ -1 : 0] elB = (
	isCross ? {rs2[15:0], rs2[31:16]} :
	isAddS  ? (wB ? {4{rs2[7:0]}} : {2{rs2[15:0]}}) :
	          rs2);

// The crossed forms subtract in one halfword and add in the other.
wire elSub0 = (isCross ? !wf[1] : elSub);
wire elSub1 = (isCross ?  wf[1] : elSub);

wire [WORDBITSZ -1 : 0] elB8,  elH16, elW32;
wire [4 -1 : 0] elB8Sat;
wire [2 -1 : 0] elH16Sat;
wire            elW32Sat;

genvar gen_idx;
generate for (gen_idx = 0; gen_idx < 4; gen_idx = gen_idx + 1) begin :gen_elem8
psimd_elem #(
	 .W (8)
) elem8 (
	 .a_i    (rs1[gen_idx*8 +: 8])
	,.b_i    (elB[gen_idx*8 +: 8])
	,.sub_i  (elSub)
	,.uns_i  (elUns)
	,.mode_i (elMode)
	,.sh1_i  (elSh1)

	,.r_o   (elB8[gen_idx*8 +: 8])
	,.sat_o (elB8Sat[gen_idx])
);
end endgenerate
generate for (gen_idx = 0; gen_idx < 2; gen_idx = gen_idx + 1) begin :gen_elem16
psimd_elem #(
	 .W (16)
) elem16 (
	 .a_i    (rs1[gen_idx*16 +: 16])
	,.b_i    (elB[gen_idx*16 +: 16])
	,.sub_i  (gen_idx ? elSub1 : elSub0)
	,.uns_i  (elUns)
	,.mode_i (elMode)
	,.sh1_i  (elSh1)

	,.r_o   (elH16[gen_idx*16 +: 16])
	,.sat_o (elH16Sat[gen_idx])
);
end endgenerate
psimd_elem #(
	 .W         (32)
	,.MINMAXABD (0)
) elem32 (
	 .a_i    (rs1)
	,.b_i    (elB)
	,.sub_i  (elSub)
	,.uns_i  (elUns)
	,.mode_i (elMode)
	,.sh1_i  (elSh1)

	,.r_o   (elW32)
	,.sat_o (elW32Sat)
);

wire [WORDBITSZ -1 : 0] elRes = (wB ? elB8 : wH ? elH16 : elW32);
wire                    elSat = (wB ? (|elB8Sat) : wH ? (|elH16Sat) : elW32Sat);

// pabdsumu.b.
wire [WORDBITSZ -1 : 0] abdSumRes = {{(WORDBITSZ-10){1'b0}},
	(({2'b00, elB8[7:0]} + {2'b00, elB8[15:8]}) + ({2'b00, elB8[23:16]} + {2'b00, elB8[31:24]}))};

// ---- Shift family ----

// OP-IMM-32 funct3 010: f 000 shift left, 101 saturating shift left by an immediate,
//   and, with a register second source, 010/011 pssh(l/lr) and 110/111 pssh(a/ar),
//   which shift by a signed amount, right when it is negative, rounding when f[0].
// OP-IMM-32 funct3 100: f 000 shift right logical, 100 arithmetic, and 101 rounding
//   arithmetic by an immediate.
wire isShL    = (isOpImm32 && f3 == 3'b010 && f3b == 3'b000);
wire isShLSat = (isImmForm && f3 == 3'b010 && f3b == 3'b101);
wire isShSgn  = (isScalar2 && f3 == 3'b010 && f3b[1]);
wire isShR    = (isOpImm32 && f3 == 3'b100 && (f3b == 3'b000 || f3b == 3'b100));
wire isShRRnd = (isImmForm && f3 == 3'b100 && f3b == 3'b101);
wire isShift  = (isShL || isShLSat || isShSgn || isShR || isShRRnd);

wire [8 -1 : 0] shSgnAmt = rs2[7:0];
wire [8 -1 : 0] shN = (
	isShSgn ? (shSgnAmt[7] ? (8'd0 - shSgnAmt) : shSgnAmt) :
	b27     ? {3'b000, rs2[4:0]} :
	          {3'b000, uimm});
wire shRight = (isShSgn ? shSgnAmt[7] : (isShR || isShRRnd));
wire shArith = (isShSgn ? f3b[2] : (isShLSat || isShRRnd || (isShR && f3b[2])));
wire shRnd   = (isShSgn ? f3b[0] : isShRRnd);
wire shSat   = (isShSgn || isShLSat);

wire [WORDBITSZ -1 : 0] shB8,  shH16, shW32;
wire [4 -1 : 0] shB8Sat;
wire [2 -1 : 0] shH16Sat;
wire            shW32Sat;

generate for (gen_idx = 0; gen_idx < 4; gen_idx = gen_idx + 1) begin :gen_shift8
psimd_shift #(
	 .W (8)
) shift8 (
	 .a_i     (rs1[gen_idx*8 +: 8])
	,.n_i     (shN)
	,.right_i (shRight)
	,.arith_i (shArith)
	,.rnd_i   (shRnd)
	,.sat_i   (shSat)

	,.r_o   (shB8[gen_idx*8 +: 8])
	,.sat_o (shB8Sat[gen_idx])
);
end endgenerate
generate for (gen_idx = 0; gen_idx < 2; gen_idx = gen_idx + 1) begin :gen_shift16
psimd_shift #(
	 .W (16)
) shift16 (
	 .a_i     (rs1[gen_idx*16 +: 16])
	,.n_i     (shN)
	,.right_i (shRight)
	,.arith_i (shArith)
	,.rnd_i   (shRnd)
	,.sat_i   (shSat)

	,.r_o   (shH16[gen_idx*16 +: 16])
	,.sat_o (shH16Sat[gen_idx])
);
end endgenerate
psimd_shift #(
	 .W (32)
) shift32 (
	 .a_i     (rs1)
	,.n_i     (shN)
	,.right_i (shRight)
	,.arith_i (shArith)
	,.rnd_i   (shRnd)
	,.sat_i   (shSat)

	,.r_o   (shW32)
	,.sat_o (shW32Sat)
);

wire [WORDBITSZ -1 : 0] shRes = (wB ? shB8 : wH ? shH16 : shW32);
wire                    shSatRes = (wB ? (|shB8Sat) : wH ? (|shH16Sat) : shW32Sat);

// ---- Clip family ----

// OP-IMM-32 funct3 100 with an immediate: f 110 psati, 010 pusati.
wire isClip = (isImmForm && f3 == 3'b100 && (f3b == 3'b110 || f3b == 3'b010));
wire clUns  = !f3b[2];

wire [WORDBITSZ -1 : 0] clH16, clW32;
wire [2 -1 : 0] clH16Sat;
wire            clW32Sat;

generate for (gen_idx = 0; gen_idx < 2; gen_idx = gen_idx + 1) begin :gen_clip16
psimd_clip #(
	 .W (16)
) clip16 (
	 .a_i   (rs1[gen_idx*16 +: 16])
	,.n_i   (uimm)
	,.uns_i (clUns)

	,.r_o   (clH16[gen_idx*16 +: 16])
	,.sat_o (clH16Sat[gen_idx])
);
end endgenerate
psimd_clip #(
	 .W (32)
) clip32 (
	 .a_i   (rs1)
	,.n_i   (uimm)
	,.uns_i (clUns)

	,.r_o   (clW32)
	,.sat_o (clW32Sat)
);

wire [WORDBITSZ -1 : 0] clRes = (wH ? clH16 : clW32);
wire                    clSat = (wH ? (|clH16Sat) : clW32Sat);

// ---- Unary operations ----

// OP-IMM-32 funct3 010 f 110, selected by insn[24:20] as the unary operations of
// Zbb are: 00100 sign-extend the low byte of each halfword (psext.h.b), 00111
// saturating absolute value.
wire isSextB = (isUnaryF && i5 == 5'b00100);
wire isSAbs  = (isUnaryF && i5 == 5'b00111);

wire [WORDBITSZ -1 : 0] sextRes = {{8{rs1[23]}}, rs1[23:16], {8{rs1[7]}}, rs1[7:0]};

function automatic bit [(8+1) -1 : 0] sabs8;
	input bit [8 -1 : 0] v;
	sabs8 = ((v == 8'h80) ? {1'b1, 8'h7f} : {1'b0, (v[7] ? (8'd0 - v) : v)});
endfunction
function automatic bit [(16+1) -1 : 0] sabs16;
	input bit [16 -1 : 0] v;
	sabs16 = ((v == 16'h8000) ? {1'b1, 16'h7fff} : {1'b0, (v[15] ? (16'd0 - v) : v)});
endfunction
wire [9 -1 : 0]  sabsB0 = sabs8(rs1[7:0]);
wire [9 -1 : 0]  sabsB1 = sabs8(rs1[15:8]);
wire [9 -1 : 0]  sabsB2 = sabs8(rs1[23:16]);
wire [9 -1 : 0]  sabsB3 = sabs8(rs1[31:24]);
wire [17 -1 : 0] sabsH0 = sabs16(rs1[15:0]);
wire [17 -1 : 0] sabsH1 = sabs16(rs1[31:16]);
wire [WORDBITSZ -1 : 0] sabsRes = (wB ?
	{sabsB3[7:0], sabsB2[7:0], sabsB1[7:0], sabsB0[7:0]} : {sabsH1[15:0], sabsH0[15:0]});
wire sabsSat = (wB ?
	(sabsB3[8] || sabsB2[8] || sabsB1[8] || sabsB0[8]) : (sabsH1[16] || sabsH0[16]));

// ---- Reductions ----

// OP-IMM-32 funct3 100 with a register second source: f 001 predsum, 011 predsumu:
// the sum of the elements of rs1, sign- or zero-extended, added to rs2.
wire isRedSum = (isScalar2 && f3 == 3'b100 && f3b[0]);
wire redUns   = f3b[1];
// The elements are extended by enough bits for the top bit of their sum to be its sign,
// which is null when they are unsigned.
wire [11 -1 : 0] redB = (
	({{3{!redUns && rs1[7]}},  rs1[7:0]}   + {{3{!redUns && rs1[15]}}, rs1[15:8]}) +
	({{3{!redUns && rs1[23]}}, rs1[23:16]} + {{3{!redUns && rs1[31]}}, rs1[31:24]}));
wire [18 -1 : 0] redH = (
	{{2{!redUns && rs1[15]}}, rs1[15:0]} + {{2{!redUns && rs1[31]}}, rs1[31:16]});
wire [WORDBITSZ -1 : 0] redRes = (rs2 + (wB ?
	{{(WORDBITSZ-11){redB[10]}}, redB} :
	{{(WORDBITSZ-18){redH[17]}}, redH}));

// ---- Pair operations ----

// OP-32 funct3 100: the even or odd elements of rs1 into the even elements of the
// result, those of rs2 into its odd elements; f4[2] and f4[1] say odd for each.
wire prAOdd = f4[2];
wire prBOdd = f4[1];
wire [WORDBITSZ -1 : 0] prRes = (wB ?
	{(prBOdd ? rs2[31:24] : rs2[23:16]), (prAOdd ? rs1[31:24] : rs1[23:16]),
	 (prBOdd ? rs2[15:8]  : rs2[7:0]),   (prAOdd ? rs1[15:8]  : rs1[7:0])} :
	{(prBOdd ? rs2[31:16] : rs2[15:0]),  (prAOdd ? rs1[31:16] : rs1[15:0])});

// ---- Load immediate ----

// OP-IMM-32 funct3 010 with an immediate: f 011 pli, f 111 plui.
wire isPli  = (isImmForm && f3 == 3'b010 && f3b == 3'b011);
wire isPlui = (isImmForm && f3 == 3'b010 && f3b == 3'b111);
wire [8 -1 : 0]  pliB = {i5[3:0], r1[4:1]};               // insn[23:16].
wire [10 -1 : 0] pliH = {r1[0], i5[4:0], r1[4:1]};        // {insn[15], insn[24:16]}.
wire [10 -1 : 0] pluiH = {i5[3:0], r1[4:0], i5[4]};       // {insn[23:15], insn[24]}.
wire [WORDBITSZ -1 : 0] pliRes = (
	isPlui        ? {2{pluiH, 6'b000000}} :
	(wf == 2'b10) ? {4{pliB}} :
	                {2{{6{pliH[9]}}, pliH}});

// ---- Scalar instructions of OP and OP-IMM ----

function automatic bit [WORDBITSZ -1 : 0] reverseBits;
	input bit [WORDBITSZ -1 : 0] bits;
	for (int i = 0; i < WORDBITSZ; ++i)
		reverseBits[i] = bits[(WORDBITSZ -1) - i];
endfunction
// The count of the bits which follow the sign bit and are equal to it, ie: the
// count of leading zeros of the value xored with itself shifted left by one, its
// lowest bit forced high so that the count ends at (WORDBITSZ-1).
function automatic bit [WORDBITSZ -1 : 0] countLeadingSigns;
	input bit [WORDBITSZ -1 : 0] v;
	bit [WORDBITSZ -1 : 0] x;
	bit found;
	begin
		x = ((v ^ {v[WORDBITSZ-2:0], 1'b0}) | {{(WORDBITSZ-1){1'b0}}, 1'b1});
		found = 1'b0;
		countLeadingSigns = {WORDBITSZ{1'b0}};
		for (int i = 0; i < WORDBITSZ; ++i) begin
			if (!found && x[(WORDBITSZ-1) - i]) begin
				countLeadingSigns = i;
				found = 1'b1;
			end
		end
	end
endfunction

wire isPack = isOp;
wire isRev  = (isOpImm && f3 == 3'b101);
wire isAbs  = (isOpImm && f3 == 3'b001 && i5 == 5'b00111);
wire isCls  = (isOpImm && f3 == 3'b001 && i5 == 5'b00011);

// ---- Multiplies ----
// The 50 which neither accumulate nor write a pair. Four 17 by 17 bits signed
// multiplies, which is four MULT18X18D on the ECP5, take their operands from where
// the instruction says: halfwords or bytes of rs1 and rs2, each extended as signed
// or unsigned. Their products are registered, and what the instruction makes of them
// is computed from those on the next clockedge: a multiply takes one cycle more
// than the rest of the unit.
// - a word by a word (mulhr, mulq, ...): the four partial products;
// - a word by a halfword (mulh.h0, ...): two of them, m0 and m1;
// - halfwords, or bytes within halfwords (pmulh.h, pmul.h.b00, pm2add.h, ...): m0 is
//   of the low halfword of rs1, m3 of its high halfword;
// - pm4add: the four products of bytes.
// OP-32 funct3 says which kind: 111 the high part of a product, 101 a sum of
// products, 011 and 001 a product; insn[25] says scalar, ie: one result of 32 bits.

wire isMul = (isOp32 && (f3 == 3'b011 || f3 == 3'b101 || f3 == 3'b111 || (f3 == 3'b001 && !wf[1])));

wire mulHi  = (f3 == 3'b111);
wire mulSum = (f3 == 3'b101);
wire mulPrd = !f3[2];

wire mulPart = (mulHi && f3b[1]);                       // by a part of rs2: mulh.h0, pmulh.h.b0.
wire mulQ    = (mulHi && !f3b[1] && f3b[2] && f3b[0]);  // mulq, mulqr, pmulq.h, pmulqr.h.
wire mulQ2   = (mulSum && f3b == 3'b011);               // pmq2add.h, pmqr2add.h.
wire mulSubs = (mulSum && f3b[2:1] == 2'b10);           // pm2sub.h*, with insn[26] pm2sadd.h*.
wire mulCls4 = (mulSum && wf[1] && !mulSubs && !mulQ2); // pm4add*.b.

wire mulClsW  = (mulHi && !mulPart &&  wf[0]); // a word by a word.
wire mulClsLn = (mulHi && !mulPart && !wf[0]); // halfwords, a result per halfword.
wire mulClsWH = (mulHi &&  mulPart &&  wf[0]); // a word by a halfword.
wire mulClsHB = (mulHi &&  mulPart && !wf[0]); // halfwords by a byte each.
wire mulClsH1 = (mulPrd &&  wf[0]);            // a halfword by a halfword.
wire mulClsB2 = (mulPrd && !wf[0]);            // in each halfword, a byte by a byte.
wire mulClsD2 = (mulSum && !mulCls4);          // a sum of two products of halfwords.

// Signedness of what is taken from rs1 and from rs2.
wire mulSa = (mulHi ? (mulPart || !(!f3b[2] && f3b[0])) : (mulQ2 || !(!f3b[2] && f3b[1])));
wire mulSb = (mulHi ? (mulPart ? !wf[1] : (f3b[2] == f3b[0])) : (mulQ2 || !f3b[1]));

// Which halfword, or which byte of each halfword: of rs1 and of rs2 for a product,
// of rs2 when it is a part of it, and the crossed sums.
wire mulX     = (f3[1] && f3b[0]);
wire mulY     = f3b[0];
wire mulCross = (mulClsD2 && f3b[0] && !mulQ2);

function automatic [17 -1 : 0] mulElem (
	input [WORDBITSZ -1 : 0] v, input lane, input isByte, input byteSel, input sgn);
	reg [16 -1 : 0] h;
	reg [8  -1 : 0] b;
	begin
		h = (lane ? v[31:16] : v[15:0]);
		b = (byteSel ? h[15:8] : h[7:0]);
		mulElem = (isByte ? {{9{sgn && b[7]}}, b} : {(sgn && h[15]), h});
	end
endfunction

wire mulByA = (mulClsB2 || mulCls4);
wire mulByB = (mulClsHB || mulClsB2 || mulCls4);
wire mulLoU = (mulClsW || mulClsWH); // the low halfword of a word is unsigned.

wire signed [17 -1 : 0] mulA0 = mulElem(rs1,
	(mulClsH1 && mulX), mulByA, (mulClsB2 && mulX), (mulSa && !mulLoU));
wire signed [17 -1 : 0] mulB0 = mulElem(rs2,
	((mulClsWH && mulY) || (mulClsH1 && mulY) || mulCross), mulByB,
	((mulClsHB && mulY) || (mulClsB2 && mulY)), (mulSb && !mulClsW));
wire signed [17 -1 : 0] mulA1 = mulElem(rs1, !mulCls4, mulCls4, 1'b1, mulSa);
wire signed [17 -1 : 0] mulB1 = mulElem(rs2,
	(mulClsWH && mulY), mulCls4, 1'b1, (mulSb && !mulClsW));
wire signed [17 -1 : 0] mulA2 = mulElem(rs1, mulCls4, mulCls4, 1'b0, (mulSa && !mulClsW));
wire signed [17 -1 : 0] mulB2 = mulElem(rs2, 1'b1, mulCls4, 1'b0, mulSb);
wire signed [17 -1 : 0] mulA3 = mulElem(rs1, 1'b1, mulByA, ((mulClsB2 && mulX) || mulCls4), mulSa);
wire signed [17 -1 : 0] mulB3 = mulElem(rs2, !mulCross, mulByB,
	((mulClsHB && mulY) || (mulClsB2 && mulY) || mulCls4), mulSb);

wire signed [34 -1 : 0] mulM0 = (mulA0 * mulB0);
wire signed [34 -1 : 0] mulM1 = (mulA1 * mulB1);
wire signed [34 -1 : 0] mulM2 = (mulA2 * mulB2);
wire signed [34 -1 : 0] mulM3 = (mulA3 * mulB3);

reg signed [34 -1 : 0] mulP0; // ### pipeline regs: the products (clocked below).
reg signed [34 -1 : 0] mulP1;
reg signed [34 -1 : 0] mulP2;
reg signed [34 -1 : 0] mulP3;

// A result per halfword: bits 31 to 16 of each product, rounded when insn[26]; for
// Q15, bits 30 to 15, and 0x7fff when that does not hold the product, which is only
// for the product of the two most negative values.
wire [34 -1 : 0] mulRndLn = (wf[1] ? ((mulQ || mulQ2) ? 34'h4000 : 34'h8000) : 34'h0);
wire [34 -1 : 0] mulQ0 = (mulP0 + mulRndLn);
wire [34 -1 : 0] mulQ3 = (mulP3 + mulRndLn);
wire mulQ0Sat = (mulQ0[31] != mulQ0[30]);
wire mulQ3Sat = (mulQ3[31] != mulQ3[30]);
wire [16 -1 : 0] mulLn0 = (mulQ ? (mulQ0Sat ? 16'h7fff : mulQ0[30:15]) : mulQ0[31:16]);
wire [16 -1 : 0] mulLn3 = (mulQ ? (mulQ3Sat ? 16'h7fff : mulQ3[30:15]) : mulQ3[31:16]);

// One sum for the rest.
// - A word by a word: bits 63 to 16 of the product, which is m0 from its bit 16 with
//   m3 above it, plus m1 and m2, plus what rounds bit 31, or bit 30 for Q31.
// - A word by a halfword: bits 47 to 16 of the product, which is m0 from its bit 16
//   plus m1.
// - The sums and differences of two products, of four for pm4add; pmq2add sums the
//   products shifted right by 15, rounded.
wire [48 -1 : 0] mulT0 = (
	mulClsW  ? {mulP3[31:0], mulP0[31:16]} :
	mulClsWH ? {{30{mulP0[33]}}, mulP0[33:16]} :
	mulQ2    ? {{29{mulQ0[33]}}, mulQ0[33:15]} :
	           {{14{mulP0[33]}}, mulP0});
wire [48 -1 : 0] mulT1 = ((mulClsW || mulClsWH || mulCls4) ? {{14{mulP1[33]}}, mulP1} : 48'h0);
wire [48 -1 : 0] mulT2 = ((mulClsW || mulCls4) ? {{14{mulP2[33]}}, mulP2} : 48'h0);
wire mulSub = (mulSubs && !wf[1]);
wire [48 -1 : 0] mulT3 = (
	mulClsW  ? (wf[1] ? (mulQ ? 48'h4000 : 48'h8000) : 48'h0) :
	mulClsWH ? 48'h0 :
	mulQ2    ? {{29{mulQ3[33]}}, mulQ3[33:15]} :
	           ({{14{mulP3[33]}}, mulP3} ^ {48{mulSub}}));
wire [48 -1 : 0] mulS = (mulT0 + mulT1 + mulT2 + mulT3 + {47'h0, mulSub});

// Q31 holds all but the product of the two most negative values; the sum of two
// products of halfwords all but twice that same product (pm2sadd).
wire mulWSat = (mulQ && mulS[47] != mulS[46]);
wire mulDSat = (mulSubs && wf[1] && mulS[32] != mulS[31]);

reg [WORDBITSZ -1 : 0] mulRes; // ### comb-block-reg.
reg                    mulSat; // ### comb-block-reg.
always_comb begin
	mulSat = 1'b0;
	if (mulClsW) begin
		mulRes = (mulQ ? (mulWSat ? 32'h7fffffff : mulS[46:15]) : mulS[47:16]);
		mulSat = mulWSat;
	end else if (mulClsLn) begin
		mulRes = {mulLn3, mulLn0};
		mulSat = (mulQ && (mulQ0Sat || mulQ3Sat));
	end else if (mulClsHB)
		mulRes = {mulP3[23:8], mulP0[23:8]};
	else if (mulClsH1)
		mulRes = mulP0[31:0];
	else if (mulClsB2)
		mulRes = {mulP3[15:0], mulP0[15:0]};
	else begin
		mulRes = (mulDSat ? 32'h7fffffff : mulS[31:0]);
		mulSat = mulDSat;
	end
end

// ---- Result ----

reg [WORDBITSZ -1 : 0] psimdRes; // ### comb-block-reg.
reg                    psimdSat; // ### comb-block-reg.
always_comb begin
	psimdRes = {WORDBITSZ{1'b0}};
	psimdSat = 1'b0;
	if      (isMul)    begin psimdRes = mulRes; psimdSat = mulSat; end
	else if (isAbdSum) psimdRes = abdSumRes;
	else if (isElem)   begin psimdRes = elRes; psimdSat = elSat; end
	else if (isShift)  begin psimdRes = shRes; psimdSat = shSatRes; end
	else if (isClip)   begin psimdRes = clRes; psimdSat = clSat; end
	else if (isSAbs)   begin psimdRes = sabsRes; psimdSat = sabsSat; end
	else if (isSextB)  psimdRes = sextRes;
	else if (isRedSum) psimdRes = redRes;
	else if (isPairF)  psimdRes = prRes;
	else if (isPli || isPlui) psimdRes = pliRes;
	else if (isPack)   psimdRes = {rs2[15:0], rs1[15:0]};
	else if (isRev)    psimdRes = reverseBits(rs1);
	else if (isAbs)    psimdRes = (rs1[WORDBITSZ-1] ? ({WORDBITSZ{1'b0}} - rs1) : rs1);
	else if (isCls)    psimdRes = countLeadingSigns(rs1);
end

always_ff @(posedge clk_i) begin

	if (rst_i) begin

		rdy_o <= 1;
		mulStage <= 0;

	end else if (rdy_o) begin

		if (stb_i) begin
			{ctlSlot, gpridSlot, rs1Slot, rs2Slot} <= args_i;
			rdy_o <= 0;
		end

	end else if (isMul && !mulStage) begin
		// A multiply: the products first, what is made of them on the next clockedge.
		mulP0 <= mulM0;
		mulP1 <= mulM1;
		mulP2 <= mulM2;
		mulP3 <= mulM3;
		mulStage <= 1;

	end else begin
		mulStage <= 0;
		// Register the result (into rs1Slot, whose captured value is now dead) so that
		// the compute stays a register-to-register path; ready after this edge.
		rs1Slot <= psimdRes;
		sat_o <= psimdSat;
		rdy_o <= 1;
	end
end

endmodule

module oppsimd (

	 rst_i

	,clk_i

	,stb_i
	,args_i
	,rdy_o
	,busy_o

	,ostb_i
	,rslt_o
	,gprid_o
	,sat_o
	,ordy_o
);

`include "lib/clog2.sv"

parameter WORDBITSZ = 32;
parameter GPRCNT    = 32;
parameter INSTCNT   = 1;

localparam CLOG2GPRCNT = clog2(GPRCNT);

localparam PSIMDCTLBITSZ = 22;

localparam CLOG2INSTCNT = clog2(INSTCNT);

input wire rst_i;

input wire clk_i;

input wire stb_i;

input wire [(((WORDBITSZ*2)+CLOG2GPRCNT)+PSIMDCTLBITSZ) -1 : 0] args_i;

output wire rdy_o;

// High while any instruction is in the unit (accepted, not yet retired). Used to
// drain-gate the vxsat csr accesses at iDecode, as busy_o of opfpu is for fcsr.
output wire busy_o;

input wire ostb_i;

output wire [WORDBITSZ -1 : 0] rslt_o;

output wire [CLOG2GPRCNT -1 : 0] gprid_o;

output wire sat_o;

output wire ordy_o;

reg [(CLOG2INSTCNT +1) -1 : 0] wridx;
reg [(CLOG2INSTCNT +1) -1 : 0] rdidx;

wire [(CLOG2INSTCNT +1) -1 : 0] _wridx = ((INSTCNT-1) ? wridx : 0);
wire [(CLOG2INSTCNT +1) -1 : 0] _rdidx = ((INSTCNT-1) ? rdidx : 0);

wire [(CLOG2INSTCNT +1) -1 : 0] usage;
assign usage = (wridx - rdidx);

wire [WORDBITSZ -1 : 0] data_w [INSTCNT -1 : 0];
assign rslt_o = data_w[_rdidx[CLOG2INSTCNT -1 : 0]];

wire [CLOG2GPRCNT -1 : 0] gprid_w [INSTCNT -1 : 0];
assign gprid_o = gprid_w[_rdidx[CLOG2INSTCNT -1 : 0]];

wire [INSTCNT -1 : 0] sat_w;
assign sat_o = sat_w[_rdidx[CLOG2INSTCNT -1 : 0]];

wire [INSTCNT -1 : 0] rdy_w;

assign rdy_o = ((usage < INSTCNT) && rdy_w[_wridx[CLOG2INSTCNT -1 : 0]]);

assign ordy_o = ((usage != 0) && rdy_w[_rdidx[CLOG2INSTCNT -1 : 0]]);

assign busy_o = (usage != 0);

always_ff @(posedge clk_i) begin
	if (rst_i)
		wridx <= 0;
	else if (rdy_o && stb_i)
		wridx <= (wridx + 1'b1);
end

always_ff @(posedge clk_i) begin
	if (rst_i)
		rdidx <= 0;
	else if (ordy_o && ostb_i)
		rdidx <= (rdidx + 1'b1);
end

genvar gen_psimd_idx;
generate for (gen_psimd_idx = 0; gen_psimd_idx < INSTCNT; gen_psimd_idx = gen_psimd_idx + 1) begin :gen_psimd
psimd #(
	 .WORDBITSZ (WORDBITSZ)
	,.GPRCNT    (GPRCNT)
) psimd (

	 .rst_i (rst_i)

	,.clk_i (clk_i)

	,.stb_i (stb_i && (_wridx[CLOG2INSTCNT -1 : 0] == gen_psimd_idx))

	,.args_i  (args_i)
	,.rslt_o  (data_w[gen_psimd_idx])
	,.gprid_o (gprid_w[gen_psimd_idx])
	,.sat_o   (sat_w[gen_psimd_idx])

	,.rdy_o (rdy_w[gen_psimd_idx])
);
end endgenerate

endmodule
