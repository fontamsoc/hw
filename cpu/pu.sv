// SPDX-License-Identifier: GPL-2.0-only
// (c) William Fonkou Tambe

// Features:
//
// PURV32M
// 	RV32 "M" standard extension: integer multiply/divide (mul, mulh,
// 	mulhsu, mulhu, div, divu, rem, remu), computed by the multi-cycle
// 	imul and idiv units.
//
// 	PUIMULDSP
// 		Multiply in the imul unit using DSP hardware multipliers (the
// 		"*" operator) instead of the iterative radix-4 shift-add; new
// 		multiplies are accepted while results queue for WriteBack.
//
// 	PUIMULDSPREG
// 		Fully pipeline the PUIMULDSP multiply itself (operand, product,
// 		post-product registers absorbed into the DSP input/MREG/PREG);
// 		two more cycles per multiply, a deeper valid/tag pipe and fifo.
// 		Requires PUIMULDSP; neither DSP arm supports PUIMULCLK.
//
// 	PUIDIVDSP
// 		Divide in the idiv unit using a multiply-based Newton-Raphson
// 		reciprocal (needs a multiplier) instead of the default radix-4
// 		digit-recurrence; fewer cycles per division.
//
// 	PUIDIVDSPREG
// 		Pipeline the PUIDIVDSP multiply (operand and column-product
// 		registers) so that synthesis absorbs them into the DSP cascade
// 		pipeline registers; each division takes 16 cycles instead of 8
// 		but the multiply is no longer a deep combinational cone
// 		anchoring placement. Requires PUIDIVDSP.
//
// 	PUIDIVREGRQST
// 		Register the idiv request through a one-entry stage, keeping
// 		the issue-stall cone off the idiv instances' capture
// 		clock-enables; each division starts one cycle later. Under
// 		PUIDIVDSP+PUIDIVDSPREG it is often unnecessary: the pipelined
// 		capture leaves only |N|/|D| and the control regs on that cone.
//
// PURV32ZBA
// 	"Zba" address-generation bit-manipulation extension
// 	(sh1add/sh2add/sh3add).
//
// PURV32ZBB
// 	"Zbb" basic bit-manipulation extension (andn/orn/xnor, clz/ctz/cpop,
// 	min/max, sext/zext, rol/ror, rev8, orc.b, ...), computed by the
// 	multi-cycle zbb unit (2-cycle, register-isolated).
//
// PURV32ZBC
// 	"Zbc" carry-less multiply extension (clmul/clmulh/clmulr), computed by the
// 	2-cycle register-isolated clmul unit, which pipelines its acceptance.
//
// 	PUCLMUL1
// 		Compute clmul in a single EX-stage cycle instead of through
// 		the default 2-cycle register-isolated clmul unit.
//
// PURV32ZBS
// 	"Zbs" single-bit extension (bclr/bext/binv/bset, register and
// 	immediate); combinational EX-stage logic and one decode flip-flop.
//
// PURV32ZFINX
// 	"Zfinx" single-precision floating-point, with operands held in the
// 	integer GPRs (no separate f-registers), computed by the multi-cycle
// 	fpu unit.
//
// 	PUFDIVDSP
// 		fdiv using a multiply-based (DSP) Newton-Raphson reciprocal,
// 		faithfully-rounded (~1 ULP).
//
// 	PUFDIVDSP2
// 		fdiv using Newton-Raphson (DSP) plus a residual correction,
// 		correctly-rounded IEEE. Takes precedence over PUFDIVDSP.
//
// 	PUFSQRTDSP
// 		fsqrt using a multiply-based (DSP) Newton-Raphson iteration,
// 		faithfully-rounded (~1 ULP).
//
// 	PUFSQRTDSP2
// 		fsqrt using Newton-Raphson (DSP) plus a residual correction,
// 		correctly-rounded IEEE. Takes precedence over PUFSQRTDSP.
//
// PURV32P
// 	"P" packed-SIMD extension, partial, against riscv-p-spec v0.6: the 160
// 	RV32 instructions which, like every instruction of this pu, read at most
// 	two registers and write one. They are computed by the multi-cycle psimd
// 	unit (register-isolated; 2 cycles, 3 for the 50 which multiply, on four
// 	multipliers of its own). Adds the vxsat csr. Left out: the instructions
// 	which accumulate or merge into their destination, as they read it as a
// 	third source, and the double-wide instructions, whose operands are
// 	register pairs. OP-32 and OP-IMM-32 are decoded by their major opcode
// 	alone, hence what is left out does not trap: its behavior is undefined,
// 	ie: it gives the register that insn[11:7] names an unspecified value, may
// 	set vxsat, and does nothing else.
//
// PUPREDICTJAL
// 	Predict direct-jump (JAL) targets at fetch, so a taken JAL adds no
// 	bubble.
//
// PUPREDICTJALR
// 	Predict indirect-jump (JALR) targets. Reserved: not yet implemented.
//
// PUPREDICTBRANCH
// 	Predict conditional branches using a 2-bit bimodal branch-prediction
// 	table.
//
// PUPREDICTRET
// 	Predict function returns (ret) using a return-address stack.
//
// PUPREDICTGSHARE
// 	Index the branch-prediction table by (PC ^ global-history) -- a Gshare
// 	predictor -- instead of by PC alone. Requires PUPREDICTBRANCH.
//
// 	PUGSHAREGHRSZ
// 		Number of global-history bits folded into the branch-prediction
// 		table index; defaults to the full index width.
//
// PUEARLYREDIRECTFETCH
// 	Issue the i-cache and branch-prediction-table reads from the branch
// 	target in the very clockcycle a branch misprediction resolves, instead
// 	of from the stale pc being flushed, and exempt that read from the flush
// 	it would otherwise take; a mispredicted branch whose target is cached
// 	then costs one issue slot instead of two. Only the branch cause is
// 	fetched early, and only through its two already-registered candidate
// 	targets, ie: the late gpr compare reaches the read-address mux select
// 	and never the read address itself. jalr/ret/fence.i/eret and exceptions
// 	keep the two-clockcycle redirect. Requires no other feature; with
// 	PUPREDICTBRANCH off the candidate select folds to the taken target,
// 	which is then the only mispredicting case.
//
// PUICACHEFILLBYPASS
// 	Hand the fetch stage the refilled word directly, in the clockcycle
// 	after the response returns, instead of making it read the i-cache
// 	again to find what was just written there. The refill write lands on
// 	the same edge as the read the fetch stage would need, and the block
// 	rams are marked no_rw_check, so that read is withheld and the fetch
// 	stage re-probes: a clockcycle every refill pays. The word is captured
// 	beside the fill and presented in place of the i-cache read for the one
// 	clockcycle the fetch stage consumes it, with the hit forced for that
// 	clockcycle only, so an i-cache miss costs three lost issue slots
// 	instead of four. The capture is qualified by the address it was
// 	requested for still being the address being fetched, and is held until
// 	consumed, so a stalled decode costs no more than it costs an ordinary
// 	hit. The refilled word reaches the instruction word combinationally,
// 	ie: a mux ahead of the predecode, which is what this costs. Requires
// 	no other feature and composes with PUEARLYREDIRECTFETCH, which retimes
// 	a different clockcycle.
//
// PUICACHERWCHECK
// 	Build the block rams of the i-cache without NO_RW_CHECK, so that a read
// 	made on the edge of a write of its set returns the old tag and the old
// 	word, as the rtl reads, and is not made again (iF_fillClash). Vivado,
// 	which does not read the no_rw_check attribute, builds the same block
// 	rams either way; yosys and Quartus may add logic to keep that behaviour.
//
// PUFWDALL
// 	Also forward operands at the WriteBack stage (combinationally from the
// 	WriteBack arbiter), in addition to the default forwarding done at the
// 	Execute stage, so a late result (load/MUL/DIV) becomes forwardable the
// 	same cycle it retires instead of a cycle later.
//
// PUFWDREG
// 	Forward operands from registers alone, the counterpart of PUFWDALL,
// 	which it excludes: the build stops if both are set. It turns on
// 	PUDCACHEREGRESP and sets the two below, which nothing else is to set,
// 	PULOADOWNSLOT but with PUDCACHEREGRQST, under which it cannot act.
//
// 	PUISSUELOCK
// 		Lock a gpr when the late-result instruction (load/MUL/DIV/...)
// 		which writes it leaves the iDecoded stage, ie: once it is
// 		certain to execute, instead of when any instruction writing a
// 		gpr enters that stage; and register, a clockcycle ahead, which
// 		forwarding source each operand comes from and whether it is
// 		ready. Neither the i-cache hit nor the branch comparison then
// 		reaches gprRdy, and a register alone selects each operand.
//
// 	PULOADOWNSLOT
// 		Let a load which hits retire in the WriteBack slot that it
// 		leaves empty itself, ahead of the register that PUDCACHEREGRESP
// 		adds, when it is the only one in flight: a load-use then costs a
// 		clockcycle. Its word is written in the gpr whether it hits or
// 		not, only the unlock of the gpr depending on the cache-tag test;
// 		and csrInstret counts a late result the clockcycle after it
// 		retires, so that the test does not reach that counter. WORDBITSZ
// 		32 only.
//
// PUDCACHEREGRQST
// 	Register the dcache request path: a one-entry stage between the
// 	dCache_m_* request logic and the dcache request skidbuf, plus a
// 	registered near-full for the ldUnit request fifo. Cuts the
// 	routing-bound iD_stalled -> iD_insn_valid -> dcache-coherency
// 	timing cone that ends at the cache BRAM enables, at the cost of
// 	one added cycle of dcache request latency. The one-entry stage
// 	needs DCACHESETCNT non-zero; the registered near-full does not.
//
// PUDCACHEREGRESP
// 	Register the dcache response path: dCache.REGMSTOUTPUT, a register on
// 	the master-side response (m_wb_ack_o, m_wb_dat_o) leaving dCacheSub, so
// 	that the cache tag compare and the way-select mux feeding them no longer
// 	reach the response consumers combinationally. m_wb_bsy_o is left
// 	un-registered, so back-pressure is unaffected and only the response is
// 	delayed, at the cost of one added cycle of dcache response latency.
// 	Takes effect only when DCACHESETCNT is non-zero.
//
// PUAMOREGWB
// 	Register the AMO write-back: capture the AMO read response into a
// 	register and present the memory write one cycle later, so that the
// 	AMO ALU computes from registers instead of from the live dcache
// 	response; each amo* instruction takes one more cycle.

// Parameters:
//
// WORDBITSZ
// 	Bit-width of a CPU word: the general-purpose registers, the
// 	program counter, immediates and the internal datapath. This is
// 	the architectural XLEN (32 for RV32).
//
// XWORDBITSZ
// 	Bit-width of an external-memory word: the width of the Wishbone
// 	data bus ("wb_dat_i"/"wb_dat_o"), of a cache-line set, and of the
// 	dcache-coherency ports. When larger than WORDBITSZ, each memory
// 	transaction carries several CPU words (hence several instructions)
// 	per access, widening the cache line; the pu then extracts the
// 	wanted CPU word/instruction from the fetched XWORDBITSZ-wide word.
// 	It must be a power-of-2 multiple of WORDBITSZ, and hence
// 	>= WORDBITSZ.
//
// CLKFREQ
// 	Frequency of the clock input "clk_i" in Hz.
//
// ICACHESETCNT
// 	Number of instruction cache set.
// 	Each cache set is XWORDBITSZ bits.
// 	It must be at least 2, a power-of-2,
// 	and less than or equal to 2^(ADDRBITSZ-1).
//
// DCACHESETCNT
// 	Number of data cache set.
// 	Each cache set is XWORDBITSZ bits.
// 	It must be 0, or at least 2, a power-of-2,
// 	and less than or equal to 2^(ADDRBITSZ-1).
//
// ICACHEWAYCNT
// 	Number of icache ways.
// 	It must be non-null and a power-of-2.
//
// DCACHEWAYCNT
// 	Number of dcache ways.
// 	It must be non-null and a power-of-2.
//
// IMULCNT
// 	Number of units making up the imul pipeline.
// 	It must be non-null, a power-of-2 less-than-or-equal to 8.
//
// IDIVCNT
// 	Number of units making up the idiv pipeline.
// 	It must be non-null, a power-of-2 less-than-or-equal to 8.
//
// CLMULCNT
// 	Number of units making up the clmul pipeline (used by PURV32ZBC).
// 	It must be non-null, a power-of-2 less-than-or-equal to 8.
//
// ZBBCNT
// 	Number of units making up the zbb pipeline (used by PURV32ZBB).
// 	It must be non-null, a power-of-2 less-than-or-equal to 8.
//
// FPUCNT
// 	Number of units making up the fpu pipeline.
// 	It must be non-null, a power-of-2 less-than-or-equal to 2.
//
// MAXPENDINGACK
// 	Maximum number of memory requests that can be outstanding at
// 	once on the pipelined Wishbone master interface, ie: accepted
// 	onto the bus but not yet acknowledged through "wb_ack_i". Once
// 	this many acks are pending, the bus is treated as busy and
// 	further requests back-pressure at issue. Larger values let more
// 	loads/stores overlap the memory latency, at the cost of a deeper
// 	load-response FIFO and wider pending-ack counters.
// 	It must be at least 2 and a power of 2.
//
// PUID
// 	Index of the pu when used in a multi-pu configuration,
// 	otherwise must be 0. Non-zero pu index are halted on reset
// 	waiting for an external interrupt.
//
// ATOMIC_COHERENCE
// 	When non-null, in a multi-pu configuration, atomic memory
// 	operations take part in the cache-coherency protocol of the
// 	data-caches (cpu/dcache.sv), and a load-reserved whose
// 	store-conditional does not come is released ahead of the access
// 	which follows it: a word may then be accessed by atomic and plain
// 	accesses alike, as SMP Linux does. When null, a word accessed
// 	through atomic memory operations is to be accessed only so, and
// 	the access which follows such a load-reserved is to be an atomic
// 	one, or one to a word that no other data-cache may hold, as
// 	cpu/README.md details. It changes nothing in a single-pu
// 	configuration, and is to be the same in every pu whose data-caches
// 	share a coherency ring, as cpu/dcache.sv details.

// Ports:
//
// rst_i
// 	When held high at the the clock signal posedge, the pu reset.
// 	It must be held low for the pu to begin executing instructions.
// 	Non-zero pu index are halted on reset waiting for an external
// 	interrupt.
//
// clk_i
// 	Clock signal.
// clk_imul_i
// 	Clock signal used by imul.
// 	Its frequency must be a power-of-2 multiple of clk_i frequency.
// clk_idiv_i
// 	Clock signal used by idiv.
// 	Its frequency must be a power-of-2 multiple of clk_i frequency.
//
// wb_stb_o
// wb_lock_o
// wb_we_o
// wb_addr_o
// wb_sel_o
// wb_dat_o
// wb_bsy_i
// wb_ack_i
// wb_dat_i
// 	Wishbone master memory interface.
//
// dcache_addr_o
// dcache_miss_i
// 	Signal dcache_miss_i must be combinationally set high
// 	if dcache_addr_o is an address that must not be cached.
//
// rstaddr_i
// 	Address where the pu begin executing instruction after reset.
// 	It is to be a 32bits address.
//
// irq_stb_i
// irq_stb_o
// 	The signal irq_stb_i must be held high until irq_stb_o
// 	becomes high in order to request an interrupt; which is
// 	taken when irq_rdy_o is high.
//
// irq_rdy_o
// 	When this signal is high, the pu is available to take
// 	an external interrupt, which is taken when irq_stb_o is high.
//
// halted_o
// 	When this signal is high, the pu is halted.

`include "lib/fifo_fwft.sv"
`include "lib/wb_skidbuf.sv"
`include "lib/wb_upsizr.sv"

`include "./icache.sv"
`include "./dcache.sv"
`ifdef PURV32M
`include "./imul.sv"
`include "./idiv.sv"
`endif
// PUFWDREG: PUISSUELOCK, PUDCACHEREGRESP, and PULOADOWNSLOT but with PUDCACHEREGRQST.
`ifdef PUFWDREG
`ifdef PUFWDALL
`PUFWDREG_excludes_PUFWDALL
`endif
`define PUISSUELOCK
`ifndef PUDCACHEREGRESP
`define PUDCACHEREGRESP
`endif
`ifndef PUDCACHEREGRQST
`define PULOADOWNSLOT
`endif
`endif
// Zbc clmul: PUCLMULMC, the 2-cycle unit (default), or PUCLMULSC, PUCLMUL1's single-cycle EX clmul.
`ifndef PURV32ZBC
`elsif PUCLMUL1
`define PUCLMULSC
`else
`define PUCLMULMC
`endif
`ifdef PUCLMULMC
`include "./clmul.sv"
`endif
`ifdef PURV32ZBB
`include "./zbb.sv"
`endif
`ifdef PURV32P
`include "./psimd.sv"
`endif
`ifdef PURV32ZFINX
`include "./fpu.sv"
`endif

module pu (

	 rst_i

	,clk_i
	,clk_imul_i
	,clk_idiv_i

	,wb_stb_o
	,wb_lock_o
	,wb_we_o
	,wb_addr_o
	,wb_sel_o
	,wb_dat_o
	,wb_bsy_i
	,wb_ack_i
	,wb_dat_i

	,dcache_addr_o
	,dcache_miss_i

	,dcache_coherency_en_i

	,dcache_coherency_stb_i
	,dcache_coherency_rqid_i
	,dcache_coherency_we_i
	,dcache_coherency_addr_i
	,dcache_coherency_sel_i
	,dcache_coherency_dat_i
	,dcache_coherency_shr_i
	,dcache_coherency_bsy_o

	,dcache_coherency_stb_o
	,dcache_coherency_rqid_o
	,dcache_coherency_we_o
	,dcache_coherency_addr_o
	,dcache_coherency_sel_o
	,dcache_coherency_dat_o
	,dcache_coherency_shr_o
	,dcache_coherency_bsy_i

	,irq_stb_i
	,irq_stb_o
	,irq_rdy_o
	,halted_o

	,rstaddr_i

	,spval_i
);

`include "lib/clog2.sv"

parameter WORDBITSZ     = 32;
parameter XWORDBITSZ    = 32; // TODO: Support all the way up to 1024 ...
parameter ADDRLIMIT     = 'h2000;
parameter CLKFREQ       = 1;
parameter ICACHESETCNT  = 2;
parameter DCACHESETCNT  = 0;
parameter ICACHEWAYCNT  = 1;
parameter DCACHEWAYCNT  = 1;
parameter IMULCNT       = 1;
parameter IDIVCNT       = 1;
parameter CLMULCNT      = 1;
parameter ZBBCNT        = 1;
parameter PSIMDCNT      = 1;
parameter FPUCNT        = 1;
parameter MAXPENDINGACK = 16;
parameter PUIDBITSZ     = 1;
parameter PUID          = 0;
parameter ATOMIC_COHERENCE = 0;

localparam USE_DCACHE = (DCACHESETCNT > 0);

localparam CLOG2WORDBITSZ = clog2(WORDBITSZ);
localparam CLOG2WORDBITSZBY8 = clog2(WORDBITSZ/8);
localparam CLOG2WORDBITSZBY16 = clog2(WORDBITSZ/16);
localparam ADDRBITSZ = (WORDBITSZ - CLOG2WORDBITSZBY8);

localparam CLOG2XWORDBITSZ = clog2(XWORDBITSZ);
localparam CLOG2XWORDBITSZBY8 = clog2(XWORDBITSZ/8);
localparam CLOG2XWORDBITSZBY16 = clog2(XWORDBITSZ/16);
localparam XADDRBITSZ = (XWORDBITSZ - CLOG2XWORDBITSZBY8);

localparam CLOG2XWORDBITSZBY8DIFF = (CLOG2XWORDBITSZBY8 - CLOG2WORDBITSZBY8);

localparam CLOG2ICACHESETCNT = clog2(ICACHESETCNT);
localparam CLOG2DCACHESETCNT = clog2(DCACHESETCNT);
localparam CLOG2ICACHEWAYCNT = clog2(ICACHEWAYCNT);

localparam CLOG2MAXPENDINGACK = clog2(MAXPENDINGACK);

localparam GPRCNT = 32;
localparam CLOG2GPRCNT = clog2(GPRCNT);

localparam INSNBITSZ = 32;
localparam CLOG2INSNBITSZBY8 = clog2(INSNBITSZ/8);

// -1 account for the msb oring ignored bits.
localparam MSBSZIGN  = (WORDBITSZ-clog2(ADDRLIMIT)-1);
localparam XMSBSZIGN = (XWORDBITSZ-clog2(ADDRLIMIT)-1);

input wire rst_i;

input wire clk_i;
input wire clk_imul_i;
input wire clk_idiv_i;

output reg                                  wb_stb_o;  // ### comb-block-reg.
output reg                                  wb_lock_o; // ### comb-block-reg.
output reg                                  wb_we_o;   // ### comb-block-reg.
output reg  [(XADDRBITSZ-XMSBSZIGN) -1 : 0] wb_addr_o; // ### comb-block-reg.
output reg  [(XWORDBITSZ/8) -1 : 0]         wb_sel_o;  // ### comb-block-reg.
output reg  [XWORDBITSZ -1 : 0]             wb_dat_o;  // ### comb-block-reg.
input  wire                                 wb_bsy_i;
input  wire                                 wb_ack_i;
input  wire [XWORDBITSZ -1 : 0]             wb_dat_i;

output wire [(XWORDBITSZ-XMSBSZIGN) -1 : 0] dcache_addr_o;
input  wire                                 dcache_miss_i;

input wire dcache_coherency_en_i;

input  wire                                 dcache_coherency_stb_i;
input  wire [PUIDBITSZ -1 : 0]              dcache_coherency_rqid_i;
input  wire                                 dcache_coherency_we_i;
input  wire [(XADDRBITSZ-XMSBSZIGN) -1 : 0] dcache_coherency_addr_i;
input  wire [(XWORDBITSZ/8) -1 : 0]         dcache_coherency_sel_i;
input  wire [XWORDBITSZ -1 : 0]             dcache_coherency_dat_i;
input  wire                                 dcache_coherency_shr_i;
output wire                                 dcache_coherency_bsy_o;

output wire                                 dcache_coherency_stb_o;
output wire [PUIDBITSZ -1 : 0]              dcache_coherency_rqid_o;
output wire                                 dcache_coherency_we_o;
output wire [(XADDRBITSZ-XMSBSZIGN) -1 : 0] dcache_coherency_addr_o;
output wire [(XWORDBITSZ/8) -1 : 0]         dcache_coherency_sel_o;
output wire [XWORDBITSZ -1 : 0]             dcache_coherency_dat_o;
output wire                                 dcache_coherency_shr_o;
input  wire                                 dcache_coherency_bsy_i;

input  wire irq_stb_i;
output reg  irq_stb_o;
output reg  irq_rdy_o;
output reg  halted_o;

input wire [WORDBITSZ -1 : 0] rstaddr_i;

input wire [WORDBITSZ -1 : 0] spval_i;

wire _wb_bsy_i;
reg  iF_mem_seq_valid; /* set in memctrl.pu.sv */

wire excTriggered;

////////////////////////////////////// IF (Instruction Fetch) stage /////////////////////////////////////

`include "./icache.pu.sv"

reg iF_flushed_;
`ifdef PUICACHEFILLBYPASS
wire iF_flushed = (iF_flushed_ || !(iCache_hit_w || iF_bypass_vld));
`else
wire iF_flushed = (iF_flushed_ || !iCache_hit_w);
`endif

wire iF_iD_flushed;
wire iF_iD_stalled;
wire iF_iD_carryon;

wire iF_carryon = (iF_flushed || iF_iD_carryon);

wire iF_en = (iF_carryon && !halted_o);

wire                    iF_eX_JumpOrBranch_i;
wire [WORDBITSZ -1 : 0] iF_eX_JumpOrBranchAddr_i;
`ifdef PUEARLYREDIRECTFETCH
wire                    iF_eX_earlyFetch_i;
wire [WORDBITSZ -1 : 0] iF_eX_earlyFetchAddr_i;
`endif

assign iCache_nxtway_w = iF_eX_JumpOrBranch_i;

// The re-read of a missing pc is withheld while its refill is in flight. Its
// verdict is already known to be a miss, and the brams hold their outputs
// while re_i is low, so nothing downstream sees a difference; but the re-read
// issued in the clockcycle the response returns collides, on the same edge and
// the same set, with the write of the fill, and the brams are marked
// no_rw_check, ie: licensed to resolve such a collision however they please in
// hardware, each of the three independently, a new tag beside an old word
// being a wrong instruction. Withholding the re-read removes that collision
// structurally instead of relying on that resolution, and insures the probe
// following the fill reads from a settled array. Only the flushed-and-frozen
// re-read is withheld: while a stale refill is in flight the fetch stage can
// be consuming hits, or be one clockcycle past a redirect, ie: iF_flushed_,
// and those reads are fresh addresses whose held verdicts would be believed
// for the wrong pc, so they proceed as always, but for the one made on the
// edge of the fill write, which may be of its set and is then made again,
// cf. iF_fillClash below. An early redirect fetch against a missing pc
// while a refill is in flight is withheld with the re-read and falls back to
// an ordinary redirect, which is harmless, as the held verdict is the miss
// that armed the refill.
assign iCache_re_w = (iF_en && !(iF_mem_seq_valid && iF_flushed && !iF_flushed_));

`ifdef PUICACHERWCHECK
// The block rams of the i-cache keep their read-during-write behaviour: a read
// made on the edge of a refill write returns the old tag and the old word.
wire iF_fillClash = 1'b0;
`else
// A refill for a pc which fetching has since left is written while other pcs
// are being read: a read made on the edge of that write may be of the same
// set, and what it returns is then undefined, the brams being marked
// no_rw_check. Such a read, whichever set it is of, is discarded and made
// again, which costs a clockcycle per refill that was left; the set is not
// compared, the read index being the last of the fetch loop to settle.
wire iF_fillClash = (iCache_re_w && iCache_we_w);
`endif

`ifdef PUPREDICTRET
reg [(WORDBITSZ-2) -1 : 0] ras0; // No reset: a return must follow its call, cf. cpu/README.md.
reg [(WORDBITSZ-2) -1 : 0] ras1;
reg [(WORDBITSZ-2) -1 : 0] ras2;
reg [(WORDBITSZ-2) -1 : 0] ras3;
reg [(WORDBITSZ-2) -1 : 0] ras4;
reg [(WORDBITSZ-2) -1 : 0] ras5;
reg [(WORDBITSZ-2) -1 : 0] ras6;
reg [(WORDBITSZ-2) -1 : 0] ras7;
wire [(WORDBITSZ-2) -1 : 0] iF_predictRet = ras0;
`ifdef SIMULATION
wire [WORDBITSZ -1 : 0] _ras0 = {ras0, 2'b00};
wire [WORDBITSZ -1 : 0] _ras1 = {ras1, 2'b00};
wire [WORDBITSZ -1 : 0] _ras2 = {ras2, 2'b00};
wire [WORDBITSZ -1 : 0] _ras3 = {ras3, 2'b00};
wire [WORDBITSZ -1 : 0] _ras4 = {ras4, 2'b00};
wire [WORDBITSZ -1 : 0] _ras5 = {ras5, 2'b00};
wire [WORDBITSZ -1 : 0] _ras6 = {ras6, 2'b00};
wire [WORDBITSZ -1 : 0] _ras7 = {ras7, 2'b00};
`endif
`endif

`ifdef PUPREDICTJALR
// TODO: To be implemented like PUPREDICTRET using a BTB (Branch Target Buffer).
// TODO: When adding an entry to the BTB, skip RET which is "jalr x0, x1, 0",
// TODO: only add JALR for which (rs1Id != 1).
// TODO: Discard 2lsb of addresses so that only aligned addresses get added to the BTB.
`endif

reg  [WORDBITSZ -1 : 0] iF_pc;
wire [WORDBITSZ -1 : 0] iF_pc_i;

`ifdef PUEARLYREDIRECTFETCH
// The i-cache read is issued from the branch target in the clockcycle a branch
// misprediction resolves, so that the target lands in the fetch stage one
// clockcycle earlier; iF_pc itself is left alone, as it already captures that
// same address through iF_eX_JumpOrBranchAddr_i below. The tag must be muxed
// along with the index and not left on iF_pc_i: rtag_r registers rtag_w on
// every read, so comparing the target set's stored tags against the flushed
// pc's tag can report a hit for a line that is not the one that was read, ie:
// return a wrong instruction rather than merely miss.
assign iCache_ridx_w = (iF_eX_earlyFetch_i ?
	iF_eX_earlyFetchAddr_i[CLOG2ICACHESETCNT+CLOG2XWORDBITSZBY8-1:CLOG2XWORDBITSZBY8] :
	iF_pc_i[CLOG2ICACHESETCNT+CLOG2XWORDBITSZBY8-1:CLOG2XWORDBITSZBY8]);
assign iCache_rtag_w = (iF_eX_earlyFetch_i ?
	iF_eX_earlyFetchAddr_i[WORDBITSZ-1:CLOG2ICACHESETCNT+CLOG2XWORDBITSZBY8] :
	iF_pc_i[WORDBITSZ-1:CLOG2ICACHESETCNT+CLOG2XWORDBITSZBY8]);
`else
assign iCache_ridx_w = iF_pc_i[CLOG2ICACHESETCNT+CLOG2XWORDBITSZBY8-1:CLOG2XWORDBITSZBY8];
assign iCache_rtag_w = iF_pc_i[WORDBITSZ-1:CLOG2ICACHESETCNT+CLOG2XWORDBITSZBY8];
`endif

always_ff @(posedge clk_i) begin
	if (rst_i) begin
		iF_flushed_ <= 1;
		iF_pc <= rstaddr_i;
	end else if (iF_en || excTriggered) begin
		`ifdef PUEARLYREDIRECTFETCH
		// The read issued this clockcycle went to the branch target itself,
		// hence the instruction it returns is on the redirected path and
		// must not be flushed. !excTriggered is required and is not made
		// redundant by iF_eX_earlyFetch_i's own qualification: an exception
		// taken in this same clockcycle wins the redirect priority mux and
		// sends iF_pc to the trap vector while the read went to the branch
		// target, and believing that read would execute the branch target's
		// instruction as the trap handler's first instruction.
		iF_flushed_ <= ((iF_eX_JumpOrBranch_i && !(iF_eX_earlyFetch_i && !excTriggered)) || iF_fillClash);
		`else
		iF_flushed_ <= (iF_eX_JumpOrBranch_i || iF_fillClash);
		`endif
		iF_pc <= iF_eX_JumpOrBranch_i ? iF_eX_JumpOrBranchAddr_i : iF_pc_i;
	end
end

`ifdef PUEARLYREDIRECTFETCH
`ifdef SIMULATION_MONITOR
// The early fetch rests on one identity: whenever the read address was overridden
// and the fetch it produces is not flushed, the address read is the address iF_pc
// captured, ie: the anti-prediction of the registered candidates is the address
// the redirect priority mux picked. Check it rather than trust it -- a violation
// pairs a fetched instruction with a different pc, which executes a wrong
// instruction rather than merely mispredicting, and every way of getting the
// early-fetch gate wrong lands on this one compare. The arming term is
// deliberately not qualified by iF_eX_JumpOrBranch_i, so an override firing
// without a redirect is caught too. The compare is made in the clockcycle the
// capture gate next fires, hence it reads the iF_pc settled by the capture being
// checked; reported once per event and flushed, as a wrong instruction can wedge
// the machine. A clean run prints nothing.
reg                    earlyFetchChk;
reg [WORDBITSZ -1 : 0] earlyFetchChkAddr;
always_ff @(posedge clk_i) begin
	if (rst_i)
		earlyFetchChk <= 1'b0;
	else if (iF_en || excTriggered) begin
		if (earlyFetchChk && (iF_pc != earlyFetchChkAddr)) begin
			$display("pu%0d: error: early fetch read %h while iF_pc captured %h",
				PUID, earlyFetchChkAddr, iF_pc);
			$fflush();
		end
		earlyFetchChk <= (iF_eX_earlyFetch_i && !excTriggered);
		earlyFetchChkAddr <= iF_eX_earlyFetchAddr_i;
	end
end
`endif
`endif

// The captured refill word stands in for the i-cache read for the one
// clockcycle the fetch stage consumes it; iF_bypass_vld is null in every other
// clockcycle, hence the wider word is selected here rather than after the
// extraction below, so that one mux serves both word widths.
wire [INSNBITSZ -1 : 0] iF_insn;
generate if (XWORDBITSZ > INSNBITSZ) begin :gen_iF_insn
`ifdef PUICACHEFILLBYPASS
assign iF_insn = ((iF_bypass_vld ? iF_bypass_dat : iCache_dato_w) >>
	(INSNBITSZ*iF_pc[CLOG2XWORDBITSZBY8-1:CLOG2INSNBITSZBY8]));
`else
assign iF_insn = (iCache_dato_w >> (INSNBITSZ*iF_pc[CLOG2XWORDBITSZBY8-1:CLOG2INSNBITSZBY8]));
`endif
end else begin
`ifdef PUICACHEFILLBYPASS
assign iF_insn = (iF_bypass_vld ? iF_bypass_dat : iCache_dato_w);
`else
assign iF_insn = iCache_dato_w;
`endif
end endgenerate

wire [CLOG2GPRCNT -1 : 0] iF_rdId  = iF_insn[11:7];
wire [CLOG2GPRCNT -1 : 0] iF_rs1Id = iF_insn[19:15];
wire [CLOG2GPRCNT -1 : 0] iF_rs2Id = iF_insn[24:20];

wire [WORDBITSZ -1 : 0] iF_Iimm = {{21{iF_insn[31]}}, iF_insn[30:20]};
wire [WORDBITSZ -1 : 0] iF_Simm = {{21{iF_insn[31]}}, iF_insn[30:25], iF_insn[11:7]};
wire [WORDBITSZ -1 : 0] iF_Bimm = {{20{iF_insn[31]}}, iF_insn[7], iF_insn[30:25], iF_insn[11:8], 1'b0};
wire [WORDBITSZ -1 : 0] iF_Uimm = {iF_insn[31:12], {12{1'b0}}};
wire [WORDBITSZ -1 : 0] iF_Jimm = {{12{iF_insn[31]}}, iF_insn[19:12], iF_insn[20], iF_insn[30:21], 1'b0};

wire [3 -1 : 0] iF_func3 = iF_insn[14:12];
wire [5 -1 : 0] iF_func5 = iF_insn[31:27];
wire [7 -1 : 0] iF_func7 = iF_insn[31:25];

wire [WORDBITSZ -1 : 0] iF_pc_plus_INSNBITSzBy8 = (iF_pc + (INSNBITSZ/8));
wire [WORDBITSZ -1 : 0] iF_pc_plus_iF_Bimm      = (iF_pc + iF_Bimm);
wire [WORDBITSZ -1 : 0] iF_pc_plus_iF_Uimm      = (iF_pc + iF_Uimm);
wire [WORDBITSZ -1 : 0] iF_pc_plus_iF_Jimm      = (iF_pc + iF_Jimm);

wire iF_isALUreg = (iF_insn[6:2] == 5'b01100);
wire iF_isALUimm = (iF_insn[6:2] == 5'b00100);
wire iF_isBranch = (iF_insn[6:2] == 5'b11000);
wire iF_isJALR   = (iF_insn[6:2] == 5'b11001);
wire iF_isJAL    = (iF_insn[6:2] == 5'b11011);
`ifdef PUPREDICTRET
wire iF_isRet = (iF_isJALR && iF_rdId == 5'd0 && iF_rs1Id == 5'd1);
wire iF_isJALRnotRet = (iF_isJALR && !(iF_rdId == 5'd0 && iF_rs1Id == 5'd1));
wire iF_isCall = ((iF_isJALR || iF_isJAL) && iF_rdId == 5'd1);
`endif
wire iF_isAUIPC  = (iF_insn[6:2] == 5'b00101);
wire iF_isLUI    = (iF_insn[6:2] == 5'b01101);
wire iF_isLoad   = (iF_insn[6:2] == 5'b00000);
wire iF_isStore  = (iF_insn[6:2] == 5'b01000);
wire iF_isSystem = (iF_insn[6:2] == 5'b11100);
wire iF_isAMO    = (iF_insn[6:2] == 5'b01011);

wire iF_isMiscMem = (iF_insn[6:2] == 5'b00011);

wire iF_isFence         = (iF_isMiscMem && iF_func3 == 3'b000);
wire iF_isFencei        = (iF_isMiscMem && iF_func3 == 3'b001);
wire iF_isFenceOrFencei = (iF_isMiscMem && iF_func3[2:1] == 2'b00);
// A fence ordering stores before loads, ie: whose predecessor set holds W and whose successor set holds R,
// such as fence rw,rw, but not fence.tso, which does not order them.
wire iF_isFenceWR       = (iF_isFence && iF_insn[24] && iF_insn[21] && iF_insn[31:28] != 4'b1000);
// A full fence, ie: whose predecessor and successor sets both hold R and W, such as fence rw,rw, but not
// fence.tso; dcache.pu.sv makes it sync with the coherency ring.
wire iF_isFenceSync     = (iF_isFence && iF_insn[25] && iF_insn[24] && iF_insn[21] && iF_insn[20] &&
	iF_insn[31:28] != 4'b1000);

wire iF_isALUregOrBranch = (iF_isALUreg || iF_isBranch);
wire iF_isJAlOrJALR = (iF_isJAL || iF_isJALR);

wire [WORDBITSZ -1 : 0] iF_addrImm = (iF_isLoad ? iF_Iimm : iF_isStore ? iF_Simm : {WORDBITSZ{1'b0}});

wire iF_isSystemAndFunc3Null = (iF_isSystem && iF_func3 == 3'b000);
wire iF_isEcall  = (iF_isSystemAndFunc3Null && iF_Iimm[11:0] == 12'd0);
wire iF_isEbreak = (iF_isSystemAndFunc3Null && iF_Iimm[11:0] == 12'd1);
wire iF_isEret   = (iF_isSystemAndFunc3Null && iF_Iimm[4:0] == 5'b00010);
wire iF_isWfi    = (iF_isSystemAndFunc3Null && iF_Iimm[11:0] == 12'b000100000101);

wire iF_isCSR = (iF_isSystem && iF_func3[1:0]);

`ifdef PURV32P
// P: OP-32 and OP-IMM-32, which RV32 leaves unused otherwise, are decoded by their
// major opcode alone. An encoding of theirs which is not an instruction that
// cpu/psimd.sv computes does not trap; its behavior is undefined, ie: it gives the
// register that insn[11:7] names an unspecified value, may set vxsat, and does
// nothing else (cf. cpu/P-EXTENSION.md).
// The four P instructions of OP and OP-IMM are matched in full, as rev8 and orc.b
// are, their neighbours being instructions of the base ISA and of Zbb.
// Every P instruction retires via the WriteBack arbiter (lateResultInsn), and is
// issued to the psimd unit even when rd is x0, as a load is to the load unit, so
// that it still sets vxsat.
wire iF_isOp32    = (iF_insn[6:2] == 5'b01110);
wire iF_isOpImm32 = (iF_insn[6:2] == 5'b00110);
wire iF_isPscalar = (
	(iF_isALUreg && iF_func7 == 7'b0000100 && iF_func3 == 3'b100)   || // pack
	(iF_isALUimm && iF_func3 == 3'b101 && iF_Iimm[11:0] == 12'h69f) || // rev
	(iF_isALUimm && iF_func3 == 3'b001 && iF_Iimm[11:0] == 12'h607) || // abs
	(iF_isALUimm && iF_func3 == 3'b001 && iF_Iimm[11:0] == 12'h603));  // cls
wire iF_isP = (iF_isOp32 || iF_isOpImm32 || iF_isPscalar);
// Sources, folded into the operand-need classes below as Zfinx's are: the second
// one is a register in OP-32, in OP (pack), and in OP-IMM-32 when insn[27] is high;
// pli and plui, OP-IMM-32 funct3 010 with insn[29:27] 110, have none.
wire iF_isP2src = (iF_isP && (iF_insn[5] /* OP-32, OP */ || (iF_isOpImm32 && iF_insn[27])));
wire iF_isP0src = (iF_isP && iF_isOpImm32 && iF_func3 == 3'b010 && iF_insn[29:27] == 3'b110);
wire iF_isP1src = (iF_isP && !iF_isP2src && !iF_isP0src);
wire iF_opPsimd_stb = iF_isP;
`endif

`ifdef PURV32M
// Match the full M funct7 (not just func7[0]) so other func7[0]==1 OP encodings
// (e.g. Zbb min/max with funct7 0000101) are not misdecoded as mul/div.
wire iF_isRV32M    = (iF_isALUreg && iF_func7 == 7'b0000001);
wire iF_opImul_stb = (iF_isRV32M && !iF_func3[2] && iF_rdId);
wire iF_opIdiv_stb = (iF_isRV32M &&  iF_func3[2] && iF_rdId);
`endif

`ifdef PURV32ZBA
wire iF_isZba = (iF_isALUreg && iF_func7 == 7'b0010000); // sh1add/sh2add/sh3add; shift amount is iF_func3[2:1].
`endif

`ifdef PURV32ZBB
// Zbb decode. iF_func7 == iF_insn[31:25] == imm[11:5] for OP-IMM; iF_Iimm[11:0] is the I-immediate.
wire iF_isZbb =
	(iF_isALUreg && iF_func7 == 7'b0100000 && (iF_func3 == 3'b100 || iF_func3 == 3'b110 || iF_func3 == 3'b111)) || // xnor/orn/andn
	(iF_isALUreg && iF_func7 == 7'b0000101 && iF_func3[2])                                                      || // min/minu/max/maxu
	(iF_isALUreg && iF_func7 == 7'b0110000 && (iF_func3 == 3'b001 || iF_func3 == 3'b101))                       || // rol/ror
	(iF_isALUreg && iF_func7 == 7'b0000100 &&  iF_func3 == 3'b100 && iF_rs2Id == 5'd0)                          || // zext.h
	(iF_isALUimm && iF_func7 == 7'b0110000 &&  iF_func3 == 3'b001)                                              || // clz/ctz/cpop/sext.b/sext.h
	(iF_isALUimm && iF_func7 == 7'b0110000 &&  iF_func3 == 3'b101)                                              || // rori
	(iF_isALUimm && iF_func3 == 3'b101 && iF_Iimm[11:0] == 12'h698)                                             || // rev8
	(iF_isALUimm && iF_func3 == 3'b101 && iF_Iimm[11:0] == 12'h287);                                               // orc.b
// Multi-cycle Zbb unit (cpu/zbb.sv): a 5-bit optype selects the op; the result retires via
// the WriteBack arbiter (lateResultInsn), so the deep Zbb logic stays off the EX Fmax cone.
// The optype is decoded at iD in zbb.pu.sv from the already-registered iD_func3/iD_func7/
// iD_Iimm fields (mirrors clmul's iD_func3-sliced type field), so no pipeline reg for it.
`ifdef PURV32P
// abs and cls are among the unary encodings of OP-IMM which Zbb leaves unused, and
// pack is zext.h with a second source: the P decode above takes them.
wire iF_opZbb_stb = (iF_isZbb && iF_rdId && !iF_isP);
`else
wire iF_opZbb_stb = (iF_isZbb && iF_rdId); // rd!=x0 (mirrors iF_opClmul_stb).
`endif
`endif

`ifdef PURV32ZBC
// Zbc: clmul/clmulh/clmulr. OP-form, func7=0000101 (shared with Zbb min/max); func3[2]==0
// distinguishes Zbc (func3 001/010/011, and 000, reserved, run as clmul) from Zbb min/max.
wire iF_isZbc = (iF_isALUreg && iF_func7 == 7'b0000101 && !iF_func3[2]);
`ifdef PUCLMULMC
// Multi-cycle: the result retires via the WriteBack arbiter, so clmul is a lateResultInsn (RV32M-like).
wire iF_opClmul_stb = (iF_isZbc && iF_rdId); // rd!=x0 (mirrors iF_opImul_stb).
`endif
`endif

`ifdef PURV32ZBS
// Zbs single-bit: bset(func7=0010100)/bclr(0100100)/binv(0110100) with func3=001, and
// bext(0100100) with func3=101; both OP and OP-IMM forms (the immediate forms carry func7
// in imm[11:5] and the bit index in imm[4:0]). These func7 values are distinct from
// Zba/Zbb/M/Zbc within each func3, so no double-decode.
wire iF_isZbs =
	((iF_isALUreg || iF_isALUimm) && iF_func3 == 3'b001 &&
		(iF_func7 == 7'b0010100 || iF_func7 == 7'b0100100 || iF_func7 == 7'b0110100)) || // bset/bclr/binv
	((iF_isALUreg || iF_isALUimm) && iF_func3 == 3'b101 && iF_func7 == 7'b0100100);        // bext
`endif

`ifdef PURV32ZFINX
// Zfinx: single-precision FP using the X registers. OP-FP opcode 1010011; fmt =
// func7[1:0] must be 00 (single); sub-op via func7[6:2] (+func3, +rs2 for fcvt/fsqrt).
// Multi-cycle: every FP op retires via the WriteBack arbiter (lateResultInsn), so the
// whole FPU stays off the scoreboard/forwarding Fmax cone -- even the 1-cycle ops.
// FLW/FSW/FMV are never Zfinx, and FMA is not implemented, so they keep
// trapping illegal.
wire iF_isOpFp  = (iF_insn[6:2] == 5'b10100);
wire iF_fpFmtS  = (iF_func7[1:0] == 2'b00);
wire [5 -1 : 0] iF_fpFunct5 = iF_func7[6:2];
wire iF_isZfinxSgnj  = (iF_isOpFp && iF_fpFmtS && iF_fpFunct5 == 5'b00100 &&
	(iF_func3 == 3'b000 || iF_func3 == 3'b001 || iF_func3 == 3'b010));
wire iF_isZfinxMnmx  = (iF_isOpFp && iF_fpFmtS && iF_fpFunct5 == 5'b00101 &&
	(iF_func3 == 3'b000 || iF_func3 == 3'b001));
wire iF_isZfinxCmp   = (iF_isOpFp && iF_fpFmtS && iF_fpFunct5 == 5'b10100 &&
	(iF_func3 == 3'b000 || iF_func3 == 3'b001 || iF_func3 == 3'b010));
wire iF_isZfinxClass = (iF_isOpFp && iF_fpFmtS && iF_fpFunct5 == 5'b11100 &&
	iF_func3 == 3'b001 && iF_rs2Id == 5'd0);
// fcvt.w.s/fcvt.wu.s (f->int, func5 11000) and fcvt.s.w/fcvt.s.wu (int->f, func5 11010);
// rs2 selects signed(0)/unsigned(1). func3 is the rounding mode (not validated here).
wire iF_isZfinxCvt = (iF_isOpFp && iF_fpFmtS &&
	(iF_fpFunct5 == 5'b11000 || iF_fpFunct5 == 5'b11010) &&
	(iF_rs2Id == 5'd0 || iF_rs2Id == 5'd1));
// fadd.s(00000)/fsub.s(00001)/fmul.s(00010)/fdiv.s(00011). func3 = rounding mode.
wire iF_isZfinxArith = (iF_isOpFp && iF_fpFmtS &&
	(iF_fpFunct5 == 5'b00000 || iF_fpFunct5 == 5'b00001 || iF_fpFunct5 == 5'b00010 ||
	 iF_fpFunct5 == 5'b00011));
wire iF_isZfinxSqrt = (iF_isOpFp && iF_fpFmtS && iF_fpFunct5 == 5'b01011 && iF_rs2Id == 5'd0); // fsqrt.s
wire iF_isZfinx = (iF_isZfinxSgnj || iF_isZfinxMnmx || iF_isZfinxCmp || iF_isZfinxClass ||
	iF_isZfinxCvt || iF_isZfinxArith || iF_isZfinxSqrt);

// optype encode -- MUST match the localparams in fpu.sv.
reg [5 -1 : 0] iF_opFpu_optype; // ### comb-block-reg.
always_comb begin
	if      (iF_isZfinxSgnj)  iF_opFpu_optype = {3'd0, iF_func3[1:0]};                                // 0=J,1=JN,2=JX
	else if (iF_isZfinxMnmx)  iF_opFpu_optype = iF_func3[0] ? 5'd4 : 5'd3;                            // 3=MIN,4=MAX
	else if (iF_isZfinxCmp)   iF_opFpu_optype = (iF_func3==3'b010) ? 5'd5 : (iF_func3==3'b001) ? 5'd6 : 5'd7; // 5=EQ,6=LT,7=LE
	else if (iF_isZfinxClass) iF_opFpu_optype = 5'd8;                                                 // 8=CLASS
	else if (iF_isZfinxSqrt)  iF_opFpu_optype = 5'd17;                                                // 17=SQRT
	else if (iF_isZfinxArith) iF_opFpu_optype = (iF_fpFunct5==5'b00000) ? 5'd13 : (iF_fpFunct5==5'b00001) ? 5'd14 : (iF_fpFunct5==5'b00010) ? 5'd15 : 5'd16; // ADD/SUB/MUL/DIV
	else if (iF_fpFunct5 == 5'b11000) iF_opFpu_optype = iF_rs2Id[0] ? 5'd10 : 5'd9;                   // 10=CVTWUS,9=CVTWS
	else                              iF_opFpu_optype = iF_rs2Id[0] ? 5'd12 : 5'd11;                  // 12=CVTSWU,11=CVTSW
end

// Binary ops need rs1+rs2; unary need rs1 only. Folded into the operand-need classes
// below so the scoreboard locks rd (WAW single-writer invariant) and waits on sources.
wire iF_isOpFp2src = (iF_isZfinxSgnj || iF_isZfinxMnmx || iF_isZfinxCmp || iF_isZfinxArith);
wire iF_isOpFp1src = (iF_isZfinxClass || iF_isZfinxCvt || iF_isZfinxSqrt);

wire iF_opFpu_stb = (iF_isZfinx && iF_rdId); // rd!=x0 (mirrors iF_opClmul_stb).
`endif

wire iF_isLr = (iF_isAMO && iF_func5 == 5'b00010);
wire iF_isSc = (iF_isAMO && iF_func5 == 5'b00011);

wire iF_isAMOwithSc = (iF_isAMO && iF_func5 != 5'b00010);

wire iF_isAMOonly = (iF_isAMOwithSc && iF_func5 != 5'b00011);

wire iF_isLoadOrLr = (iF_isLoad || iF_isLr);
wire iF_isStoreOrScOrAMO = (iF_isStore || iF_isAMOwithSc);

wire iF_ldUnit_stb = (iF_isLoad || (iF_isAMO && iF_func5 != 5'b00011));
wire iF_stUnit_stb = (iF_isStore || iF_isSc);

wire iF_cancelLr = (iF_isSystem || iF_isMiscMem || iF_isLoad || iF_isStore || iF_isAMOwithSc);

wire iF_isIllInsn = !(iF_isALUreg || iF_isALUimm || iF_isBranch || iF_isJALR || iF_isJAL ||
	iF_isAUIPC || iF_isLUI || iF_isLoad || iF_isStore || iF_isSystem || iF_isAMO || iF_isMiscMem
	`ifdef PURV32ZFINX
	|| iF_isZfinx // legal Zfinx OP-FP encodings; illegal OP-FP sub-encodings still trap.
	`endif
	`ifdef PURV32P
	|| iF_isP // OP-32 and OP-IMM-32 as a whole; none of their encodings traps.
	`endif
	);

wire iF_is3OprndD12 = (iF_isALUreg || iF_isAMOwithSc
	`ifdef PURV32ZFINX || iF_isOpFp2src `endif
	`ifdef PURV32P || iF_isP2src `endif );
wire iF_is2OprndD1  = (iF_isALUimm || iF_isJALR || iF_ldUnit_stb || (iF_isCSR && !iF_func3[2])
	`ifdef PURV32ZFINX || iF_isOpFp1src `endif
	`ifdef PURV32P || iF_isP1src `endif );
wire iF_is2Oprnd12  = (iF_isBranch || iF_isStore);
wire iF_is1OprndD   = (iF_isJAL || iF_isAUIPC || iF_isLUI || (iF_isCSR && iF_func3[2])
	`ifdef PURV32P || iF_isP0src `endif );

wire iF_lateResultInsn = (
	`ifdef PURV32M
	iF_isRV32M ||
	`endif
	`ifdef PUCLMULMC
	iF_opClmul_stb ||
	`endif
	`ifdef PURV32ZBB
	iF_opZbb_stb ||
	`endif
	`ifdef PURV32ZFINX
	iF_opFpu_stb ||
	`endif
	`ifdef PURV32P
	iF_opPsimd_stb ||
	`endif
	iF_ldUnit_stb);

wire iF_use_rdId = (iF_rdId && // iF_rdId is null when iF_isMiscMem true.
	!(iF_is2Oprnd12 || /*iF_isMiscMem ||*/
		(iF_isSystem && !iF_func3[1:0] /* non-CSR instructions */)));

`ifdef PUPREDICTBRANCH
localparam BPTSETCNT = 4096;
localparam CLOG2BPTSETCNT = clog2(BPTSETCNT);
(* no_rw_check, ramstyle = "no_rw_check", syn_ramstyle = "no_rw_check" *) reg [2 -1 : 0] bpt [BPTSETCNT]; // Branch Prediction Table.
`ifdef PUPREDICTGSHARE
// Gshare: index the BHT by (PC ^ global-history) to capture inter-branch correlation.
// ghr is a NON-speculative global history register, updated only at branch resolution
// (the iDecoded stage, below) with the actual outcome -- so it is always the correct
// architectural history and needs no recovery on misprediction (wrong-path branches are
// flushed before they resolve). GHRSZ history bits are XORed into the low index bits
// (a narrower ghr zero-extends, folding history into only the low index bits); tunable
// via -DPUGSHAREGHRSZ=N, defaulting to the full index width.
`ifdef PUGSHAREGHRSZ
localparam GHRSZ = `PUGSHAREGHRSZ;
`else
localparam GHRSZ = CLOG2BPTSETCNT;
`endif
reg [GHRSZ -1 : 0] ghr;
`endif
`ifdef PUEARLYREDIRECTFETCH
// Muxed before the history XOR, so that iF_bptWrIdx below still captures the
// post-XOR index of the read it describes; on the fpga tops this slice is the
// i-cache read index and the mux is shared with it, ie: it costs nothing, and
// omitting it would leave the instruction after a misprediction predicted from
// the flushed pc's entry instead of its own.
wire [CLOG2BPTSETCNT -1 : 0] iF_bptIdx = ((iF_eX_earlyFetch_i ?
		iF_eX_earlyFetchAddr_i[CLOG2INSNBITSZBY8+:CLOG2BPTSETCNT] :
		iF_pc_i[CLOG2INSNBITSZBY8+:CLOG2BPTSETCNT])
`ifdef PUPREDICTGSHARE
	^ ghr
`endif
	);
`else
wire [CLOG2BPTSETCNT -1 : 0] iF_bptIdx = (iF_pc_i[CLOG2INSNBITSZBY8+:CLOG2BPTSETCNT]
`ifdef PUPREDICTGSHARE
	^ ghr
`endif
	);
`endif
reg [2 -1 : 0] iF_predictBranch;
always_ff @(posedge clk_i) begin
	if (iF_en)
		iF_predictBranch <= bpt[iF_bptIdx];
end
`ifdef PUPREDICTGSHARE
// Carry the (PC^history) index used for this prediction down the pipeline, so the update
// writes the same entry that was read (ghr will have advanced by resolution time).
reg [CLOG2BPTSETCNT -1 : 0] iF_bptWrIdx;
always_ff @(posedge clk_i) begin
	if (iF_en)
		iF_bptWrIdx <= iF_bptIdx;
end
`endif
`endif

wire iF_flushed_or_not_iF_iD_carryon = (iF_flushed || !iF_iD_carryon);

// Precompute-then-select: the next-PC candidates (iF_pc + each immediate) are summed
// in parallel from the early-stable iF_pc and muxed by the late predecode, instead of
// muxing the offset and then adding -- this keeps the 32-bit adder off the fetch-loop
// tail (it now overlaps the predecode rather than following the offset mux). The
// iF_pc_plus_* sums already exist (reused from the redirect path), so no adder is added.
// Equivalent: the predecode selects (isRet/isBranch/isJAL) are mutually exclusive
// opcodes, so this reordered priority matches the original base/offset add exactly --
// flushed -> iF_pc (offset 0); isRet -> the RAS target (base was zeroed); branch-taken
// -> iF_pc+Bimm; JAL -> iF_pc+Jimm; else -> iF_pc+4.
assign iF_pc_i = (
	iF_flushed_or_not_iF_iD_carryon ? iF_pc :
	`ifdef PUPREDICTRET
	iF_isRet ? {iF_predictRet, 2'b0} :
	`endif
	`ifdef PUPREDICTBRANCH
	(iF_isBranch && iF_predictBranch[1]) ? iF_pc_plus_iF_Bimm :
	`endif
	`ifdef PUPREDICTJAL
	iF_isJAL ? iF_pc_plus_iF_Jimm :
	`endif
	iF_pc_plus_INSNBITSzBy8);

////////////////////////////////////// ID (Instruction Decode) stage ///////////////////////////////////////

reg [2 -1 : 0] csrCurPriv;
wire csrCurPrivIsU = (csrCurPriv == 2'b00);
wire csrCurPrivIsS = (csrCurPriv == 2'b01);
wire csrCurPrivIsM = (csrCurPriv == 2'b11);
reg [16 -1 : 0] csrMedeleg;
reg [16 -1 : 0] csrMideleg;
reg [WORDBITSZ -1 : 0] csrMstatus;
reg [16 -1 : 0] csrMip;
reg [16 -1 : 0] csrMie;
reg [64 -1 : 0] csrMtimecmp;
reg [64 -1 : 0] csrStimecmp;
reg [WORDBITSZ -1 : 0] csrMtvec;
reg [WORDBITSZ -1 : 0] csrStvec;
reg [WORDBITSZ -1 : 0] csrMepc;
reg [WORDBITSZ -1 : 0] csrSepc;
reg [WORDBITSZ -1 : 0] csrMcause;
reg [WORDBITSZ -1 : 0] csrScause;
reg [WORDBITSZ -1 : 0] csrMtval;
reg [WORDBITSZ -1 : 0] csrStval;
reg [WORDBITSZ -1 : 0] csrMtval2;
reg [WORDBITSZ -1 : 0] csrStval2;
reg [WORDBITSZ -1 : 0] csrMscratch;
reg [WORDBITSZ -1 : 0] csrSscratch;
reg [WORDBITSZ -1 : 0] csrMisa; // ### comb-block-reg.
reg [64 -1 : 0] csrCycle;
reg [64 -1 : 0] csrInstret;
reg [WORDBITSZ -1 : 0] csrClkFreq;
`ifdef PURV32ZFINX
reg [5 -1 : 0] csrFflags; // {NV,DZ,OF,UF,NX}.
reg [3 -1 : 0] csrFrm;    // dynamic rounding mode.
`endif
`ifdef PURV32P
reg csrVxsat; // fixed-point saturation flag.
`endif
`ifdef _SIMULATION_PERF
`ifdef PUPREDICTBRANCH
reg [WORDBITSZ -1 : 0] csrBranchPredictHit;
reg [WORDBITSZ -1 : 0] csrBranchPredictMiss;
`endif
`ifdef PUPREDICTRET
reg [WORDBITSZ -1 : 0] csrRetPredictMiss;
`endif
`endif

reg [WORDBITSZ -1 : 0] iD_pc;
reg [INSNBITSZ -1 : 0] iD_insn;

reg [CLOG2GPRCNT -1 : 0] iD_rdId; // Get set to null if instruction will not set a GPR.
reg [CLOG2GPRCNT -1 : 0] iD_rs1Id;
reg [CLOG2GPRCNT -1 : 0] iD_rs2Id;

reg [WORDBITSZ -1 : 0] iD_Iimm;
//reg [WORDBITSZ -1 : 0] iD_Simm;
//reg [WORDBITSZ -1 : 0] iD_Bimm;
reg [WORDBITSZ -1 : 0] iD_Uimm;
//reg [WORDBITSZ -1 : 0] iD_Jimm;

reg [3 -1 : 0] iD_func3;
reg [5 -1 : 0] iD_func5;
reg [7 -1 : 0] iD_func7;

reg [WORDBITSZ -1 : 0] iD_pc_plus_INSNBITSzBy8;
reg [WORDBITSZ -1 : 0] iD_pc_plus_iD_Bimm;
reg [WORDBITSZ -1 : 0] iD_pc_plus_iD_Uimm;
`ifndef PUPREDICTJAL
reg [WORDBITSZ -1 : 0] iD_pc_plus_iD_Jimm;
`endif

reg iD_isALUreg;
//reg iD_isALUimm;
reg iD_isBranch;
reg iD_isJALR;
`ifndef PUPREDICTJAL
reg iD_isJAL;
`endif
`ifdef PUPREDICTRET
reg iD_isRet;
reg iD_isJALRnotRet;
reg iD_isCall;
`endif
reg iD_isAUIPC;
reg iD_isLUI;
//reg iD_isLoad;
reg iD_isStore;
reg iD_isSystem;
//reg iD_isAMO;
`ifdef PURV32ZBA
reg iD_isZba;
`endif
`ifdef PURV32ZBS
reg iD_isZbs;
`endif
`ifdef PUCLMULSC
reg iD_isZbc; // single-cycle EX clmul select.
`endif

reg iD_isFence;
reg iD_isFencei;
reg iD_isFenceOrFencei;
reg iD_isFenceWR; // dcache.pu.sv makes such a fence wait for the coherency ring as well, through dCache_m_pending.
reg iD_isFenceSync; // dcache.pu.sv makes such a fence sync with the coherency ring, cf. dCache_m_ringSync.

reg iD_isALUregOrBranch;
reg iD_isJAlOrJALR;

reg [WORDBITSZ -1 : 0] iD_addrImm;

reg iD_isEcall;
reg iD_isEbreak;
reg iD_isEret;
reg iD_isWfi;

reg iD_isCSR;

`ifdef PURV32M
reg iD_opImul_stb;
reg iD_opIdiv_stb;
`endif
`ifdef PUCLMULMC
reg iD_opClmul_stb;
`endif
`ifdef PURV32ZBB
reg iD_opZbb_stb;
`endif
`ifdef PURV32P
reg iD_opPsimd_stb;
`endif
`ifdef PURV32ZFINX
reg iD_opFpu_stb;
reg [5 -1 : 0] iD_opFpu_optype;
`endif

reg iD_isLr;
reg iD_isSc;

reg iD_isAMOonly;

reg iD_isLoadOrLr;
reg iD_isStoreOrScOrAMO;

reg iD_ldUnit_stb;
reg iD_stUnit_stb;

reg iD_cancelLr;

reg iD_isIllInsn;

reg iD_is3OprndD12;
reg iD_is2OprndD1;
reg iD_is2Oprnd12;
reg iD_is1OprndD;

reg iD_lateResultInsn;

reg iD_use_rdId;

wire [WORDBITSZ -1 : 0] iD_rs1;
wire [WORDBITSZ -1 : 0] iD_rs2;

wire iD_rdRdy;
wire iD_rs1Rdy;
wire iD_rs2Rdy;

reg [WORDBITSZ -1 : 0] gprDat [GPRCNT];
reg [GPRCNT    -1 : 0] gprRdy;

`ifdef PURV32M
wire iD_opImul_bsy;
wire iD_opIdiv_bsy;
`endif
`ifdef PUCLMULMC
wire iD_opClmul_bsy;
`endif
`ifdef PURV32ZBB
wire iD_opZbb_bsy;
`endif
`ifdef PURV32P
wire iD_opPsimd_bsy;
wire opPsimd_busy; // driven by psimd.pu.sv (oppsimd.busy_o); high while a P instruction is in flight.
`endif
`ifdef PURV32ZFINX
wire iD_opFpu_bsy;
wire opFpu_busy; // driven by fpu.pu.sv (opfpu.busy_o); high while an FP op is in flight.
`endif
wire iD_ldUnit_bsy;
wire iD_stUnit_bsy;

wire iD_eX_carryon;

wire dCache_m_pending;

// Per-operand operand-ready stall, flattened from a 4-way priority mux on
// the iD_is*Oprnd* selects. Each select contributes its operand set; the
// sets are OR-ed together per operand. iD_is3OprndD12 forces all three needs
// high, so the lone select overlap (an AMO op sets both iD_is3OprndD12 and
// iD_is2OprndD1) still yields the full 3-operand stall that the priority
// mux's is3OprndD12 leg produced -- exactly equivalent, shallower path.
wire iD_needsRd  = (iD_is3OprndD12 || iD_is2OprndD1 || iD_is1OprndD);
wire iD_needsRs1 = (iD_is3OprndD12 || iD_is2OprndD1 || iD_is2Oprnd12);
wire iD_needsRs2 = (iD_is3OprndD12 || iD_is2Oprnd12);

`ifdef PURV32ZFINX
// fflags/frm/fcsr (0x001/0x002/0x003). Drain-gated against in-flight FP ops below.
wire iD_isFcsrAccess = (iD_isCSR &&
	(iD_Iimm[11:0] == 12'h001 || iD_Iimm[11:0] == 12'h002 || iD_Iimm[11:0] == 12'h003));
`endif
`ifdef PURV32P
// vxsat (0x009). Drain-gated against in-flight P instructions below.
wire iD_isVxsatAccess = (iD_isCSR && iD_Iimm[11:0] == 12'h009);
`endif

wire iD_stalled = (!iD_eX_carryon ||
	(iD_isFenceOrFencei && dCache_m_pending) ||
	`ifdef PURV32M
	(iD_opImul_stb && iD_opImul_bsy) ||
	(iD_opIdiv_stb && iD_opIdiv_bsy) ||
	`endif
	`ifdef PUCLMULMC
	(iD_opClmul_stb && iD_opClmul_bsy) ||
	`endif
	`ifdef PURV32ZBB
	(iD_opZbb_stb && iD_opZbb_bsy) ||
	`endif
	`ifdef PURV32P
	(iD_opPsimd_stb && iD_opPsimd_bsy) ||
	// Drain the psimd unit before any vxsat access so that it observes the
	// saturation of every prior P instruction.
	(iD_isVxsatAccess && opPsimd_busy) ||
	`endif
	`ifdef PURV32ZFINX
	(iD_opFpu_stb && iD_opFpu_bsy) ||
	// Drain the FPU before any fcsr/frm/fflags access so it observes all prior FP
	// ops' merged flags (and a frm write only affects later ops).
	(iD_isFcsrAccess && opFpu_busy) ||
	`endif
	(iD_ldUnit_stb && iD_ldUnit_bsy) ||
	(iD_stUnit_stb && iD_stUnit_bsy) ||
	// Stall if any needed operand is locked.
	(iD_needsRd  && !iD_rdRdy)  ||
	(iD_needsRs1 && !iD_rs1Rdy) ||
	(iD_needsRs2 && !iD_rs2Rdy));

assign iF_iD_stalled = iD_stalled;

reg iD_flushed;

assign iF_iD_flushed = iD_flushed;

wire iD_carryon = (iD_flushed || !iD_stalled);

assign iF_iD_carryon = iD_carryon;

wire iD_en = (iD_carryon && !halted_o);

`ifdef PUPREDICTBRANCH
reg [2 -1 : 0] iD_predictBranch;
always_ff @(posedge clk_i) begin
	if (iD_en)
		iD_predictBranch <= iF_predictBranch;
end
`ifdef PUPREDICTGSHARE
reg [CLOG2BPTSETCNT -1 : 0] iD_bptWrIdx;
always_ff @(posedge clk_i) begin
	if (iD_en)
		iD_bptWrIdx <= iF_bptWrIdx;
end
`endif
`endif

`ifdef PUPREDICTRET
reg [(WORDBITSZ-2) -1 : 0] iD_predictRet;
always_ff @(posedge clk_i) begin
	if (iD_en)
		iD_predictRet <= iF_predictRet;
end
`endif

wire [CLOG2GPRCNT -1 : 0] _iF_rdId  = (iD_en ? iF_rdId  : iD_rdId);
wire [CLOG2GPRCNT -1 : 0] _iF_rs1Id = (iD_en ? iF_rs1Id : iD_rs1Id);
wire [CLOG2GPRCNT -1 : 0] _iF_rs2Id = (iD_en ? iF_rs2Id : iD_rs2Id);

`ifdef PUISSUELOCK
// gprRdy tracks the late results alone: a gpr is locked when a late-result
// instruction leaves the iDecoded stage, ie: once it is certain to execute,
// and unlocked when its result retires, hence nothing on a wrong path ever
// locks a gpr, and neither the branch comparison nor the i-cache hit reaches
// the scoreboard. The result of any other instruction is forwarded from the
// eXecuted stage, then from the WriteBack stage, hence is always ready. Which
// forwarding source an operand comes from, and whether it is ready, is
// registered a clockcycle ahead, from the ids that the iDecoded stage is about
// to hold, so that a register alone selects the operand.
wire [WORDBITSZ -1 : 0] iD_eX_rslt;
reg  [WORDBITSZ -1 : 0] iD_rW_rslt;
reg  [WORDBITSZ -1 : 0] iD_rs1_;
reg  [WORDBITSZ -1 : 0] iD_rs2_;
reg iD_rs1_fwdEX, iD_rs1_fwdRW, iD_rs1Rdy_;
reg iD_rs2_fwdEX, iD_rs2_fwdRW, iD_rs2Rdy_;
reg iD_rdRdy_;
assign iD_rs1 = (iD_rs1_fwdEX ? iD_eX_rslt : iD_rs1_fwdRW ? iD_rW_rslt : iD_rs1_);
assign iD_rs2 = (iD_rs2_fwdEX ? iD_eX_rslt : iD_rs2_fwdRW ? iD_rW_rslt : iD_rs2_);
assign iD_rdRdy  = iD_rdRdy_;
assign iD_rs1Rdy = iD_rs1Rdy_;
assign iD_rs2Rdy = iD_rs2Rdy_;
`else
wire _iF_use_rdId = (iD_en ? iF_use_rdId : iD_use_rdId);

wire iD_eX_rdId_isTrue;
wire [CLOG2GPRCNT -1 : 0] iD_eX_rdId;
wire [WORDBITSZ -1 : 0]   iD_eX_rslt;

wire iD_rdId_eq_iD_eX_rdId  = ((iD_rdId  == iD_eX_rdId) && iD_eX_rdId_isTrue);
wire iD_rs1Id_eq_iD_eX_rdId = ((iD_rs1Id == iD_eX_rdId) && iD_eX_rdId_isTrue);
wire iD_rs2Id_eq_iD_eX_rdId = ((iD_rs2Id == iD_eX_rdId) && iD_eX_rdId_isTrue);

reg iD_rW_rdId_isTrue;
reg [CLOG2GPRCNT -1 : 0] iD_rW_rdId;
reg [WORDBITSZ -1 : 0]   iD_rW_rslt;

wire iD_rdId_eq_iD_rW_rdId  = ((iD_rdId  == iD_rW_rdId) && iD_rW_rdId_isTrue);
wire iD_rs1Id_eq_iD_rW_rdId = ((iD_rs1Id == iD_rW_rdId) && iD_rW_rdId_isTrue);
wire iD_rs2Id_eq_iD_rW_rdId = ((iD_rs2Id == iD_rW_rdId) && iD_rW_rdId_isTrue);

reg [WORDBITSZ -1 : 0] iD_rs1_;
reg [WORDBITSZ -1 : 0] iD_rs2_;
assign iD_rs1 = (
	iD_rs1Id_eq_iD_eX_rdId ? iD_eX_rslt :
	iD_rs1Id_eq_iD_rW_rdId ? iD_rW_rslt :
	iD_rs1Id ? iD_rs1_ : {WORDBITSZ{1'b0}});
assign iD_rs2 = (
	iD_rs2Id_eq_iD_eX_rdId ? iD_eX_rslt :
	iD_rs2Id_eq_iD_rW_rdId ? iD_rW_rslt :
	iD_rs2Id ? iD_rs2_ : {WORDBITSZ{1'b0}});
// iD*_r*Rdy_ registers capture the availability of rd, rs1 and rs2
// registers when an instruction enters the iDecoded stage.
// iD*_r*Rdy__ registers become true when rd, rs1 and rs2 registers become
// available while the instruction is stalled at the iDecoded stage.
reg iD_rdRdy_,  iD_rdRdy__;
reg iD_rs1Rdy_, iD_rs1Rdy__;
reg iD_rs2Rdy_, iD_rs2Rdy__;
// rdy = (forwarded from EX or RWB) or (ready at entry) or (became ready while stalled).
assign iD_rdRdy  = (iD_rdId_eq_iD_eX_rdId  || iD_rdId_eq_iD_rW_rdId  || iD_rdRdy_  || iD_rdRdy__);
assign iD_rs1Rdy = (iD_rs1Id_eq_iD_eX_rdId || iD_rs1Id_eq_iD_rW_rdId || iD_rs1Rdy_ || iD_rs1Rdy__);
assign iD_rs2Rdy = (iD_rs2Id_eq_iD_eX_rdId || iD_rs2Id_eq_iD_rW_rdId || iD_rs2Rdy_ || iD_rs2Rdy__);
`endif

wire iD_insn_valid;

`include "./dcache.pu.sv"

`include "./memctrl.pu.sv"

`ifdef PUISSUELOCK
always_ff @(posedge clk_i) begin
	iD_rs1_ <= ((|_iF_rs1Id) ? gprDat[_iF_rs1Id] : {WORDBITSZ{1'b0}});
	iD_rs2_ <= ((|_iF_rs2Id) ? gprDat[_iF_rs2Id] : {WORDBITSZ{1'b0}});
end
`else
wire _iF_flushed = ((iD_en ? iF_flushed : iD_flushed) || iF_eX_JumpOrBranch_i);

always_ff @(posedge clk_i) begin
	iD_rs1_ <= gprDat[_iF_rs1Id];
	iD_rs2_ <= gprDat[_iF_rs2Id];
	iD_rdRdy_  <= gprRdy[_iF_rdId];
	iD_rs1Rdy_ <= gprRdy[_iF_rs1Id];
	iD_rs2Rdy_ <= gprRdy[_iF_rs2Id];
end

always_ff @(posedge clk_i) begin
	if (iD_en)
		iD_rdRdy__ <= 1'b0;
	else if (iD_rdRdy)
		iD_rdRdy__ <= 1'b1;
end

always_ff @(posedge clk_i) begin
	if (iD_en)
		iD_rs1Rdy__ <= 1'b0;
	else if (iD_rs1Rdy)
		iD_rs1Rdy__ <= 1'b1;
end

always_ff @(posedge clk_i) begin
	if (iD_en)
		iD_rs2Rdy__ <= 1'b0;
	else if (iD_rs2Rdy)
		iD_rs2Rdy__ <= 1'b1;
end
`endif

always_ff @(posedge clk_i) begin
	if (rst_i) begin
		iD_flushed <= 1;
	end else if (iD_en || excTriggered) begin
		iD_flushed <= (iF_flushed || iF_eX_JumpOrBranch_i);
	end
end

always_ff @(posedge clk_i) begin

	if (iD_en) begin

		iD_pc <= iF_pc;
		iD_insn <= iF_insn;

		iD_rdId  <= (iF_use_rdId ? iF_rdId : 5'd0);
		iD_rs1Id <= iF_rs1Id;
		iD_rs2Id <= iF_rs2Id;

		iD_Iimm <= iF_Iimm;
		//iD_Simm <= iF_Simm;
		//iD_Bimm <= iF_Bimm;
		iD_Uimm <= iF_Uimm;
		//iD_Jimm <= iF_Jimm;

		iD_func3 <= iF_func3;
		iD_func5 <= iF_func5;
		iD_func7 <= iF_func7;

		iD_pc_plus_INSNBITSzBy8 <= iF_pc_plus_INSNBITSzBy8;
		iD_pc_plus_iD_Bimm      <= iF_pc_plus_iF_Bimm;
		iD_pc_plus_iD_Uimm      <= iF_pc_plus_iF_Uimm;
		`ifndef PUPREDICTJAL
		iD_pc_plus_iD_Jimm      <= iF_pc_plus_iF_Jimm;
		`endif

		iD_isALUreg <= iF_isALUreg;
		//iD_isALUimm <= iF_isALUimm;
		iD_isBranch <= iF_isBranch;
		iD_isJALR   <= iF_isJALR;
		`ifndef PUPREDICTJAL
		iD_isJAL    <= iF_isJAL;
		`endif
		`ifdef PUPREDICTRET
		iD_isRet        <= iF_isRet;
		iD_isJALRnotRet <= iF_isJALRnotRet;
		iD_isCall       <= iF_isCall;
		`endif
		iD_isAUIPC  <= iF_isAUIPC;
		iD_isLUI    <= iF_isLUI;
		//iD_isLoad   <= iF_isLoad;
		iD_isStore  <= iF_isStore;
		iD_isSystem <= iF_isSystem;
		//iD_isAMO    <= iF_isAMO;
		`ifdef PURV32ZBA
		iD_isZba    <= iF_isZba;
		`endif
		`ifdef PURV32ZBS
		iD_isZbs <= iF_isZbs;
		`endif
		`ifdef PUCLMULSC
		iD_isZbc <= iF_isZbc;
		`endif

		iD_isFence         <= iF_isFence;
		iD_isFencei        <= iF_isFencei;
		iD_isFenceOrFencei <= iF_isFenceOrFencei;
		iD_isFenceWR       <= iF_isFenceWR;
		iD_isFenceSync     <= iF_isFenceSync;

		iD_isALUregOrBranch <= iF_isALUregOrBranch;
		iD_isJAlOrJALR <= iF_isJAlOrJALR;

		iD_addrImm <= iF_addrImm;

		iD_isEcall  <= iF_isEcall;
		iD_isEbreak <= iF_isEbreak;
		iD_isEret   <= iF_isEret;
		iD_isWfi    <= iF_isWfi;

		iD_isCSR <= iF_isCSR;

		`ifdef PURV32M
		iD_opImul_stb <= iF_opImul_stb;
		iD_opIdiv_stb <= iF_opIdiv_stb;
		`endif
		`ifdef PUCLMULMC
		iD_opClmul_stb <= iF_opClmul_stb;
		`endif
		`ifdef PURV32ZBB
		iD_opZbb_stb <= iF_opZbb_stb;
		`endif
		`ifdef PURV32P
		iD_opPsimd_stb <= iF_opPsimd_stb;
		`endif
		`ifdef PURV32ZFINX
		iD_opFpu_stb    <= iF_opFpu_stb;
		iD_opFpu_optype <= iF_opFpu_optype;
		`endif

		iD_isLr <= iF_isLr;
		iD_isSc <= iF_isSc;

		iD_isAMOonly <= iF_isAMOonly;

		iD_isLoadOrLr <= iF_isLoadOrLr;
		iD_isStoreOrScOrAMO <= iF_isStoreOrScOrAMO;

		iD_ldUnit_stb <= iF_ldUnit_stb;
		iD_stUnit_stb <= iF_stUnit_stb;

		iD_cancelLr <= iF_cancelLr;

		iD_isIllInsn <= iF_isIllInsn;

		iD_is3OprndD12 <= iF_is3OprndD12;
		iD_is2OprndD1  <= iF_is2OprndD1;
		iD_is2Oprnd12  <= iF_is2Oprnd12;
		iD_is1OprndD   <= iF_is1OprndD;

		iD_lateResultInsn <= iF_lateResultInsn;

		iD_use_rdId <= iF_use_rdId;
	end
end

////////////////////////////////////// EX (Execute) stage //////////////////////////////////////////////////

reg [WORDBITSZ -1 : 0] eX_pc;
reg [INSNBITSZ -1 : 0] eX_insn;

wire [WORDBITSZ -1 : 0] eX_aluArg1_i = iD_rs1;
wire [WORDBITSZ -1 : 0] eX_aluArg2_i = (iD_isALUregOrBranch ? iD_rs2 : iD_Iimm);

// The adder is used by both arithmetic instructions and JALR.
wire [WORDBITSZ -1 : 0] eX_aluPlus_i = (eX_aluArg1_i + eX_aluArg2_i);

// Use a single (WORDBITSZ+1) bits subtract to do subtraction and all non-branch comparisons.
wire [(WORDBITSZ+1) -1 : 0] eX_aluMinus_i = (({1'b1, ~eX_aluArg2_i} + {1'b0, eX_aluArg1_i}) + 1'b1);
wire eX_lt_i = (
	(eX_aluArg1_i[WORDBITSZ-1] ^ eX_aluArg2_i[WORDBITSZ-1]) ?
		eX_aluArg1_i[WORDBITSZ-1] : eX_aluMinus_i[WORDBITSZ]);
wire eX_ltu_i = eX_aluMinus_i[WORDBITSZ];
// Dedicated branch comparator: resolves BEQ/BNE/BLT/BGE/BLTU/BGEU without
// waiting on the shared subtract eX_aluMinus_i (nor its fanout), shortening the
// branch-resolution path that gates the fetch redirect and the gpr scoreboard.
wire eX_eq_i    = (eX_aluArg1_i == eX_aluArg2_i);
wire eX_brLt_i  = ($signed(eX_aluArg1_i) < $signed(eX_aluArg2_i));
wire eX_brLtu_i = (eX_aluArg1_i < eX_aluArg2_i);

function automatic bit [WORDBITSZ -1 : 0] reverseBits;
	input bit [WORDBITSZ -1 : 0] bits;
	for (int i = 0; i < WORDBITSZ; ++i)
		reverseBits[i] = bits[(WORDBITSZ -1) - i];
endfunction

wire [WORDBITSZ -1 : 0] eX_aluShift_i_ = ((iD_func3 == 3'b001) ? reverseBits(eX_aluArg1_i) : eX_aluArg1_i);
wire [WORDBITSZ -1 : 0] eX_aluShift_i = // Single shifter for left and right shifts.
	($signed({iD_func7[5] & eX_aluArg1_i[WORDBITSZ-1], eX_aluShift_i_}) >>> eX_aluArg2_i[4:0]);

`ifdef PURV32ZBA
// Zba sh1add/sh2add/sh3add: (rs1 << iD_func3[2:1]) + rs2.
wire [WORDBITSZ -1 : 0] eX_aluShadd_i = ((eX_aluArg1_i << iD_func3[2:1]) + eX_aluArg2_i);
`endif

`ifdef PURV32ZBS
// Zbs single-bit ops. The bit index, rs2[4:0] (OP) or iD_Iimm[4:0] (OP-IMM), is the spec's
// (bit & (XLEN-1)) and equals the shift amount; its own select keeps the mask off those nets.
wire [5         -1 : 0] eX_zbsBit_i  = (iD_isALUreg ? eX_aluArg2_i[4:0] : iD_Iimm[4:0]);
wire [WORDBITSZ -1 : 0] eX_zbsMask_i = ({{(WORDBITSZ-1){1'b0}}, 1'b1} << eX_zbsBit_i);
// bext/bexti, (rs1 >> bit) & 1, is bit 0 of the shifter, whose input is not reversed
// for func3 101 and whose amount is that bit index. The op is selected on two bits,
// which iF_isZbs makes exact, as it admits no other encoding: func7 0110100 binv,
// 0100100 bclr (func3 001), 0010100 bset, 0100100 bext (func3 101).
wire eX_zbsSel1_i = (iD_func7[5] && !iD_func3[2]); // binv/bclr.
wire [WORDBITSZ -1 : 0] eX_zbsOut_i = (eX_zbsSel1_i ?
	(iD_func7[4] ? (eX_aluArg1_i ^  eX_zbsMask_i)    // binv/binvi
	             : (eX_aluArg1_i & ~eX_zbsMask_i)) : // bclr/bclri
	(iD_func7[4] ? (eX_aluArg1_i |  eX_zbsMask_i)    // bset/bseti
	             : {{(WORDBITSZ-1){1'b0}}, eX_aluShift_i[0]})); // bext/bexti
`endif

reg [WORDBITSZ -1 : 0] eX_aluOut_i; // ### comb-block-reg.
always_comb begin
	case (iD_func3)
	3'b000: eX_aluOut_i = ((iD_isALUreg && iD_func7[5]) ? eX_aluMinus_i[WORDBITSZ-1:0] : eX_aluPlus_i);
	3'b001: eX_aluOut_i = reverseBits(eX_aluShift_i);
	3'b010: eX_aluOut_i = {{(WORDBITSZ-1){1'b0}}, eX_lt_i};
	3'b011: eX_aluOut_i = {{(WORDBITSZ-1){1'b0}}, eX_ltu_i};
	3'b100: eX_aluOut_i = (eX_aluArg1_i ^ eX_aluArg2_i);
	3'b101: eX_aluOut_i = eX_aluShift_i;
	3'b110: eX_aluOut_i = (eX_aluArg1_i | eX_aluArg2_i);
	3'b111: eX_aluOut_i = (eX_aluArg1_i & eX_aluArg2_i);
	endcase
end

reg [WORDBITSZ -1 : 0] eX_csrOut_i; // ### comb-block-reg.

wire [WORDBITSZ -1 : 0] eX_StoreCondOut_i;

`ifdef PUCLMULSC
// Single-cycle clmul: a combinational AND/XOR tree in EX, on the eX_rslt_i forwarding cone, as the
// carry-less product has no carry chains (clmul.sv's 2-cycle unit is not built in this mode). Its
// operands are held null but for a clmul, which alone reads it, else it switches on every instruction.
function automatic [(WORDBITSZ*2) -1 : 0] clmulFull (
		input [WORDBITSZ -1 : 0] a, input [WORDBITSZ -1 : 0] b);
	integer i;
	reg [(WORDBITSZ*2) -1 : 0] p;
	begin
		p = {(WORDBITSZ*2){1'b0}};
		for (i = 0; i < WORDBITSZ; i = i + 1)
			p = p ^ (b[i] ? ({{WORDBITSZ{1'b0}}, a} << i) : {(WORDBITSZ*2){1'b0}});
		clmulFull = p;
	end
endfunction
wire [(WORDBITSZ*2) -1 : 0] eX_clmulFull_i = clmulFull((eX_aluArg1_i & {WORDBITSZ{iD_isZbc}}), (eX_aluArg2_i & {WORDBITSZ{iD_isZbc}}));
reg [WORDBITSZ -1 : 0] eX_clmulOut_i; // ### comb-block-reg.
always_comb begin
	case (iD_func3[1:0])
	2'b11:   eX_clmulOut_i = eX_clmulFull_i[(WORDBITSZ*2)-1 : WORDBITSZ];   // clmulh
	2'b10:   eX_clmulOut_i = eX_clmulFull_i[(WORDBITSZ*2)-2 : WORDBITSZ-1]; // clmulr
	default: eX_clmulOut_i = eX_clmulFull_i[WORDBITSZ-1 : 0];               // clmul
	endcase
end
`endif

reg [WORDBITSZ -1 : 0] eX_rslt_i; // ### comb-block-reg.
always_comb begin
	if      (iD_isJAlOrJALR) eX_rslt_i = iD_pc_plus_INSNBITSzBy8;
	else if (iD_isLUI)       eX_rslt_i = iD_Uimm;
	else if (iD_isAUIPC)     eX_rslt_i = iD_pc_plus_iD_Uimm;
	else if (iD_isCSR)       eX_rslt_i = eX_csrOut_i;
	else if (iD_isSc)        eX_rslt_i = eX_StoreCondOut_i;
	`ifdef PURV32ZBA
	else if (iD_isZba)       eX_rslt_i = eX_aluShadd_i;
	`endif
	`ifdef PURV32ZBS
	else if (iD_isZbs)       eX_rslt_i = eX_zbsOut_i;
	`endif
	`ifdef PUCLMULSC
	else if (iD_isZbc)       eX_rslt_i = eX_clmulOut_i;
	`endif
	else                     eX_rslt_i = eX_aluOut_i;
end

reg eX_takeBranch_i; // ### comb-block-reg.
always_comb begin
	case (iD_func3)
	3'b000:  eX_takeBranch_i = eX_eq_i;
	3'b001:  eX_takeBranch_i = !eX_eq_i;
	3'b100:  eX_takeBranch_i = eX_brLt_i;
	3'b101:  eX_takeBranch_i = !eX_brLt_i;
	3'b110:  eX_takeBranch_i = eX_brLtu_i;
	3'b111:  eX_takeBranch_i = !eX_brLtu_i;
	default: eX_takeBranch_i = 1'b0;
	endcase
end

`ifdef PUPREDICTBRANCH
wire [2 -1 : 0] eX_predictBranch_i = iD_predictBranch;
`else
wire [2 -1 : 0] eX_predictBranch_i = 2'b00;
`endif
wire _eX_takeBranch_i = (eX_takeBranch_i ^ eX_predictBranch_i[1]);

`ifdef PUPREDICTRET
wire eX_predictRetMiss_i = (iD_predictRet != eX_aluPlus_i[WORDBITSZ-1:2]);
`endif

reg eX_rdId_isTrue;
reg [CLOG2GPRCNT -1 : 0] eX_rdId;
reg [WORDBITSZ -1 : 0]   eX_rslt;

wire eX_rW_stalled;
wire eX_rW_carryon;

// The Execute state does not need to stall if there is no
// RegisterWriteBack to do (ie: when eX_rdId_isTrue false).
wire eX_stalled = (!eX_rW_carryon && eX_rdId_isTrue);

// Jumps or Branchs are triggered only at the iDecoded stage.
// Interrupts and exceptions set eX_flushed_i to prevent eXecution.
wire eX_flushed_i = (iD_flushed || iD_stalled);
reg eX_flushed;

wire eX_carryon = (!eX_stalled);

assign iD_eX_carryon = eX_carryon;

wire eX_en = (eX_carryon && !halted_o);

wire iD_insn_valid_ = (!eX_flushed_i && eX_en);
assign iD_insn_valid = (iD_insn_valid_ && !excTriggered);

`ifdef PUPREDICTBRANCH
reg [2 -1 : 0] bpt_i; // ### comb-block-reg.
always_comb begin
	case ({eX_takeBranch_i, eX_predictBranch_i})
	3'b000:  bpt_i = 2'b00;
	3'b001:  bpt_i = 2'b00;
	3'b010:  bpt_i = 2'b01;
	3'b011:  bpt_i = 2'b10;
	3'b100:  bpt_i = 2'b01;
	3'b101:  bpt_i = 2'b10;
	3'b110:  bpt_i = 2'b11;
	default: bpt_i = 2'b11;
	endcase
end
always_ff @(posedge clk_i) begin
	if (iD_isBranch && iD_insn_valid)
`ifdef PUPREDICTGSHARE
		bpt[iD_bptWrIdx] <= bpt_i;
`else
		bpt[iD_pc[CLOG2INSNBITSZBY8+:CLOG2BPTSETCNT]] <= bpt_i;
`endif
end
`ifdef PUPREDICTGSHARE
// Non-speculative global history: shift in each branch's resolved outcome.
always_ff @(posedge clk_i) begin
	if (rst_i)
		ghr <= 0;
	else if (iD_isBranch && iD_insn_valid)
		ghr <= {ghr[GHRSZ-2:0], eX_takeBranch_i};
end
`endif
`endif

`ifdef PUPREDICTRET
always_ff @(posedge clk_i) begin
	if (iD_insn_valid) begin
		if (iD_isCall) begin
			ras0 <= iD_pc_plus_INSNBITSzBy8[WORDBITSZ-1:2];
			ras1 <= ras0;
			ras2 <= ras1;
			ras3 <= ras2;
			ras4 <= ras3;
			ras5 <= ras4;
			ras6 <= ras5;
			ras7 <= ras6;
		end else if (iD_isRet) begin
			ras0 <= ras1;
			ras1 <= ras2;
			ras2 <= ras3;
			ras3 <= ras4;
			ras4 <= ras5;
			ras5 <= ras6;
			ras6 <= ras7;
			// Must stay disabled: duplicating ras7 insure a predicted return
			// address is one already executed from; furthermore null is unmapped.
			//ras7 <= {(WORDBITSZ-2){1'b0}};
		end
	end
end
`endif

wire eX_JumpOrBranch_i = (excTriggered || ((
	iD_isFencei || iD_isEret ||
	`ifndef PUPREDICTJAL
	iD_isJAL ||
	`endif
	`ifdef PUPREDICTRET
	(iD_isRet && eX_predictRetMiss_i) ||
	iD_isJALRnotRet ||
	`else
	iD_isJALR ||
	`endif
	(iD_isBranch && _eX_takeBranch_i))
	// iD_insn_valid_ (not iD_insn_valid) is used here: the outer `excTriggered ||`
	// makes the inner `&& !excTriggered` carried by iD_insn_valid redundant
	// (a || (b && !a) == a || b), so excTriggered stays off this inner AND cone
	// and only reaches the final OR. The redirect address already prioritizes
	// excTvec on excTriggered, so behaviour is unchanged.
	&& iD_insn_valid_));

assign iF_eX_JumpOrBranch_i = eX_JumpOrBranch_i;

`ifdef PUEARLYREDIRECTFETCH
// A branch misprediction is the only redirect cause fetched early. iD_insn_valid_
// is required and is not implied by the two terms before it: without it, a
// mispredicting branch held at the iDecoded stage steers the read to its target
// while no redirect fires, and iF_pc then pairs the target's instruction with the
// sequential pc, ie: executes the target under the wrong address.
wire eX_earlyFetch_i = ((iD_isBranch && _eX_takeBranch_i) && iD_insn_valid_);
assign iF_eX_earlyFetch_i = eX_earlyFetch_i;
`endif

wire [WORDBITSZ -1 : 0] excTvec;
wire [WORDBITSZ -1 : 0] eX_JumpOrBranchAddr_i = (
	excTriggered ? excTvec :
	iD_isEret ? (csrCurPrivIsS ? csrSepc : csrMepc) :
	iD_isBranch ? (eX_takeBranch_i ? iD_pc_plus_iD_Bimm : iD_pc_plus_INSNBITSzBy8) :
	`ifndef PUPREDICTJAL
	iD_isJAL ? iD_pc_plus_iD_Jimm :
	`endif
	iD_isJALR ? {eX_aluPlus_i[WORDBITSZ-1:1], 1'b0} :
	/* iD_isFencei */ iD_pc_plus_INSNBITSzBy8);

assign iF_eX_JumpOrBranchAddr_i = eX_JumpOrBranchAddr_i;

`ifdef PUEARLYREDIRECTFETCH
// The anti-prediction of the two registered candidates, which is what
// eX_JumpOrBranchAddr_i above reduces to whenever eX_earlyFetch_i is true, since
// a misprediction means eX_takeBranch_i == !eX_predictBranch_i[1]. Selecting on
// the registered prediction rather than on eX_takeBranch_i keeps the gpr compare
// off the read address itself, leaving it only on the mux select. With
// PUPREDICTBRANCH off, eX_predictBranch_i is null and this folds to the taken
// target, which is then the only case eX_earlyFetch_i can be true for.
wire [WORDBITSZ -1 : 0] eX_earlyFetchAddr_i = (
	eX_predictBranch_i[1] ? iD_pc_plus_INSNBITSzBy8 : iD_pc_plus_iD_Bimm);
assign iF_eX_earlyFetchAddr_i = eX_earlyFetchAddr_i;
`endif

assign dCache_invd_w = (iD_isFence  && iD_insn_valid);
assign iCache_invd_w = (iD_isFencei && iD_insn_valid);

reg eX_JumpOrBranch;
always_ff @(posedge clk_i) begin
	if (rst_i || excTriggered) begin
		eX_flushed <= 1;
		eX_JumpOrBranch <= 1;
	end else if (eX_en) begin
		eX_flushed <= eX_flushed_i;
		eX_JumpOrBranch <= eX_JumpOrBranch_i;
	end
end

`ifndef PUISSUELOCK
reg rdWasLocked;
`endif

reg eX_isExc;
reg eX_lateResultInsn;
always_ff @(posedge clk_i) begin
	if (eX_en || excTriggered) begin
		eX_pc   <= iD_pc;
		eX_insn <= iD_insn;
		eX_isExc <= excTriggered;
		eX_lateResultInsn <= iD_lateResultInsn;
		// For a lateResult instruction being interrupted by an exception,
		// eX_rdId_isTrue must be set true so that the gpr can be unlocked.
		// Also, when there is an exception and the gpr was already locked when
		// it got locked, eX_rdId_isTrue must be set null so that the gpr gets
		// unlocked by the lateResult instruction that locked it.
`ifdef PUISSUELOCK
		// An interrupted instruction locked nothing, hence has nothing to unlock.
		if (iD_flushed || iD_lateResultInsn || iD_stalled || excTriggered) begin
`else
		if (iD_flushed || ((iD_lateResultInsn || iD_stalled) && !excTriggered) ||
			(excTriggered && rdWasLocked)) begin
`endif
			eX_rdId_isTrue <= 1'b0;
			eX_rdId <= 5'd0;
		end else begin
			eX_rdId_isTrue <= (|iD_rdId);
			eX_rdId <= iD_rdId;
		end
		// When there is an exception, eX_rslt is never used: eX_isExc
		// suppresses its write to the gpr, and decode is flushed in every
		// clockcycle that it is forwarded, through iD_eX_rslt and then
		// through iD_rW_rslt.
		eX_rslt <= eX_rslt_i;
	end
end

////////////////////////////////////// RWB (Register WriteBack) stage //////////////////////////////////////

`ifdef SIMULATION
reg [WORDBITSZ -1 : 0] rW_pc;
reg [INSNBITSZ -1 : 0] rW_insn;
`endif

reg                      rW_we_i;  // ### comb-block-reg.
reg [CLOG2GPRCNT -1 : 0] rW_idx_i; // ### comb-block-reg.
reg [WORDBITSZ -1 : 0]   rW_dat_i; // ### comb-block-reg.

`ifdef PUISSUELOCK
assign iD_eX_rslt         = eX_rslt;
`elsif PUFWDALL
// (|rW_idx_i): x0 guard -- a multicycle result retiring into rd == x0 must not be forwarded.
assign iD_eX_rdId_isTrue  = (rW_we_i && (|rW_idx_i));
assign iD_eX_rdId         = rW_idx_i;
assign iD_eX_rslt         = rW_dat_i;
`else
assign iD_eX_rdId_isTrue  = eX_rdId_isTrue;
assign iD_eX_rdId         = eX_rdId;
assign iD_eX_rslt         = eX_rslt;
`endif

`ifdef PURV32M
reg rW_opImul_done; // ### comb-block-reg.
reg rW_opIdiv_done; // ### comb-block-reg.
`endif
`ifdef PUCLMULMC
reg rW_opClmul_done; // ### comb-block-reg.
`endif
`ifdef PURV32ZBB
reg rW_opZbb_done; // ### comb-block-reg.
`endif
`ifdef PURV32P
reg rW_opPsimd_done; // ### comb-block-reg.
`endif
`ifdef PURV32ZFINX
reg rW_opFpu_done; // ### comb-block-reg.
`endif

// The pipeline has WriteBack priority; load/MUL/DIV hold their result and retire
// in cycles the pipeline yields the WriteBack slot, so the pipeline never stalls
// for WriteBack (back-pressure now lives at issue: iD_op*_bsy and load max_pending).
wire rW_pipeWrites   = (eX_rdId_isTrue && !halted_o); // pipeline takes the slot this cycle.
`ifdef PULOADOWNSLOT
`ifndef PUISSUELOCK
`PULOADOWNSLOT_requires_PUISSUELOCK
`endif
wire ldOwn_slot; // set in lsu.pu.sv
wire ldOwn_done; // set in lsu.pu.sv
wire rW_isMulticycle = (ldOwn_slot ? ldOwn_done : (rW_we_i && !rW_pipeWrites));
`else
wire rW_isMulticycle = (rW_we_i && !rW_pipeWrites);   // a multicycle result retires this cycle.
`endif

`ifdef PURV32M
`include "./imul.pu.sv"
`include "./idiv.pu.sv"
`endif
`ifdef PUCLMULMC
`include "./clmul.pu.sv"
`endif
`ifdef PURV32ZBB
`include "./zbb.pu.sv"
`endif
`ifdef PURV32P
`include "./psimd.pu.sv"
`endif
`ifdef PURV32ZFINX
`include "./fpu.pu.sv"
`endif
`include "./lsu.pu.sv"

// A completed multicycle result is held: precisely gates async traps so a held result is
// not lost into the trap handler's context (it must retire before the trap). Uses the
// exact "held load result" (ldUnit_respHeld) rather than the whole load lifetime, so a
// trap is blocked only while a result is actually waiting to retire, not while a load is
// merely in flight. MUL/DIV done already mean "result held".
wire rW_multicyclePending = (
	ldUnit_respHeld
	`ifdef PURV32M
	|| opImul_done || opIdiv_done
	`endif
	`ifdef PUCLMULMC
	|| opClmul_done
	`endif
	`ifdef PURV32ZBB
	|| opZbb_done
	`endif
	`ifdef PURV32P
	|| opPsimd_done
	`endif
	`ifdef PURV32ZFINX
	|| opFpu_done
	`endif
	);

`include "./sys.pu.sv"

`ifdef PULOADOWNSLOT
// csrInstret counts a retiring multicycle result a clockcycle after it retires, so that the
// cache-tag test, which tells whether a load retires, does not reach that counter; the
// result was counted later than its instruction already.
reg eX_rW_stalled_r;
always_ff @(posedge clk_i)
	eX_rW_stalled_r <= (!rst_i && rW_isMulticycle);
assign eX_rW_stalled = eX_rW_stalled_r;
`else
assign eX_rW_stalled = rW_isMulticycle; // csrInstret counts a retiring multicycle result.
`endif
assign eX_rW_carryon = 1'b1;            // eX never stalls for WriteBack.

wire rW_carryon = (!rW_isMulticycle);

always_comb begin

	rW_we_i  = 0;
	rW_idx_i = 0;
	rW_dat_i = 0;

	`ifdef PURV32M
	rW_opImul_done = 0;
	rW_opIdiv_done = 0;
	`endif
	`ifdef PUCLMULMC
	rW_opClmul_done = 0;
	`endif
	`ifdef PURV32ZBB
	rW_opZbb_done = 0;
	`endif
	`ifdef PURV32P
	rW_opPsimd_done = 0;
	`endif
	`ifdef PURV32ZFINX
	rW_opFpu_done = 0;
	`endif

	// Pipeline has priority; load/MUL/DIV retire only when the pipeline yields the
	// slot (rW_pipeWrites false). MUL/DIV hold via their ostb/ordy handshake; a
	// completed load is held in the dCache response skidbuf via dCache_m_bsy_i.
`ifdef PULOADOWNSLOT
	if (ldOwn_slot) begin // rW_pipeWrites is then null.
		rW_we_i  = 1;
		rW_idx_i = ldOwn_rIdx;
		rW_dat_i = ldOwn_dato;
	end else
`endif
	if (rW_pipeWrites) begin
		rW_we_i  = 1;
		rW_idx_i = eX_rdId;
		rW_dat_i = eX_rslt;
	end else if (ldUnit_memAck) begin
		rW_we_i  = 1;
		rW_idx_i = ldUnit_rqsts_rIdx;
		rW_dat_i = ldUnit_rqsts_dato;
	`ifdef PURV32M
	end else if (opImul_done) begin
		rW_we_i  = 1;
		rW_idx_i = opImul_rIdx;
		rW_dat_i = opImul_rslt;
		rW_opImul_done = 1;
	end else if (opIdiv_done) begin
		rW_we_i  = 1;
		rW_idx_i = opIdiv_rIdx;
		rW_dat_i = opIdiv_rslt;
		rW_opIdiv_done = 1;
	`endif
	`ifdef PUCLMULMC
	end else if (opClmul_done) begin
		rW_we_i  = 1;
		rW_idx_i = opClmul_rIdx;
		rW_dat_i = opClmul_rslt;
		rW_opClmul_done = 1;
	`endif
	`ifdef PURV32ZBB
	end else if (opZbb_done) begin
		rW_we_i  = 1;
		rW_idx_i = opZbb_rIdx;
		rW_dat_i = opZbb_rslt;
		rW_opZbb_done = 1;
	`endif
	`ifdef PURV32P
	end else if (opPsimd_done) begin
		rW_we_i  = 1;
		rW_idx_i = opPsimd_rIdx;
		rW_dat_i = opPsimd_rslt;
		rW_opPsimd_done = 1;
	`endif
	`ifdef PURV32ZFINX
	end else if (opFpu_done) begin
		rW_we_i  = 1;
		rW_idx_i = opFpu_rIdx;
		rW_dat_i = opFpu_rslt;
		rW_opFpu_done = 1;
	`endif
	end
end

// Used to prevent jalr and jal (without PUPREDICTJAL) from writing
// their return address when they generated a misaligned exception.
wire eX_isExc0_i = (excTriggered && excCause == {1'b0, 16'd0} && eX_JumpOrBranch);
// Wherever eX_isExc0_i is used, eX_isExc is used to prevent csr and
// jal (with PUPREDICTJAL) from writing their destination register
// when they generated a misaligned exception.
// eX_isExc is raised when iD_pc was at the exception causing instruction
// when excTriggered was high.
// eX_isExc0_i is raised when iD_pc was at the instruction following
// the exception causing instruction when excTriggered was high.

`ifdef PUISSUELOCK
// Mirror the WriteBack arbiter; iD_rs1_fwdRW and iD_rs2_fwdRW tell whether it is used.
always_ff @(posedge clk_i)
	iD_rW_rslt <= rW_dat_i;
`else
always_ff @(posedge clk_i) begin
	// Mirror the WriteBack arbiter (pipeline priority): capture the pipeline result
	// when it retires, else the load/MUL/DIV result on the cycle it actually retires
	// (rW_isMulticycle), so iD_rW_* always matches what was written to gprDat.
	if (rW_pipeWrites && !eX_isExc && !eX_isExc0_i) begin
		/* Considering the instruction sequence below, the check below
		prevents the result of `add a3,a3,a1` to be forwarded to `jr a3`,
		when the result of `lw a3,0(a3)` should be used but has been deferred
		due to being from a multi-cycle instruction.
		add     a3,a3,a1
		lw      a3,0(a3)       (Multi-cycle instruction)
		jr      a3                                                        */
		if (!iD_flushed && !iD_stalled && iD_lateResultInsn && eX_rdId == iD_rdId) begin
			iD_rW_rdId_isTrue <= 1'b0;
			iD_rW_rdId <= {CLOG2GPRCNT{1'b0}};
		end else begin
			iD_rW_rdId_isTrue <= 1'b1;
			iD_rW_rdId <= eX_rdId;
		end
		iD_rW_rslt <= eX_rslt;
	end else if (rW_isMulticycle) begin
		/* Same guard as the pipeline-result path above, but for a retiring
		load/MUL/DIV: if the instruction now in iD is itself a lateResult
		producer of the same gpr, this retiring result is already superseded
		and must NOT be captured into iD_rW (else it would be forwarded to a
		later consumer that should use the younger producer's value). Two
		stacked late producers of one gpr (e.g. `lw a5,..` then `mul a5,a5,..`)
		can coexist in the forwarding window under PUFWDALL, which issues the
		younger one the same cycle the older retires; the !iD_stalled term keeps
		this inert in the default (non-PUFWDALL) timing where the younger is
		still stalled at the older's retire cycle. */
		if (!iD_flushed && !iD_stalled && iD_lateResultInsn && rW_idx_i == iD_rdId) begin
			iD_rW_rdId_isTrue <= 1'b0;
			iD_rW_rdId <= {CLOG2GPRCNT{1'b0}};
		end else begin
			// (|rW_idx_i): x0 guard -- a multicycle op can have rd == x0 (lw/div/amo* x0,...).
			iD_rW_rdId_isTrue <= (|rW_idx_i);
			iD_rW_rdId <= rW_idx_i;
		end
		iD_rW_rslt <= rW_dat_i;
	end else if (halted_o) begin
	end else if (eX_isExc) begin
		// iD_rW_rdId_isTrue and iD_rW_rdId values are needed
		// to properly unlock the gpr of the interrupted instruction.
		// iD_rW_rslt is the result value of the interrupted instruction,
		// which is never used, cf. eX_rslt.
		iD_rW_rdId_isTrue <= (|eX_rdId);
		iD_rW_rdId <= eX_rdId;
		iD_rW_rslt <= eX_rslt;
	end else begin
		iD_rW_rdId_isTrue <= 1'b0;
		iD_rW_rdId <= {CLOG2GPRCNT{1'b0}};
	end
end
`endif

always_ff @(posedge clk_i) begin
`ifdef PULOADOWNSLOT
	// The word of a load retiring in its own slot is written whether it hits or not, hence the
	// cache-tag test, which rW_isMulticycle reads, does not reach this enable.
	if (rst_i || (rW_we_i && (!rW_pipeWrites || (!eX_isExc && !eX_isExc0_i))))
`else
	if (rst_i || (rW_we_i && (rW_isMulticycle || (!eX_isExc && !eX_isExc0_i))))
`endif
		gprDat[rst_i ? 2 : rW_idx_i] <= (rst_i ? spval_i : rW_dat_i);
end

`ifdef PUISSUELOCK
wire gprLock   = (iD_lateResultInsn && iD_insn_valid && (|iD_rdId));
wire gprUnlock = rW_isMulticycle;
always_ff @(posedge clk_i) begin
	if (rst_i)
		gprRdy <= {GPRCNT{1'b1}};
	else begin
		if (gprUnlock)
			gprRdy[rW_idx_i] <= 1'b1;
		if (gprLock) // Applied last: a gpr locked this clockcycle wins a same-index unlock.
			gprRdy[iD_rdId] <= 1'b0;
	end
end
// The instruction leaving the iDecoded stage, which can only leave as another
// enters, writes the gpr which that entering reads, hence the comparison is
// against the ids of the instruction fetched; it leaves while iD_insn_valid_.
wire iF_rdId_eq_iD_rdId  = (iF_rdId  == iD_rdId);
wire iF_rs1Id_eq_iD_rdId = (iF_rs1Id == iD_rdId);
wire iF_rs2Id_eq_iD_rdId = (iF_rs2Id == iD_rdId);
wire iD_fwdable = (iD_insn_valid_ && !iD_lateResultInsn && (|iD_rdId));
wire _iF_rdId_eq_rW_idx  = (_iF_rdId  == rW_idx_i);
wire _iF_rs1Id_eq_rW_idx = (_iF_rs1Id == rW_idx_i);
wire _iF_rs2Id_eq_rW_idx = (_iF_rs2Id == rW_idx_i);
wire rW_fwdable = (rW_we_i && (|rW_idx_i));
always_ff @(posedge clk_i) begin
	iD_rs1_fwdEX <= (iD_fwdable && iF_rs1Id_eq_iD_rdId);
	iD_rs2_fwdEX <= (iD_fwdable && iF_rs2Id_eq_iD_rdId);
	iD_rs1_fwdRW <= (rW_fwdable && _iF_rs1Id_eq_rW_idx);
	iD_rs2_fwdRW <= (rW_fwdable && _iF_rs2Id_eq_rW_idx);
	iD_rdRdy_  <= (!(gprLock && iF_rdId_eq_iD_rdId)  && (gprRdy[_iF_rdId]  || (gprUnlock && _iF_rdId_eq_rW_idx)));
	iD_rs1Rdy_ <= (!(gprLock && iF_rs1Id_eq_iD_rdId) && (gprRdy[_iF_rs1Id] || (gprUnlock && _iF_rs1Id_eq_rW_idx)));
	iD_rs2Rdy_ <= (!(gprLock && iF_rs2Id_eq_iD_rdId) && (gprRdy[_iF_rs2Id] || (gprUnlock && _iF_rs2Id_eq_rW_idx)));
end
`else
wire gprLock = (_iF_use_rdId && !_iF_flushed);

wire gprUnlock = (
	rW_we_i && /* Do not unlock a gpr if it has just been locked; note that we
	are at the eXecuted stage, hence the reason why only *_rdId from previous
	stages are checked. The "about to be locked" case (gprLock && _iF_rdId ==
	rW_idx_i) is NOT excluded here; it is resolved by ordering the lock last in
	the gprRdy update below (a gpr locked this cycle wins a same-index unlock).
	This keeps the i-cache-hit-gated gprLock off the gprUnlock timing cone. */
	!(!iD_flushed && iD_rdId == rW_idx_i && !excTriggered));

always_ff @(posedge clk_i) begin
	if (rst_i)
		gprRdy <= {GPRCNT{1'b1}};
	else begin
		if (gprUnlock)
			gprRdy[rW_idx_i] <= 1'b1;
		if (gprLock) // Applied last: a gpr locked this cycle wins a same-index unlock.
			gprRdy[_iF_rdId] <= 1'b0;
	end
end

// Capture whether a gpr was already locked when it got locked.
always_ff @(posedge clk_i) begin
	if (iD_en && gprLock)
		/* The carve-out above assumes that a same-index writeback releases the
		gpr, but gprUnlock holds that release back whenever the instruction
		leaving the iDecoded stage owns the same gpr; the gpr then stays locked
		and rdWasLocked must stay true. Without the second term, admitting a
		third writer of a gpr on the cycle an older writer retired dropped the
		lock of a lateResult instruction still in flight, and the exception
		fix-up below released a gpr it did not own, losing the in-flight result
		into the trap handler's context. Reusing gprUnlock here would be
		equivalent, but it is compared against _iF_rdId rather than rW_idx_i,
		which is the late signal on this flop's cone, and gprUnlock's
		!excTriggered is left out: excTriggered forces _iF_flushed through
		iF_eX_JumpOrBranch_i, hence !gprLock, so this is never sampled with
		excTriggered true. The two comparisons agree wherever the term is
		consulted, since it only matters when _iF_rdId == rW_idx_i. */
		rdWasLocked <= ((!gprRdy[_iF_rdId] && (!rW_we_i || (_iF_rdId != rW_idx_i))) ||
			(!iD_flushed && (iD_rdId == _iF_rdId)));
	else if (rdWasLocked && rW_we_i && iD_rdId == rW_idx_i)
		rdWasLocked <= 1'b0;
end
`endif

`ifdef SIMULATION
always_ff @(posedge clk_i) begin
	if (rW_carryon) begin
		rW_pc   <= eX_pc;
		rW_insn <= eX_insn;
	end
end
`endif

`ifdef SIMULATION_MONITOR
// Report a gpr advertised ready in gprRdy while a late result still owns it.
// The scoreboard guarantees a single legitimate producer per register, so a gpr
// locked by a load/AMO/MUL/DIV/clmul/zbb/fpu must stay locked until that result
// retires; the exception fix-up above leaves the unlock to the lateResult
// instruction that owns the gpr, keyed on rdWasLocked. A violation here means an
// interrupted instruction released a gpr it did not own, so the trap handler
// stops stalling on it, reads a stale value, and the in-flight result lands in
// the handler's context instead of the interrupted code's.
// gprLateOwners counts the late results in flight per gpr; the count is used
// instead of a bit so that a stacked producer cannot mask a leak. x0 is skipped:
// it is never locked (gprLock needs a non-null rd) although a late result can
// target it (lw/div/amo* x0), so it is excluded on both the dispatch and the
// retirement side to keep the count balanced.
// gprLateOwners counts the late results in flight per gpr; a count rather than a
// bit, so that a second producer admitted after a premature unlock cannot mask
// the first one still being in flight.
integer gprLateOwners [GPRCNT];
integer gprLateOwnersCmbIdx;
integer gprLateOwnersSeqIdx;
integer gprLateOwnersEndIdx;
integer gprLateOwnersFires;
reg [GPRCNT -1 : 0] gprLateOwnersBad;   // ### comb-block-reg.
reg [GPRCNT -1 : 0] gprLateOwnersBad_r; // Delayed, so each episode reports once.
// iD_lateResultInsn && iD_insn_valid is the union of every late unit's strobe,
// which are all (iD_<unit>_stb && iD_insn_valid), and every one of them carries
// iD_rdId as its gprid; sc.w is rightly absent, retiring through the pipeline
// slot instead. x0 is skipped on both sides to keep the count balanced: it is
// never locked, yet a late result can target it (lw/div/amo* x0), and an
// RV32M instruction with a null rd sets iD_lateResultInsn while strobing no
// unit at all.
wire gprLateDispatch = (iD_lateResultInsn && iD_insn_valid && |iD_rdId);
wire gprLateRetire   = (rW_isMulticycle && |rW_idx_i);
always_comb begin
	for (gprLateOwnersCmbIdx = 1; gprLateOwnersCmbIdx < GPRCNT; gprLateOwnersCmbIdx = gprLateOwnersCmbIdx + 1)
		gprLateOwnersBad[gprLateOwnersCmbIdx] = (gprRdy[gprLateOwnersCmbIdx] && gprLateOwners[gprLateOwnersCmbIdx] != 0);
	gprLateOwnersBad[0] = 1'b0;
end
always_ff @(posedge clk_i) begin
	if (rst_i) begin
		for (gprLateOwnersSeqIdx = 0; gprLateOwnersSeqIdx < GPRCNT; gprLateOwnersSeqIdx = gprLateOwnersSeqIdx + 1)
			gprLateOwners[gprLateOwnersSeqIdx] <= 0;
		gprLateOwnersFires <= 0;
		gprLateOwnersBad_r <= {GPRCNT{1'b0}};
	end else begin
		// The increment and the decrement are applied together rather than as an
		// if-else: PUFWDALL issues a younger late producer of a gpr on the very
		// cycle the older one retires, so both can name the same gpr and must
		// then net to zero.
		if (gprLateDispatch && !(gprLateRetire && rW_idx_i == iD_rdId))
			gprLateOwners[iD_rdId] <= gprLateOwners[iD_rdId] + 1;
		if (gprLateRetire && !(gprLateDispatch && iD_rdId == rW_idx_i))
			gprLateOwners[rW_idx_i] <= gprLateOwners[rW_idx_i] - 1;
		// gprRdy and gprLateOwners are both written by non-blocking assignments
		// on this edge, so the values compared are the pair that was settled
		// through the cycle just ended; on a legitimate retirement gprRdy rises
		// and the count drops together, and neither ordering reports.
		gprLateOwnersBad_r <= gprLateOwnersBad;
		for (gprLateOwnersSeqIdx = 1; gprLateOwnersSeqIdx < GPRCNT; gprLateOwnersSeqIdx = gprLateOwnersSeqIdx + 1)
			if (gprLateOwnersBad[gprLateOwnersSeqIdx] && !gprLateOwnersBad_r[gprLateOwnersSeqIdx]) begin
				gprLateOwnersFires <= gprLateOwnersFires + 1;
`ifdef PUISSUELOCK
				$display("pu%0d: error: gpr x%0d ready while %0d late result(s) still target it, iD_pc %h",
					PUID, gprLateOwnersSeqIdx, gprLateOwners[gprLateOwnersSeqIdx], iD_pc);
`else
				$display("pu%0d: error: gpr x%0d ready while %0d late result(s) still target it, iD_pc %h rdWasLocked %0d",
					PUID, gprLateOwnersSeqIdx, gprLateOwners[gprLateOwnersSeqIdx], iD_pc, rdWasLocked);
`endif
				$fflush();
			end
	end
end
// A late result that never retires would leave the invariant vacuously true, so
// report any residue, and the episode count, once the run is winding down.
// Nothing is printed by a clean run, which keeps every app's output unchanged.
always_ff @(posedge clk_i) begin
	if (endSimRq && !wb_pending_acks && !dCache_m_pending_acks) begin
		for (gprLateOwnersEndIdx = 1; gprLateOwnersEndIdx < GPRCNT; gprLateOwnersEndIdx = gprLateOwnersEndIdx + 1)
			if (gprLateOwners[gprLateOwnersEndIdx] != 0) begin
				$display("pu%0d: error: gpr x%0d left with %0d late result(s) in flight",
					PUID, gprLateOwnersEndIdx, gprLateOwners[gprLateOwnersEndIdx]);
				$fflush();
			end
		if (gprLateOwnersFires != 0) begin
			$display("pu%0d: error: %0d scoreboard violation(s)", PUID, gprLateOwnersFires);
			$fflush();
		end
	end
end
`endif

endmodule
