// SPDX-License-Identifier: GPL-2.0-only
// 20261216 (c) William Fonkou Tambe

// RISC-V "P" packed-SIMD extension, partial (cf. cpu/P-EXTENSION.md), as a
// multi-cycle unit modeled on the clmul unit: stb latches the operands, the
// next clockedge pushes the result computed from them into a result fifo while
// a new instruction is accepted, so that the only pipeline coupling is the
// stb/rdy + ostb/ordy handshake and the whole P datapath is a
// register-to-register path of its own, off the scoreboard/forwarding cone.
//
// What differs from zbb: a saturation flag which accumulates in the vxsat csr
// when the result retires. As zbb's, the operation is decoded at iD, by
// psimd_dec, into a control word captured with the operands, which are rs1 and
// rs2.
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

`include "lib/fifo_fwft.sv"

// The add/subtract family, on the elements of a word: its bytes when wb_i is
// high, else its halfwords when wh_i is high, else the word. Everything is
// derived from the exact sum of each element, (W+1) bits wide, which one adder
// computes for every width: it holds a byte of each operand every 9 bits, the
// 9th being a separator which, at the boundary of two elements, is the subtract
// of the element above in both operands, ie: the carry out of the byte below
// stops there, as the bit of the sum which it gives, and the carry into the
// element above is its subtract; inside an element the separator is 1 and 0,
// and the carry goes through. The top bit of the sum of an element is computed
// from its carry out and the extended top bits of its operands.
module psimd_add (
	 a_i
	,b_i
	,sub_i
	,uns_i
	,mode_i
	,sh1_i
	,wb_i
	,wh_i
	,r_o
	,sat_o
);

localparam MODEWRAP = 3'd0; // modular result.
localparam MODESAT  = 3'd1; // saturated result.
localparam MODEAVG  = 3'd2; // result halved, rounding toward minus infinity.
localparam MODEABD  = 3'd3; // absolute difference; sub_i must be high.
localparam MODEMIN  = 3'd4; // minimum; sub_i must be high.
localparam MODEMAX  = 3'd5; // maximum; sub_i must be high.
localparam MODEMEQ  = 3'd6; // all ones when equal.
localparam MODEMLT  = 3'd7; // all ones when less than; sub_i must be high.

input wire [32 -1 : 0] a_i;
input wire [32 -1 : 0] b_i;
input wire [2  -1 : 0] sub_i;  // 0/1 means add/subtract, in the low and in the high halfword.
input wire             uns_i;  // 0/1 means signed/unsigned operands.
input wire [3  -1 : 0] mode_i;
input wire [2  -1 : 0] sh1_i;  // 1: a_i shifted left by one; 2: same, saturated.
input wire             wb_i;
input wire             wh_i;

output reg [32 -1 : 0] r_o;   // ### comb-block-reg.
output reg             sat_o; // ### comb-block-reg.

// The value of each element, which v gives at the top byte of the element, at
// each of its bytes.
function automatic bit [4 -1 : 0] bcast;
	input bit [4 -1 : 0] v;
	input bit            wb;
	input bit            wh;
	bcast = (wb ? v : wh ? {v[3], v[3], v[1], v[1]} : {4{v[3]}});
endfunction
// At each byte, the AND over the bytes of its element.
function automatic bit [4 -1 : 0] andel;
	input bit [4 -1 : 0] v;
	input bit            wb;
	input bit            wh;
	andel = (wb ? v : wh ? {{2{v[3] && v[2]}}, {2{v[1] && v[0]}}} : {4{&v}});
endfunction
// The minimum of each element whose sign s is high, else its maximum; top says
// which bytes are the top byte of their element.
function automatic bit [32 -1 : 0] extremum;
	input bit [4 -1 : 0] s;
	input bit [4 -1 : 0] top;
	for (int k = 0; k < 4; ++k)
		extremum[k*8 +: 8] = {(top[k] == s[k]), {7{!s[k]}}};
endfunction

// Of each byte: whether an element starts at it, whether it is the top byte of
// its element, and its subtract, that of its halfword.
wire [4 -1 : 0] start = {wb_i, (wb_i || wh_i), wb_i, 1'b1};
wire [4 -1 : 0] top   = {1'b1, wb_i, (wb_i || wh_i), wb_i};
wire [4 -1 : 0] sub   = {sub_i[1], sub_i[1], sub_i[0], sub_i[0]};

// The bottom bit of each element, and its top bit.
wire [32 -1 : 0] bottomBit = {7'b0, start[3], 7'b0, start[2], 7'b0, start[1], 7'b0, start[0]};
wire [32 -1 : 0] topBit    = {top[3], 7'b0, top[2], 7'b0, top[1], 7'b0, top[0], 7'b0};

// a_i shifted left by one inside each element, whether that overflowed, ie:
// whether the two top bits of the element differ, and what it then saturates
// to.
wire [32 -1 : 0] aSh1   = ({a_i[30:0], 1'b0} & ~bottomBit);
wire [4  -1 : 0] aSgn   = bcast({a_i[31], a_i[23], a_i[15], a_i[7]}, wb_i, wh_i);
wire [4  -1 : 0] sh1Ovf = bcast(
	{(a_i[31] ^ a_i[30]), (a_i[23] ^ a_i[22]), (a_i[15] ^ a_i[14]), (a_i[7] ^ a_i[6])}, wb_i, wh_i);
wire [32 -1 : 0] aSat   = extremum(aSgn, top);

reg [32 -1 : 0] a; // ### comb-block-reg.
always_comb begin
	for (int k = 0; k < 4; ++k)
		a[k*8 +: 8] = (
			(sh1_i == 2'd2) ? (sh1Ovf[k] ? aSat[k*8 +: 8] : aSh1[k*8 +: 8]) :
			(sh1_i == 2'd1) ? aSh1[k*8 +: 8] : a_i[k*8 +: 8]);
end

// The top bit of each element of the operands extended by one bit, which is
// its sign when they are signed.
wire [4 -1 : 0] aExt = ({4{!uns_i}} & bcast({a[31], a[23], a[15], a[7]}, wb_i, wh_i));
wire [4 -1 : 0] bExt = ({4{!uns_i}} & bcast({b_i[31], b_i[23], b_i[15], b_i[7]}, wb_i, wh_i));

// The adder; the carry into the lowest element is the low bit of a sum one bit
// wider, as is that of the adder of the absolute difference below.
reg [36 -1 : 0] addA, addB; // ### comb-block-reg.
always_comb begin
	for (int k = 0; k < 4; ++k) begin
		addA[k*9 +: 8] = a[k*8 +: 8];
		addB[k*9 +: 8] = (b_i[k*8 +: 8] ^ {8{sub[k]}});
	end
	{addA[8],  addB[8]}  = (start[1] ? {2{sub[1]}} : 2'b10);
	{addA[17], addB[17]} = (start[2] ? {2{sub[2]}} : 2'b10);
	{addA[26], addB[26]} = (start[3] ? {2{sub[3]}} : 2'b10);
	{addA[35], addB[35]} = 2'b00;
end
wire [37 -1 : 0] addSum = ({addA, 1'b1} + {addB, sub[0]});

// The low W bits of the sum of each element, and the carry out of each byte,
// that of its element at the top byte of the element.
wire [32 -1 : 0] sum  = {addSum[35:28], addSum[26:19], addSum[17:10], addSum[8:1]};
wire [4  -1 : 0] cOut = {addSum[36], addSum[27], addSum[18], addSum[9]};

// The top bit of the sum of each element: a < b when subtracting, the carry of
// the add or the borrow of the subtract when the operands are unsigned.
wire [4 -1 : 0] sumTop = (aExt ^ bExt ^ sub ^ bcast(cOut, wb_i, wh_i));
wire [4 -1 : 0] lt     = sumTop;
wire [4 -1 : 0] ovf    = (uns_i ? sumTop :
	(sumTop ^ bcast({sum[31], sum[23], sum[15], sum[7]}, wb_i, wh_i))); // out of range.
wire [32 -1 : 0] sumSat = extremum(sumTop, top);

// The sum halved: the sum shifted right by one inside each element, its top
// bit being the top bit of the sum of the element.
wire [32 -1 : 0] sumAvg = (({1'b0, sum[31:1]} & ~topBit) |
	(topBit & {{sumTop[3], 7'b0}, {sumTop[2], 7'b0}, {sumTop[1], 7'b0}, {sumTop[0], 7'b0}}));

// The absolute difference, the difference negated where negative, ie:
// (sum ^ lt) + lt, the second adder taking lt as the carry into each element.
reg [36 -1 : 0] absA, absB; // ### comb-block-reg.
always_comb begin
	for (int k = 0; k < 4; ++k) begin
		absA[k*9 +: 8] = (sum[k*8 +: 8] ^ {8{lt[k]}});
		absB[k*9 +: 8] = 8'd0;
	end
	{absA[8],  absB[8]}  = (start[1] ? {2{lt[1]}} : 2'b10);
	{absA[17], absB[17]} = (start[2] ? {2{lt[2]}} : 2'b10);
	{absA[26], absB[26]} = (start[3] ? {2{lt[3]}} : 2'b10);
	{absA[35], absB[35]} = 2'b00;
end
wire [37 -1 : 0] absSum = ({absA, 1'b1} + {absB, lt[0]});
wire [32 -1 : 0] sumAbs = {absSum[35:28], absSum[26:19], absSum[17:10], absSum[8:1]};

wire [4 -1 : 0] eq = andel(
	{(a_i[31:24] == b_i[31:24]), (a_i[23:16] == b_i[23:16]),
	 (a_i[15:8]  == b_i[15:8]),  (a_i[7:0]   == b_i[7:0])}, wb_i, wh_i);

always_comb begin
	r_o   = sum;
	sat_o = 1'b0;
	case (mode_i)
	MODESAT: begin
		for (int k = 0; k < 4; ++k)
			if (ovf[k])
				r_o[k*8 +: 8] = (uns_i ? {8{!sub[k]}} : sumSat[k*8 +: 8]);
		sat_o = |ovf;
	end
	MODEAVG: r_o = sumAvg;
	MODEABD: r_o = sumAbs;
	MODEMIN:
		for (int k = 0; k < 4; ++k)
			r_o[k*8 +: 8] = (lt[k] ? a_i[k*8 +: 8] : b_i[k*8 +: 8]);
	MODEMAX:
		for (int k = 0; k < 4; ++k)
			r_o[k*8 +: 8] = (lt[k] ? b_i[k*8 +: 8] : a_i[k*8 +: 8]);
	MODEMEQ:
		for (int k = 0; k < 4; ++k)
			r_o[k*8 +: 8] = {8{eq[k]}};
	MODEMLT:
		for (int k = 0; k < 4; ++k)
			r_o[k*8 +: 8] = {8{lt[k]}};
	default: ;
	endcase
	if (sh1_i == 2'd2 && |sh1Ovf)
		sat_o = 1'b1;
end

endmodule

// The shift family, on the elements of a word as for psimd_add: logical and
// arithmetic shift right, optionally rounded, and shift left, optionally
// saturated to the signed or unsigned range. n_i is a magnitude: the
// instructions shifting by a signed amount resolve its sign to right_i ahead of
// this module. One shifter of the word serves every width: in each element,
// the bits which come from another element are those among its n lowest for a
// shift left, and among its n highest for a shift right, where the fill
// replaces them; the bits of an element which a shift left takes out of it are
// its n highest. The rounding bit of each element, ie: the last bit shifted
// out, is added by an adder as the one of psimd_add, as the carry into the
// element.
module psimd_shift (
	 a_i
	,n_i
	,right_i
	,arith_i
	,rnd_i
	,sat_i
	,wb_i
	,wh_i
	,r_o
	,sat_o
);

input wire [32 -1 : 0] a_i;
input wire [8  -1 : 0] n_i;     // 0 to 128.
input wire             right_i; // 0/1 means shift left/right.
input wire             arith_i; // a_i is signed.
input wire             rnd_i;   // Round the shift right to nearest, ties toward plus infinity.
input wire             sat_i;   // Saturate the shift left.
input wire             wb_i;
input wire             wh_i;

output wire [32 -1 : 0] r_o;
output wire             sat_o;

// As in psimd_add; orel is, at each byte, the OR over the bytes of its element.
function automatic bit [4 -1 : 0] bcast;
	input bit [4 -1 : 0] v;
	input bit            wb;
	input bit            wh;
	bcast = (wb ? v : wh ? {v[3], v[3], v[1], v[1]} : {4{v[3]}});
endfunction
function automatic bit [4 -1 : 0] orel;
	input bit [4 -1 : 0] v;
	input bit            wb;
	input bit            wh;
	orel = (wb ? v : wh ? {{2{v[3] || v[2]}}, {2{v[1] || v[0]}}} : {4{|v}});
endfunction

wire [4 -1 : 0] start = {wb_i, (wb_i || wh_i), wb_i, 1'b1};
wire [4 -1 : 0] top   = {1'b1, wb_i, (wb_i || wh_i), wb_i};

wire [32 -1 : 0] bottomBit = {7'b0, start[3], 7'b0, start[2], 7'b0, start[1], 7'b0, start[0]};
wire [32 -1 : 0] topBit    = {top[3], 7'b0, top[2], 7'b0, top[1], 7'b0, top[0], 7'b0};

// Of each bit, whether it is among the n lowest of its element, and among its
// n highest, ie: of each width, the bits whose index is below n, and their
// mirror.
wire nGe8  = |n_i[7:3];
wire nGe16 = |n_i[7:4];
wire nGe32 = |n_i[7:5];
reg [8  -1 : 0] low8, high8;   // ### comb-block-reg.
reg [16 -1 : 0] low16, high16; // ### comb-block-reg.
reg [32 -1 : 0] low32, high32; // ### comb-block-reg.
always_comb begin
	for (int j = 0; j < 8; ++j) begin
		low8[j]      = (nGe8 || (n_i[2:0] > j));
		high8[7 - j] = low8[j];
	end
	for (int j = 0; j < 16; ++j) begin
		low16[j]       = (nGe16 || (n_i[3:0] > j));
		high16[15 - j] = low16[j];
	end
	for (int j = 0; j < 32; ++j) begin
		low32[j]       = (nGe32 || (n_i[4:0] > j));
		high32[31 - j] = low32[j];
	end
end
wire [32 -1 : 0] lowMask  = (wb_i ? {4{low8}}  : wh_i ? {2{low16}}  : low32);
wire [32 -1 : 0] highMask = (wb_i ? {4{high8}} : wh_i ? {2{high16}} : high32);

wire nGtW = (wb_i ? (n_i > 8) : wh_i ? (n_i > 16) : (n_i > 32));

wire [4 -1 : 0] sgn  = bcast({a_i[31], a_i[23], a_i[15], a_i[7]}, wb_i, wh_i);
wire [4 -1 : 0] fill = ({4{arith_i}} & sgn);

// The shift left; it overflows an element when the bits which it takes out of
// the element differ from its sign, or are not null when unsigned: its n
// highest bits, of its value, else of its value xored with itself shifted left
// by one.
wire [32 -1 : 0] shl     = (nGe32 ? 32'd0 : (a_i << n_i[4:0]));
wire [32 -1 : 0] aSh1    = ({a_i[30:0], 1'b0} & ~bottomBit);
wire [32 -1 : 0] lOut    = ((arith_i ? (a_i ^ aSh1) : a_i) & highMask);
wire [4  -1 : 0] lOvf    = orel({|lOut[31:24], |lOut[23:16], |lOut[15:8], |lOut[7:0]}, wb_i, wh_i);
reg  [32 -1 : 0] lRes; // ### comb-block-reg.
always_comb begin
	for (int k = 0; k < 4; ++k)
		lRes[k*8 +: 8] = ((sat_i && lOvf[k]) ?
			(arith_i ? {(top[k] == sgn[k]), {7{!sgn[k]}}} : 8'hff) :
			(shl[k*8 +: 8] & ~lowMask[k*8 +: 8]));
end

// The shift right, and its rounding bit: bit (n-1) of each element, the fill
// when n exceeds the width, added as the carry into the element.
wire [32 -1 : 0] shr      = (nGe32 ? 32'd0 : (a_i >> n_i[4:0]));
wire [32 -1 : 0] fillBits = {{8{fill[3]}}, {8{fill[2]}}, {8{fill[1]}}, {8{fill[0]}}};
wire [32 -1 : 0] rShift   = ((shr & ~highMask) | (fillBits & highMask));
wire [32 -1 : 0] rndBit   = (lowMask & ~({1'b0, lowMask[31:1]} & ~topBit));
wire [32 -1 : 0] rndAnd   = (a_i & rndBit);
wire [4  -1 : 0] rndCin   = ({4{rnd_i}} & (nGtW ? fill :
	orel({|rndAnd[31:24], |rndAnd[23:16], |rndAnd[15:8], |rndAnd[7:0]}, wb_i, wh_i)));
reg [36 -1 : 0] rndA, rndB; // ### comb-block-reg.
always_comb begin
	for (int k = 0; k < 4; ++k) begin
		rndA[k*9 +: 8] = rShift[k*8 +: 8];
		rndB[k*9 +: 8] = 8'd0;
	end
	{rndA[8],  rndB[8]}  = (start[1] ? {2{rndCin[1]}} : 2'b10);
	{rndA[17], rndB[17]} = (start[2] ? {2{rndCin[2]}} : 2'b10);
	{rndA[26], rndB[26]} = (start[3] ? {2{rndCin[3]}} : 2'b10);
	{rndA[35], rndB[35]} = 2'b00;
end
wire [37 -1 : 0] rndSum = ({rndA, 1'b1} + {rndB, rndCin[0]});
wire [32 -1 : 0] rRes   = {rndSum[35:28], rndSum[26:19], rndSum[17:10], rndSum[8:1]};

assign r_o   = (right_i ? rRes : lRes);
assign sat_o = (!right_i && sat_i && |lOvf);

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

// The decode of an instruction into the control word which psimd computes from.
// It is done at iD (psimd.pu.sv), as the operation of zbb is decoded, rather
// than by the unit from the fields of the instruction which it captures: the
// controls of the unit are then registers, and the decode is off its
// register-to-register paths. fld_i is {maj, insn[31:25], insn[14:12],
// insn[24:20], insn[19:15]}, maj being the major opcode, 0: OP-32,
// 1: OP-IMM-32, 2: OP, 3: OP-IMM; ctl_o is the control word, whose fields psimd
// unpacks in the same order.
module psimd_dec (
	 fld_i
	,ctl_o
);

localparam PSIMDFLDBITSZ = 22;
localparam PSIMDCTLBITSZ = 88; // As in psimd.

input wire [PSIMDFLDBITSZ -1 : 0] fld_i;

output wire [PSIMDCTLBITSZ -1 : 0] ctl_o;

wire [2 -1 : 0] maj = fld_i[21:20];
wire [7 -1 : 0] f7  = fld_i[19:13]; // insn[31:25].
wire [3 -1 : 0] f3  = fld_i[12:10]; // insn[14:12].
wire [5 -1 : 0] i5  = fld_i[9:5];   // insn[24:20].
wire [5 -1 : 0] r1  = fld_i[4:0];   // insn[19:15].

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

// The crossed forms subtract in one halfword and add in the other.
wire elSub0 = (isCross ? !wf[1] : elSub);
wire elSub1 = (isCross ?  wf[1] : elSub);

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

// Whether the shift is right, when the amount is not signed (isShSgn), which
// gives it otherwise with its sign.
wire shRightImm = (isShR || isShRRnd);
wire shArith    = (isShSgn ? f3b[2] : (isShLSat || isShRRnd || (isShR && f3b[2])));
wire shRnd      = (isShSgn ? f3b[0] : isShRRnd);
wire shSat      = (isShSgn || isShLSat);

// ---- Clip family ----

// OP-IMM-32 funct3 100 with an immediate: f 110 psati, 010 pusati.
wire isClip = (isImmForm && f3 == 3'b100 && (f3b == 3'b110 || f3b == 3'b010));
wire clUns  = !f3b[2];

// ---- Unary operations ----

// OP-IMM-32 funct3 010 f 110, selected by insn[24:20] as the unary operations of
// Zbb are: 00100 sign-extend the low byte of each halfword (psext.h.b), 00111
// saturating absolute value.
wire isSextB = (isUnaryF && i5 == 5'b00100);
wire isSAbs  = (isUnaryF && i5 == 5'b00111);

// ---- Reductions ----

// OP-IMM-32 funct3 100 with a register second source: f 001 predsum, 011 predsumu.
wire isRedSum = (isScalar2 && f3 == 3'b100 && f3b[0]);
wire redUns   = f3b[1];

// ---- Pair operations ----

// OP-32 funct3 100: f4[2] and f4[1] say odd for rs1 and for rs2.
wire prAOdd = f4[2];
wire prBOdd = f4[1];

// ---- Load immediate ----

// OP-IMM-32 funct3 010 with an immediate: f 011 pli, f 111 plui.
wire isPli  = (isImmForm && f3 == 3'b010 && f3b == 3'b011);
wire isPlui = (isImmForm && f3 == 3'b010 && f3b == 3'b111);

// ---- Scalar instructions of OP and OP-IMM ----

wire isPack = isOp;
wire isRev  = (isOpImm && f3 == 3'b101);
wire isAbs  = (isOpImm && f3 == 3'b001 && i5 == 5'b00111);
wire isCls  = (isOpImm && f3 == 3'b001 && i5 == 5'b00011);

// ---- Multiplies ----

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

wire mulByA = (mulClsB2 || mulCls4);
wire mulByB = (mulClsHB || mulClsB2 || mulCls4);
wire mulLoU = (mulClsW || mulClsWH); // the low halfword of a word is unsigned.

// The operands of the multiplies as mulElem of psimd takes them, where they are
// not constant: of each, the halfword, whether a byte of it and which, and
// whether signed.
wire mulA0Lane = (mulClsH1 && mulX);
wire mulA0Byte = (mulClsB2 && mulX);
wire mulA0Sgn  = (mulSa && !mulLoU);
wire mulB0Lane = ((mulClsWH && mulY) || (mulClsH1 && mulY) || mulCross);
wire mulB0Byte = ((mulClsHB && mulY) || (mulClsB2 && mulY));
wire mulB0Sgn  = (mulSb && !mulClsW);
wire mulB1Lane = (mulClsWH && mulY);
wire mulA2Sgn  = (mulSa && !mulClsW);
wire mulA3Byte = ((mulClsB2 && mulX) || mulCls4);
wire mulB3Lane = !mulCross;
wire mulB3Byte = ((mulClsHB && mulY) || (mulClsB2 && mulY) || mulCls4);

// What is made of the products: the rounding constant of a result per halfword,
// 0x4000 for Q15, else 0x8000; the terms of the sum, and the result, from
// selects which are one-hot, the first which holds in the order of psimd.
wire mulRnd14  = (wf[1] &&  (mulQ || mulQ2));
wire mulRnd15  = (wf[1] && !(mulQ || mulQ2));
wire mulT0WH   = (!mulClsW && mulClsWH);
wire mulT0Q2   = (!mulClsW && !mulClsWH && mulQ2);
wire mulT0P    = (!mulClsW && !mulClsWH && !mulQ2);
wire mulT1En   = (mulClsW || mulClsWH || mulCls4);
wire mulT2En   = (mulClsW || mulCls4);
wire mulSub    = (mulSubs && !wf[1]);
wire mulT3C14  = (mulClsW && wf[1] &&  mulQ);
wire mulT3C15  = (mulClsW && wf[1] && !mulQ);
wire mulDSatEn = (mulSubs && wf[1]);
wire mulRLn    = (!mulClsW && mulClsLn);
wire mulRHB    = (!mulClsW && !mulClsLn && mulClsHB);
wire mulRH1    = (!mulClsW && !mulClsLn && !mulClsHB && mulClsH1);
wire mulRB2    = (!mulClsW && !mulClsLn && !mulClsHB && !mulClsH1 && mulClsB2);
wire mulRElse  = !(mulClsW || mulClsLn || mulClsHB || mulClsH1 || mulClsB2);

// ---- Result ----

// The family which gives the result, one-hot: the first of these which the
// instruction is; none for an encoding which is none of them.
reg selMul, selAbdSum, selElem, selShift, selClip, selSAbs, selSextB; // ### comb-block-reg.
reg selRedSum, selPair, selPli, selPack, selRev, selAbs, selCls;      // ### comb-block-reg.
always_comb begin
	{selMul, selAbdSum, selElem, selShift, selClip, selSAbs, selSextB,
	 selRedSum, selPair, selPli, selPack, selRev, selAbs, selCls} = 14'd0;
	if      (isMul)           selMul    = 1'b1;
	else if (isAbdSum)        selAbdSum = 1'b1;
	else if (isElem)          selElem   = 1'b1;
	else if (isShift)         selShift  = 1'b1;
	else if (isClip)          selClip   = 1'b1;
	else if (isSAbs)          selSAbs   = 1'b1;
	else if (isSextB)         selSextB  = 1'b1;
	else if (isRedSum)        selRedSum = 1'b1;
	else if (isPairF)         selPair   = 1'b1;
	else if (isPli || isPlui) selPli    = 1'b1;
	else if (isPack)          selPack   = 1'b1;
	else if (isRev)           selRev    = 1'b1;
	else if (isAbs)           selAbs    = 1'b1;
	else if (isCls)           selCls    = 1'b1;
end

assign ctl_o = {
	selMul, selAbdSum, selElem, selShift, selClip, selSAbs, selSextB,
	selRedSum, selPair, selPli, selPack, selRev, selAbs, selCls,
	wB, wH, uimm,
	elSub1, elSub0, elUns, elMode, elSh1, isCross, isAddS,
	isShSgn, b27, shRightImm, shArith, shRnd, shSat,
	clUns, redUns, prAOdd, prBOdd,
	isPlui, wf, i5, r1,
	mulByA, mulByB, mulCls4, mulSa, mulSb,
	mulA0Lane, mulA0Byte, mulA0Sgn, mulB0Lane, mulB0Byte, mulB0Sgn,
	mulB1Lane, mulA2Sgn, mulA3Byte, mulB3Lane, mulB3Byte,
	mulQ, mulClsW, mulRnd14, mulRnd15, mulT0WH, mulT0Q2, mulT0P, mulT1En, mulT2En,
	mulSub, mulT3C14, mulT3C15, mulDSatEn, mulRLn, mulRHB, mulRH1, mulRB2, mulRElse};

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

	,ostb_i
	,ordy_o

	,busy_o
);

`include "lib/clog2.sv"

parameter WORDBITSZ = 32; // Only 32 is supported.
parameter GPRCNT    = 32;

localparam CLOG2GPRCNT = clog2(GPRCNT);

// The control word within args_i, decoded at iD by psimd_dec.
localparam PSIMDCTLBITSZ = 88;

input wire rst_i;

input wire clk_i;

input wire stb_i;

// bits[...+PSIMDCTLBITSZ-1 : ...] = control word,
// bits[((WORDBITSZ*2)+CLOG2GPRCNT)-1 : WORDBITSZ*2] = destination gpr id,
// bits[(WORDBITSZ*2)-1 : WORDBITSZ] = rs1, bits[WORDBITSZ-1 : 0] = rs2.
input wire [(((WORDBITSZ*2)+CLOG2GPRCNT)+PSIMDCTLBITSZ) -1 : 0] args_i;

// The result at the head of the result fifo, the id of the gpr to which it is
// to be stored, and whether it saturated, which accumulates into the vxsat csr.
output wire [WORDBITSZ -1 : 0] rslt_o;

output wire [CLOG2GPRCNT -1 : 0] gprid_o;

output wire sat_o;

// High when another P instruction can be accepted.
output reg rdy_o;

// Result handshake. ordy_o is high while a completed result sits at the head of
// the result fifo, and ostb_i retires it. It is kept separate from rdy_o, which
// means "another P instruction can be accepted", not "the unit is idle".
input wire ostb_i;

output wire ordy_o;

// High while a P instruction accepted is not yet retired.
output reg busy_o;

// P instructions with pipelined acceptance, as the multiplies of imul and clmul
// are: a new one is captured while those before it are still in flight. The
// capture registers are the first stage, from which every instruction but the
// multiplies computes its result, pushed into the result fifo on the clockedge
// which follows the accept; a multiply registers its products there instead,
// with its gpr id and what is made of them, the second stage, and its result is
// pushed on the clockedge after. The instruction accepted right after a
// multiply would push on the same clockedge as it, which is why none is: rdy_o
// falls for the cycle which follows the accept of a multiply. Results queue in
// the result fifo in the order in which the instructions were accepted, which
// insures that a completed result is not overwritten while the WriteBack
// arbiter has not yet granted it; what tracks whether a stage holds an
// instruction is a valid bit each.

// rdy_o is a register, hence the accept is the same (rdy_o && stb_i) product it
// already was.
wire accept_w = (rdy_o && stb_i);

// The capture registers. They load on every clockedge, as only the clockedge
// which follows the accept reads them, hence the accept, a product of the
// issue-stall cone through stb_i, does not clock their flip-flops.
reg [PSIMDCTLBITSZ -1 : 0] ctlSlot;
reg [CLOG2GPRCNT   -1 : 0] gpridSlot;
reg [WORDBITSZ     -1 : 0] rs1Slot;
reg [WORDBITSZ     -1 : 0] rs2Slot;

always_ff @(posedge clk_i)
	{ctlSlot, gpridSlot, rs1Slot, rs2Slot} <= args_i;

// High when the capture registers hold an instruction, accepted on the last
// clockedge.
reg vld_r;

wire [WORDBITSZ -1 : 0] rs1 = rs1Slot;
wire [WORDBITSZ -1 : 0] rs2 = rs2Slot;

// The fields of the control word, in the order of psimd_dec, which says what
// each one is:
// - the family which gives the result, one-hot;
// - wB and wH, the width of the elements, as psimd_add takes it, and uimm, the
//   immediate of the immediate forms;
// - the controls of the add/subtract family, of the shift family, of the clips,
//   the reductions and the pair operations, and the fields of pli and plui;
// - the operands of the multiplies, and what is made of their products, which
//   feeds the registers of the second stage, named as it is without the
//   trailing underscore.
wire selMul, selAbdSum, selElem, selShift, selClip, selSAbs, selSextB;
wire selRedSum, selPair, selPli, selPack, selRev, selAbs, selCls;
wire            wB, wH;
wire [5 -1 : 0] uimm;
wire            elSub1, elSub0, elUns;
wire [3 -1 : 0] elMode;
wire [2 -1 : 0] elSh1;
wire            isCross, isAddS;
wire            isShSgn, b27, shRightImm, shArith, shRnd, shSat;
wire            clUns, redUns, prAOdd, prBOdd;
wire            isPlui;
wire [2 -1 : 0] wf;
wire [5 -1 : 0] i5, r1;
wire mulByA, mulByB, mulCls4, mulSa, mulSb;
wire mulA0Lane, mulA0Byte, mulA0Sgn, mulB0Lane, mulB0Byte, mulB0Sgn;
wire mulB1Lane, mulA2Sgn, mulA3Byte, mulB3Lane, mulB3Byte;
wire mulQ_, mulClsW_, mulRnd14_, mulRnd15_, mulT0WH_, mulT0Q2_, mulT0P_, mulT1En_, mulT2En_;
wire mulSub_, mulT3C14_, mulT3C15_, mulDSatEn_, mulRLn_, mulRHB_, mulRH1_, mulRB2_, mulRElse_;
assign {
	selMul, selAbdSum, selElem, selShift, selClip, selSAbs, selSextB,
	selRedSum, selPair, selPli, selPack, selRev, selAbs, selCls,
	wB, wH, uimm,
	elSub1, elSub0, elUns, elMode, elSh1, isCross, isAddS,
	isShSgn, b27, shRightImm, shArith, shRnd, shSat,
	clUns, redUns, prAOdd, prBOdd,
	isPlui, wf, i5, r1,
	mulByA, mulByB, mulCls4, mulSa, mulSb,
	mulA0Lane, mulA0Byte, mulA0Sgn, mulB0Lane, mulB0Byte, mulB0Sgn,
	mulB1Lane, mulA2Sgn, mulA3Byte, mulB3Lane, mulB3Byte,
	mulQ_, mulClsW_, mulRnd14_, mulRnd15_, mulT0WH_, mulT0Q2_, mulT0P_, mulT1En_, mulT2En_, mulSub_,
	mulT3C14_, mulT3C15_, mulDSatEn_, mulRLn_, mulRHB_, mulRH1_, mulRB2_, mulRElse_} = ctlSlot;

// ---- Add/subtract family ----

// The second operand: the second source, or its lowest element replicated, or its
// halfwords swapped.
wire [WORDBITSZ -1 : 0] elB = (
	isCross ? {rs2[15:0], rs2[31:16]} :
	isAddS  ? (wB ? {4{rs2[7:0]}} : {2{rs2[15:0]}}) :
	          rs2);

wire [WORDBITSZ -1 : 0] elRes;
wire                    elSat;

psimd_add elem (
	 .a_i    (rs1)
	,.b_i    (elB)
	,.sub_i  ({elSub1, elSub0})
	,.uns_i  (elUns)
	,.mode_i (elMode)
	,.sh1_i  (elSh1)
	,.wb_i   (wB)
	,.wh_i   (wH)

	,.r_o   (elRes)
	,.sat_o (elSat)
);

// pabdsumu.b, from the absolute differences of the bytes.
wire [WORDBITSZ -1 : 0] abdSumRes = {{(WORDBITSZ-10){1'b0}},
	(({2'b00, elRes[7:0]} + {2'b00, elRes[15:8]}) + ({2'b00, elRes[23:16]} + {2'b00, elRes[31:24]}))};

// ---- Shift family ----

// The amount: the magnitude of a signed amount, whose sign says whether the shift
// is right, else the low bits of rs2 or the immediate.
wire [8 -1 : 0] shSgnAmt = rs2[7:0];
wire [8 -1 : 0] shN = (
	isShSgn ? (shSgnAmt[7] ? (8'd0 - shSgnAmt) : shSgnAmt) :
	b27     ? {3'b000, rs2[4:0]} :
	          {3'b000, uimm});
wire shRight = (isShSgn ? shSgnAmt[7] : shRightImm);

wire [WORDBITSZ -1 : 0] shRes;
wire                    shSatRes;

psimd_shift shift (
	 .a_i     (rs1)
	,.n_i     (shN)
	,.right_i (shRight)
	,.arith_i (shArith)
	,.rnd_i   (shRnd)
	,.sat_i   (shSat)
	,.wb_i    (wB)
	,.wh_i    (wH)

	,.r_o   (shRes)
	,.sat_o (shSatRes)
);

// ---- Clip family ----

wire [WORDBITSZ -1 : 0] clH16, clW32;
wire [2 -1 : 0] clH16Sat;
wire            clW32Sat;

genvar gen_idx;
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

// psext.h.b sign-extends the low byte of each halfword; the other is the
// saturating absolute value.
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

// The sum of the elements of rs1, sign- or zero-extended, added to rs2. The elements
// are extended by enough bits for the top bit of their sum to be its sign, which is
// null when they are unsigned.
wire [11 -1 : 0] redB = (
	({{3{!redUns && rs1[7]}},  rs1[7:0]}   + {{3{!redUns && rs1[15]}}, rs1[15:8]}) +
	({{3{!redUns && rs1[23]}}, rs1[23:16]} + {{3{!redUns && rs1[31]}}, rs1[31:24]}));
wire [18 -1 : 0] redH = (
	{{2{!redUns && rs1[15]}}, rs1[15:0]} + {{2{!redUns && rs1[31]}}, rs1[31:16]});
wire [WORDBITSZ -1 : 0] redRes = (rs2 + (wB ?
	{{(WORDBITSZ-11){redB[10]}}, redB} :
	{{(WORDBITSZ-18){redH[17]}}, redH}));

// ---- Pair operations ----

// The even or odd elements of rs1 into the even elements of the result, those of
// rs2 into its odd elements.
wire [WORDBITSZ -1 : 0] prRes = (wB ?
	{(prBOdd ? rs2[31:24] : rs2[23:16]), (prAOdd ? rs1[31:24] : rs1[23:16]),
	 (prBOdd ? rs2[15:8]  : rs2[7:0]),   (prAOdd ? rs1[15:8]  : rs1[7:0])} :
	{(prBOdd ? rs2[31:16] : rs2[15:0]),  (prAOdd ? rs1[31:16] : rs1[15:0])});

// ---- Load immediate ----

// pli and plui hold their immediate in insn[24:15].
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

wire signed [17 -1 : 0] mulA0 = mulElem(rs1, mulA0Lane, mulByA, mulA0Byte, mulA0Sgn);
wire signed [17 -1 : 0] mulB0 = mulElem(rs2, mulB0Lane, mulByB, mulB0Byte, mulB0Sgn);
wire signed [17 -1 : 0] mulA1 = mulElem(rs1, !mulCls4, mulCls4, 1'b1, mulSa);
wire signed [17 -1 : 0] mulB1 = mulElem(rs2, mulB1Lane, mulCls4, 1'b1, mulB0Sgn);
wire signed [17 -1 : 0] mulA2 = mulElem(rs1, mulCls4, mulCls4, 1'b0, mulA2Sgn);
wire signed [17 -1 : 0] mulB2 = mulElem(rs2, 1'b1, mulCls4, 1'b0, mulSb);
wire signed [17 -1 : 0] mulA3 = mulElem(rs1, 1'b1, mulByA, mulA3Byte, mulSa);
wire signed [17 -1 : 0] mulB3 = mulElem(rs2, mulB3Lane, mulByB, mulB3Byte, mulSb);

wire signed [34 -1 : 0] mulM0 = (mulA0 * mulB0);
wire signed [34 -1 : 0] mulM1 = (mulA1 * mulB1);
wire signed [34 -1 : 0] mulM2 = (mulA2 * mulB2);
wire signed [34 -1 : 0] mulM3 = (mulA3 * mulB3);

// The second stage, which holds a multiply: its products, its gpr id and what
// is made of the products. It loads on every clockedge, as the capture
// registers do, and mulVld_r says whether it holds a multiply.
reg signed [34 -1 : 0] mulP0;
reg signed [34 -1 : 0] mulP1;
reg signed [34 -1 : 0] mulP2;
reg signed [34 -1 : 0] mulP3;
reg [CLOG2GPRCNT -1 : 0] mulGprid;
reg mulQ, mulClsW, mulRnd14, mulRnd15, mulT0WH, mulT0Q2, mulT0P, mulT1En, mulT2En;
reg mulSub, mulT3C14, mulT3C15, mulDSatEn, mulRLn, mulRHB, mulRH1, mulRB2, mulRElse;
reg mulVld_r;

always_ff @(posedge clk_i) begin
	mulP0    <= mulM0;
	mulP1    <= mulM1;
	mulP2    <= mulM2;
	mulP3    <= mulM3;
	mulGprid <= gpridSlot;
	{mulQ, mulClsW, mulRnd14, mulRnd15, mulT0WH, mulT0Q2, mulT0P, mulT1En, mulT2En,
	 mulSub, mulT3C14, mulT3C15, mulDSatEn, mulRLn, mulRHB, mulRH1, mulRB2, mulRElse} <=
	{mulQ_, mulClsW_, mulRnd14_, mulRnd15_, mulT0WH_, mulT0Q2_, mulT0P_, mulT1En_, mulT2En_,
	 mulSub_, mulT3C14_, mulT3C15_, mulDSatEn_, mulRLn_, mulRHB_, mulRH1_, mulRB2_, mulRElse_};
end

// A result per halfword: bits 31 to 16 of each product, rounded when insn[26]; for
// Q15, bits 30 to 15, and 0x7fff when that does not hold the product, which is only
// for the product of the two most negative values.
wire [34 -1 : 0] mulRndLn = {18'h0, mulRnd15, mulRnd14, 14'h0};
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
	({48{mulClsW}} & {mulP3[31:0], mulP0[31:16]}) |
	({48{mulT0WH}} & {{30{mulP0[33]}}, mulP0[33:16]}) |
	({48{mulT0Q2}} & {{29{mulQ0[33]}}, mulQ0[33:15]}) |
	({48{mulT0P}}  & {{14{mulP0[33]}}, mulP0}));
wire [48 -1 : 0] mulT1 = ({48{mulT1En}} & {{14{mulP1[33]}}, mulP1});
wire [48 -1 : 0] mulT2 = ({48{mulT2En}} & {{14{mulP2[33]}}, mulP2});
wire [48 -1 : 0] mulT3 = (
	{32'h0, mulT3C15, mulT3C14, 14'h0} |
	({48{mulT0Q2}} & {{29{mulQ3[33]}}, mulQ3[33:15]}) |
	({48{mulT0P}}  & ({{14{mulP3[33]}}, mulP3} ^ {48{mulSub}})));
wire [48 -1 : 0] mulS = (mulT0 + mulT1 + mulT2 + mulT3 + {47'h0, mulSub});

// Q31 holds all but the product of the two most negative values; the sum of two
// products of halfwords all but twice that same product (pm2sadd).
wire mulWSat = (mulQ && mulS[47] != mulS[46]);
wire mulDSat = (mulDSatEn && mulS[32] != mulS[31]);

wire [WORDBITSZ -1 : 0] mulRes = (
	({WORDBITSZ{mulClsW}}  & (mulQ ? (mulWSat ? 32'h7fffffff : mulS[46:15]) : mulS[47:16])) |
	({WORDBITSZ{mulRLn}}   & {mulLn3, mulLn0}) |
	({WORDBITSZ{mulRHB}}   & {mulP3[23:8], mulP0[23:8]}) |
	({WORDBITSZ{mulRH1}}   & mulP0[31:0]) |
	({WORDBITSZ{mulRB2}}   & {mulP3[15:0], mulP0[15:0]}) |
	({WORDBITSZ{mulRElse}} & (mulDSat ? 32'h7fffffff : mulS[31:0])));
wire mulSat = (
	(mulClsW && mulWSat) || (mulRLn && mulQ && (mulQ0Sat || mulQ3Sat)) || (mulRElse && mulDSat));

// ---- Result ----

// The result of the instruction in the first stage, but for a multiply, whose
// result is that of the second stage.
wire [WORDBITSZ -1 : 0] psimdRes = (
	({WORDBITSZ{selAbdSum}} & abdSumRes) |
	({WORDBITSZ{selElem}}   & elRes) |
	({WORDBITSZ{selShift}}  & shRes) |
	({WORDBITSZ{selClip}}   & clRes) |
	({WORDBITSZ{selSAbs}}   & sabsRes) |
	({WORDBITSZ{selSextB}}  & sextRes) |
	({WORDBITSZ{selRedSum}} & redRes) |
	({WORDBITSZ{selPair}}   & prRes) |
	({WORDBITSZ{selPli}}    & pliRes) |
	({WORDBITSZ{selPack}}   & {rs2[15:0], rs1[15:0]}) |
	({WORDBITSZ{selRev}}    & reverseBits(rs1)) |
	({WORDBITSZ{selAbs}}    & (rs1[WORDBITSZ-1] ? ({WORDBITSZ{1'b0}} - rs1) : rs1)) |
	({WORDBITSZ{selCls}}    & countLeadingSigns(rs1)));
wire psimdSat = (
	(selElem && elSat) || (selShift && shSatRes) || (selClip && clSat) || (selSAbs && sabsSat));

// Result fifo. One deeper than the pipe, as for imul, is what the acceptance
// rule needs, rounded up to the power of 2 which fifo_fwft wants: at most
// PSIMDFIFODEPTH instructions are accepted-and-unretired at once, and every one
// of them can be a fifo entry once the pipe drains, ie: the fifo can fill but
// never overflow.
localparam PSIMDPPLNSTAGES     = 2;
localparam PSIMDFIFODEPTH      = (1 << clog2(PSIMDPPLNSTAGES + 1));
localparam CLOG2PSIMDFIFODEPTH = clog2(PSIMDFIFODEPTH);

// A multiply pushes from the second stage, any other instruction from the first;
// never both on the same clockedge, as nothing is accepted on the clockedge
// which follows the accept of a multiply.
wire fifoPush_w = (mulVld_r || (vld_r && !selMul));
wire fifoPop_w  = (ordy_o && ostb_i);

wire [((WORDBITSZ +1) +CLOG2GPRCNT) -1 : 0] fifoData_w = (mulVld_r ?
	{mulRes, mulSat, mulGprid} : {psimdRes, psimdSat, gpridSlot});

// Instructions accepted and not yet retired, ie: in the stages plus queued in the
// fifo; keeping it at or below PSIMDFIFODEPTH is what insures the fifo cannot
// overflow, hence it is what rdy_o is derived from.
reg [(CLOG2PSIMDFIFODEPTH +1) -1 : 0] usage_r;

// Feeds usage_r, and with it rdy_o and busy_o, on the next clockedge.
wire [(CLOG2PSIMDFIFODEPTH +1) -1 : 0] usage_i =
	((accept_w == fifoPop_w) ? usage_r :
		(accept_w ? (usage_r + 1'b1) : (usage_r - 1'b1)));

// High when what is accepted is a multiply: selMul is the first field of the
// control word, ie: the highest bit of args_i.
wire acceptMul_w = (accept_w && args_i[(((WORDBITSZ*2)+CLOG2GPRCNT)+PSIMDCTLBITSZ)-1]);

wire fifoEmpty_w;
wire fifoFull_w;

// The result fifo is a fwft fifo: its data_o presents the head combinationally
// off its registered indices, which is what the WriteBack arbiter's same-cycle
// grant needs, as for imul and clmul.
fifo_fwft #(
	 .WIDTH ((WORDBITSZ +1) +CLOG2GPRCNT)
	,.DEPTH (PSIMDFIFODEPTH)
) rsltfifo (
	 .rst_i      (rst_i)
	,.clk_push_i (clk_i)
	,.push_i     (fifoPush_w)
	,.data_i     (fifoData_w)
	,.full_o     (fifoFull_w)
	,.clk_pop_i  (clk_i)
	,.pop_i      (fifoPop_w)
	,.data_o     ({rslt_o, sat_o, gprid_o})
	,.empty_o    (fifoEmpty_w)
);

// A function of the fifo's registered indices alone; like rdy_o and busy_o, it
// reads neither stb_i nor ostb_i combinationally, which is what insures no
// combinational loop back through iD_stalled, nor through excTriggered.
assign ordy_o = !fifoEmpty_w;

always_ff @(posedge clk_i) begin
	if (rst_i) begin
		rdy_o    <= 1;
		busy_o   <= 0;
		vld_r    <= 0;
		mulVld_r <= 0;
		usage_r  <= 0;
	end else begin
		vld_r    <= accept_w;
		mulVld_r <= (vld_r && selMul);
		usage_r  <= usage_i;
		// Set from the credit count the next cycle will see, hence exact and yet
		// a single register on the issue-stall cone. rdy_o falls when accepting
		// one more instruction could overflow the result fifo, and for the cycle
		// which follows the accept of a multiply; busy_o is high while one is
		// accepted and not yet retired.
		rdy_o  <= ((usage_i != PSIMDFIFODEPTH) && !acceptMul_w);
		busy_o <= (usage_i != 0);
	end
end

`ifdef SIMULATION_MONITOR
// As in clmul: a push while full is silently refused by the fifo (its write-enable
// gates on full_o), dropping a completed result, whose gpr is then never unlocked
// by the WriteBack; a retirement strobed with no result held would mean oppsimd
// granted a retirement to an instance it was not presenting, ie: results retiring
// out of the order they were dispatched in. An instruction accepted on the
// clockedge which follows the accept of a multiply would push on the same
// clockedge as it, dropping one of the two. Each is reported once, as the
// condition that caused it repeats for as long as it lasts.
reg fifoOvfl_r;
reg fifoUndf_r;
reg pushTwice_r;
always_ff @(posedge clk_i) begin
	if (rst_i) begin
		fifoOvfl_r  <= 1'b0;
		fifoUndf_r  <= 1'b0;
		pushTwice_r <= 1'b0;
	end else begin
		if (fifoPush_w && fifoFull_w && !fifoOvfl_r) begin
			fifoOvfl_r <= 1'b1;
			$display("%m: error: result fifo overflow: a P result was dropped");
			$fflush();
		end
		if (ostb_i && !ordy_o && !fifoUndf_r) begin
			fifoUndf_r <= 1'b1;
			$display("%m: error: retirement strobed with no result held");
			$fflush();
		end
		if (mulVld_r && vld_r && !pushTwice_r) begin
			pushTwice_r <= 1'b1;
			$display("%m: error: an instruction was accepted right after a multiply");
			$fflush();
		end
	end
end
`endif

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

localparam PSIMDCTLBITSZ = 88; // As in psimd.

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

wire [WORDBITSZ -1 : 0] data_w [INSTCNT -1 : 0];
assign rslt_o = data_w[_rdidx[CLOG2INSTCNT -1 : 0]];

wire [CLOG2GPRCNT -1 : 0] gprid_w [INSTCNT -1 : 0];
assign gprid_o = gprid_w[_rdidx[CLOG2INSTCNT -1 : 0]];

wire [INSTCNT -1 : 0] sat_w;
assign sat_o = sat_w[_rdidx[CLOG2INSTCNT -1 : 0]];

wire [INSTCNT -1 : 0] rdy_w;

// Each psimd instance pipelines acceptance and queues its completed results, as
// clmul's do, hence backpressure is per-instance and there is nothing left for
// the wrapper to cap: rdy_w[] means "this instance can accept another P
// instruction", ordy_w[] "this instance has a completed result to retire", and
// busy_w[] "this instance holds an instruction accepted and not yet retired".
// wridx/rdidx keep their width and their strict rotation, which is what insures
// results retire in the order they were dispatched: instance i takes every P
// instruction whose wridx is i modulo INSTCNT, each instance's fifo is in
// order, and rdidx walks the same rotation. rdy_o must therefore not skip a busy
// instance for a free one. The counters are rotation-only: at full occupancy
// their difference wraps to exactly 0, ie: it aliases empty and must never be
// re-read as an occupancy.
wire [INSTCNT -1 : 0] ordy_w;

wire [INSTCNT -1 : 0] busy_w;

assign rdy_o = rdy_w[_wridx[CLOG2INSTCNT -1 : 0]];

assign ordy_o = ordy_w[_rdidx[CLOG2INSTCNT -1 : 0]];

assign busy_o = (|busy_w);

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

	// Retirement is routed to the instance rdidx points at, mirroring the
	// dispatch fanout above.
	,.ostb_i (ostb_i && (_rdidx[CLOG2INSTCNT -1 : 0] == gen_psimd_idx))
	,.ordy_o (ordy_w[gen_psimd_idx])

	,.busy_o (busy_w[gen_psimd_idx])
);
end endgenerate

endmodule
