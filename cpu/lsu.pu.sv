// SPDX-License-Identifier: GPL-2.0-only
// (c) William Fonkou Tambe

// Load Unit.

reg  [WORDBITSZ -1 : 0]     ldUnit_rqsts_dato; // ### comb-block-reg.
wire [(WORDBITSZ/8) -1 : 0] ldUnit_rqsts_sel;
wire                        ldUnit_rqsts_zxt;
// Apropriately set ldUnit_rqsts_dato depending on ldUnit_rqsts_sel.
generate if (WORDBITSZ == 32) begin always_comb begin
	if      (ldUnit_rqsts_sel == 4'b1100) ldUnit_rqsts_dato = {{16{ldUnit_rqsts_zxt ? 1'b0 : dCache_m_dat_o[31]}}, dCache_m_dat_o[31:16]};
	else if (ldUnit_rqsts_sel == 4'b0011) ldUnit_rqsts_dato = {{16{ldUnit_rqsts_zxt ? 1'b0 : dCache_m_dat_o[15]}}, dCache_m_dat_o[15:0]};
	else if (ldUnit_rqsts_sel == 4'b1000) ldUnit_rqsts_dato = {{24{ldUnit_rqsts_zxt ? 1'b0 : dCache_m_dat_o[31]}}, dCache_m_dat_o[31:24]};
	else if (ldUnit_rqsts_sel == 4'b0100) ldUnit_rqsts_dato = {{24{ldUnit_rqsts_zxt ? 1'b0 : dCache_m_dat_o[23]}}, dCache_m_dat_o[23:16]};
	else if (ldUnit_rqsts_sel == 4'b0010) ldUnit_rqsts_dato = {{24{ldUnit_rqsts_zxt ? 1'b0 : dCache_m_dat_o[15]}}, dCache_m_dat_o[15:8]};
	else if (ldUnit_rqsts_sel == 4'b0001) ldUnit_rqsts_dato = {{24{ldUnit_rqsts_zxt ? 1'b0 : dCache_m_dat_o[7]}},  dCache_m_dat_o[7:0]};
	else                                  ldUnit_rqsts_dato = dCache_m_dat_o;
end end endgenerate
generate if (WORDBITSZ == 64) begin always_comb begin
	if      (ldUnit_rqsts_sel == 8'b11110000) ldUnit_rqsts_dato = {{32{ldUnit_rqsts_zxt ? 1'b0 : dCache_m_dat_o[63]}}, dCache_m_dat_o[63:32]};
	else if (ldUnit_rqsts_sel == 8'b00001111) ldUnit_rqsts_dato = {{32{ldUnit_rqsts_zxt ? 1'b0 : dCache_m_dat_o[31]}}, dCache_m_dat_o[31:0]};
	else if (ldUnit_rqsts_sel == 8'b11000000) ldUnit_rqsts_dato = {{48{ldUnit_rqsts_zxt ? 1'b0 : dCache_m_dat_o[63]}}, dCache_m_dat_o[63:48]};
	else if (ldUnit_rqsts_sel == 8'b00110000) ldUnit_rqsts_dato = {{48{ldUnit_rqsts_zxt ? 1'b0 : dCache_m_dat_o[47]}}, dCache_m_dat_o[47:32]};
	else if (ldUnit_rqsts_sel == 8'b00001100) ldUnit_rqsts_dato = {{48{ldUnit_rqsts_zxt ? 1'b0 : dCache_m_dat_o[31]}}, dCache_m_dat_o[31:16]};
	else if (ldUnit_rqsts_sel == 8'b00000011) ldUnit_rqsts_dato = {{48{ldUnit_rqsts_zxt ? 1'b0 : dCache_m_dat_o[15]}}, dCache_m_dat_o[15:0]};
	else if (ldUnit_rqsts_sel == 8'b10000000) ldUnit_rqsts_dato = {{56{ldUnit_rqsts_zxt ? 1'b0 : dCache_m_dat_o[63]}}, dCache_m_dat_o[63:56]};
	else if (ldUnit_rqsts_sel == 8'b01000000) ldUnit_rqsts_dato = {{56{ldUnit_rqsts_zxt ? 1'b0 : dCache_m_dat_o[55]}}, dCache_m_dat_o[55:48]};
	else if (ldUnit_rqsts_sel == 8'b00100000) ldUnit_rqsts_dato = {{56{ldUnit_rqsts_zxt ? 1'b0 : dCache_m_dat_o[47]}}, dCache_m_dat_o[47:40]};
	else if (ldUnit_rqsts_sel == 8'b00010000) ldUnit_rqsts_dato = {{56{ldUnit_rqsts_zxt ? 1'b0 : dCache_m_dat_o[39]}}, dCache_m_dat_o[39:32]};
	else if (ldUnit_rqsts_sel == 8'b00001000) ldUnit_rqsts_dato = {{56{ldUnit_rqsts_zxt ? 1'b0 : dCache_m_dat_o[31]}}, dCache_m_dat_o[31:24]};
	else if (ldUnit_rqsts_sel == 8'b00000100) ldUnit_rqsts_dato = {{56{ldUnit_rqsts_zxt ? 1'b0 : dCache_m_dat_o[23]}}, dCache_m_dat_o[23:16]};
	else if (ldUnit_rqsts_sel == 8'b00000010) ldUnit_rqsts_dato = {{56{ldUnit_rqsts_zxt ? 1'b0 : dCache_m_dat_o[15]}}, dCache_m_dat_o[15:8]};
	else if (ldUnit_rqsts_sel == 8'b00000001) ldUnit_rqsts_dato = {{56{ldUnit_rqsts_zxt ? 1'b0 : dCache_m_dat_o[7]}},  dCache_m_dat_o[7:0]};
	else                                      ldUnit_rqsts_dato = dCache_m_dat_o;
end end endgenerate

wire ldUnit_rqsts_full;

`ifdef PUDCACHEREGRQST
// Registered near-full, keeping the (writeidx - readidx) usage comparator off
// the iD_stalled cone. It lags the sampling edge by one cycle, so up to two
// pushes can land past the sampled usage (one already issued, one issuing);
// low means usage was at most (MAXPENDINGACK-2), hence usage never exceeds
// MAXPENDINGACK -- the fifo can fill but never overflow, which is the same
// worst-case as the combinational full_o.
wire ldUnit_rqsts_nearFull;
reg  ldUnit_rqsts_nearFull_r;
always_ff @(posedge clk_i) begin
	if (rst_i)
		ldUnit_rqsts_nearFull_r <= 1'b0;
	else
		ldUnit_rqsts_nearFull_r <= ldUnit_rqsts_nearFull;
end
// A load, a load-reserved or an atomic memory operation waits for the release of an open load-reserved,
// cf. dCache_m_rel in dcache.pu.sv, and for a sync to be presented ahead of it, cf. dCache_m_syn there.
assign iD_ldUnit_bsy = (ldUnit_rqsts_nearFull_r || __dCache_m_bsy || dCache_m_lrOpen || dCache_m_synPend_r);
`else
assign iD_ldUnit_bsy = (ldUnit_rqsts_full || __dCache_m_bsy || dCache_m_lrOpen || dCache_m_synPend_r);
`endif

wire ldUnit_stb = (iD_ldUnit_stb && iD_insn_valid);

wire [CLOG2GPRCNT -1 : 0] ldUnit_rqsts_rIdx;
wire                      ldUnit_rqsts_isAMO;

wire [(CLOG2MAXPENDINGACK +1) -1 : 0] ldUnit_rqsts_seq;

wire ldUnit_rqsts_empty;

wire ldUnit_memAck_ = (!ldUnit_rqsts_empty && (ldUnit_rqsts_seq == dCache_m_resp_cnt));

wire ldUnit_memAck = (dCache_m_ack_o && ldUnit_memAck_);

`ifdef PULOADOWNSLOT
// A load which the data-cache accepts in the clockcycle that it leaves iD, and which is the
// only one in flight in the clockcycle after, retires there and then when it hits: the
// pipeline leaves it that WriteBack slot, as it is the one of the load itself. Its word is
// written in the gpr whether it hits or not, the gpr staying locked when it does not, hence
// only the unlock of the gpr depends on the cache-tag test. It then leaves ldUnit_rqsts, and
// the acknowledgement that the data-cache gives later is taken as that of a store. A
// load-reserved and the read of an atomic memory operation are forced to miss, hence never
// retire so, and are left out.
reg                          ldOwn_r;
reg [CLOG2GPRCNT -1 : 0]     ldOwn_rIdx;
reg                          ldOwn_zxt;
reg [(WORDBITSZ/8) -1 : 0]   ldOwn_sel;
reg [CLOG2XWORDBITSZBY8 : 0] ldOwn_addr;
always_ff @(posedge clk_i) begin
	ldOwn_r <= (!rst_i && ldUnit_stb && !(iD_isLr || iD_isAMOonly) && dCache_m_thru);
	ldOwn_rIdx <= iD_rdId;
	ldOwn_zxt <= iD_func3[2];
	ldOwn_sel <= dCache_m_sel_i_;
	ldOwn_addr <= dCache_m_addr_i_[CLOG2XWORDBITSZBY8:0];
end
wire ldUnit_rqsts_last; // At most one load is in flight.
assign ldOwn_slot = (ldOwn_r && ldUnit_rqsts_last);
assign ldOwn_done = (ldOwn_slot && dCache_m_rdhit);
wire [WORDBITSZ -1 : 0] ldOwn_word;
generate if (XWORDBITSZ > WORDBITSZ) begin
assign ldOwn_word = (dCache_m_rddat >> (WORDBITSZ*ldOwn_addr[CLOG2XWORDBITSZBY8-1:CLOG2WORDBITSZBY8]));
end else begin
assign ldOwn_word = dCache_m_rddat;
end endgenerate
// Written with bit tests, unlike ldUnit_rqsts_dato: compared against constants alone, ldOwn_sel
// would be taken for an FSM state register by the fsm pass of yosys, whose extraction then crashes.
reg [WORDBITSZ -1 : 0] ldOwn_dato; // ### comb-block-reg.
generate if (WORDBITSZ == 32) begin always_comb begin
	ldOwn_dato[7:0] = (ldOwn_sel[0] ? ldOwn_word[7:0] : ldOwn_sel[1] ? ldOwn_word[15:8] : ldOwn_sel[2] ? ldOwn_word[23:16] : ldOwn_word[31:24]);
	ldOwn_dato[15:8] = ((ldOwn_sel == 4'b1111 || ldOwn_sel == 4'b0011) ? ldOwn_word[15:8] : (ldOwn_sel == 4'b1100) ? ldOwn_word[31:24] :
		{8{!ldOwn_zxt && ldOwn_dato[7]}});
	ldOwn_dato[31:16] = ((ldOwn_sel == 4'b1111) ? ldOwn_word[31:16] : {16{!ldOwn_zxt && ldOwn_dato[15]}});
	if (ldOwn_sel == 4'b1100) ldOwn_dato[7:0] = ldOwn_word[23:16];
	if (ldOwn_sel == 4'b0000) ldOwn_dato = ldOwn_word;
end end endgenerate
`endif

fifo_fwft #(
	 .WIDTH (1 + 1 + CLOG2GPRCNT + (WORDBITSZ/8) + (CLOG2MAXPENDINGACK +1))
	,.DEPTH (MAXPENDINGACK)
) ldUnit_rqsts (
	 .rst_i      (rst_i)
	,.clk_push_i (clk_i)
	,.push_i     (ldUnit_stb)
	,.data_i     ({iD_isAMOonly, iD_func3[2], iD_rdId, dCache_m_sel_i_, dCache_m_rqst_cnt})
`ifdef PUDCACHEREGRQST
	,.near_full_o (ldUnit_rqsts_nearFull)
`endif
	,.full_o     (ldUnit_rqsts_full)
	,.clk_pop_i  (clk_i)
`ifdef PULOADOWNSLOT
	,.pop_i      (ldUnit_memAck || ldOwn_done)
	,.near_empty_o (ldUnit_rqsts_last)
`else
	,.pop_i      (ldUnit_memAck)
`endif
	,.data_o     ({ldUnit_rqsts_isAMO, ldUnit_rqsts_zxt, ldUnit_rqsts_rIdx, ldUnit_rqsts_sel, ldUnit_rqsts_seq})
	,.empty_o    (ldUnit_rqsts_empty)
);

// Hold a completed load's response (buffered in the dCache response skidbuf) while
// the pipeline is taking the WriteBack slot, so the pipeline keeps priority; the
// load retires (ldUnit_memAck fires) the cycle the pipeline yields. Only the load
// at the head of the response stream (seq == resp_cnt) is held, so store responses
// (and loads behind a not-yet-arrived one) are not blocked.
assign dCache_m_bsy_i = (rW_pipeWrites && ldUnit_memAck_);

// Precise "a completed load result is held": same head-of-stream match as ldUnit_memAck
// but using the un-gated response-available (dCache_m_ack_avail_o), so it stays true the
// whole time the response is held by dCache_m_bsy_i (ldUnit_memAck goes low while held).
// Used to gate async traps exactly while a held result exists, instead of for the whole
// load lifetime (!ldUnit_rqsts_empty).
wire ldUnit_respHeld = (dCache_m_ack_avail_o && ldUnit_memAck_);

// Store Unit.

// A store waits for the release of an open load-reserved as well, cf. dCache_m_rel in dcache.pu.sv, but a
// store-conditional, which is the write of the atomic; and, as a load does, for a sync to be presented ahead of
// it, cf. dCache_m_syn there.
assign iD_stUnit_bsy = (__dCache_m_bsy || (dCache_m_lrOpen && !iD_isSc) || dCache_m_synPend_r);

// AMO Unit.

assign amoUnit_memAck = (ldUnit_memAck && ldUnit_rqsts_isAMO);

wire iD_isLr_and_insn_valid = (iD_isLr && iD_insn_valid);

// eX_JumpOrBranch cancels the reservation on a fetch redirect only, ie: on a mispredicted branch or return
// among others, the branches, jal and returns which the predictors get right causing none. On a coherency
// ring while ATOMIC_COHERENCE is non-null, where the data-cache holds the bus lock and the ring off from a
// load-reserved until dcache.pu.sv releases it once the reservation is cancelled, cf. dCache_m_rel, a
// jalr, a backward jal and a backward branch predicted taken cancel it as well, none of which the spec
// allows taken between the load-reserved and the store-conditional of a constrained LR/SC loop, whereas a
// forward branch, which it allows, does not: a loop which follows a load-reserved whose store-conditional
// does not come thus cancels it at its first iteration, and a return at once. A backward branch predicted
// taken which is not taken is mispredicted, hence cancels through eX_JumpOrBranch already, as does one
// taken which was not predicted so: this adds no cancel but that of a taken backward branch predicted as
// such. It is told from the decode registers alone, an instruction at decode which is not flushed being
// one which executes unless a trap comes first, which cancels as well, so that neither eX_takeBranch_i nor
// iD_insn_valid is on it; it may thus cancel while that instruction is still stalled.
wire amoUnit_lrCancelJmp = (ATOMIC_COHERENCE && dcache_coherency_en_i && !iD_flushed &&
	((iD_isJAlOrJALR && (iD_isJALR || iD_insn[31])) || (iD_isBranch && iD_insn[31] && eX_predictBranch_i[1])));

always_ff @(posedge clk_i) begin
	if (rst_i || eX_JumpOrBranch || (iD_cancelLr && iD_insn_valid) || dCache_m_rel_stb || amoUnit_lrCancelJmp) begin
		// Per spec, cancel load reservation on taken branch,
		// jump, system, fence, loads, stores instructions;
		// and on the release of the lock that it holds, cf. dCache_m_rel in dcache.pu.sv,
		// which a store-conditional is then not to succeed without;
		// and on a jump backward on a coherency ring, cf. amoUnit_lrCancelJmp.
		amoUnit_lrValid <= 1'b0;
	end else if (iD_isLr_and_insn_valid) begin
		amoUnit_lrValid <= 1'b1;
	end
end

reg [WORDBITSZ -1 : 0] amoUnit_LrAddr;

always_ff @(posedge clk_i) begin
	if (iD_isLr_and_insn_valid)
		amoUnit_LrAddr <= iD_rs1;
end

// LR/SC (and all AMO) carry no immediate (iD_addrImm == 0), so dCache_m_addr_i_ == iD_rs1
// for these. Comparing iD_rs1 directly is therefore identical to comparing dCache_m_addr_i_,
// but it keeps the 32-bit address adder (iD_rs1 + iD_addrImm) off the reservation -> SC-lock
// path -- the worst, routing-bound scoreboard/AMO/dCache cone.
assign _amoUnit_lrValid = (amoUnit_lrValid && (amoUnit_LrAddr == iD_rs1));

// Qualified by _amoUnit_lrValid, exactly as the store is: dcache.pu.sv gates the
// store-conditional memory request on _amoUnit_lrValid, so a store-conditional whose
// address is not the reserved one performs no store, and must accordingly report
// failure. Reading amoUnit_lrValid here instead would report success for it.
assign eX_StoreCondOut_i = {{(WORDBITSZ-1){1'b0}}, !_amoUnit_lrValid};

`ifdef SIMULATION_MONITOR
// iD_ldUnit_bsy's ldUnit_rqsts_full term is subsumed by __dCache_m_bsy: the fifo
// depth is MAXPENDINGACK and each entry is an outstanding request, while
// dCache_m_rqst_cnt counts at presentation (the same cycle ldUnit_stb pushes) and
// dCache_m_resp_cnt counts every ack (of which pops are a subset), so
// ldUnit_rqsts.usage_o never exceeds dCache_m_pending_acks, ie: a full fifo implies
// dCache_m_max_pending. Should dCache_m_rqst_cnt ever stop counting at presentation,
// that implication would silently break, and were the full_o term then dropped from
// iD_ldUnit_bsy, fifo_fwft's "we = (push_i && !full_o)" would drop a load request,
// losing its writeback and its ldUnit_rqsts_seq slot forever -- a wedge, not a wrong
// result. Report the occupancy invariant itself (live on every run) and the drop
// (the consequence). Each is edge-reported so a stuck condition prints once, and a
// clean run prints nothing, keeping every app's output unchanged; flushed, as the
// machine can wedge right after either report.
reg ldUnit_rqstsAbovePending_r;
reg ldUnit_rqstsDropped_r;
always_ff @(posedge clk_i) begin
	if (rst_i) begin
		ldUnit_rqstsAbovePending_r <= 1'b0;
		ldUnit_rqstsDropped_r <= 1'b0;
	end else begin
		ldUnit_rqstsAbovePending_r <= (ldUnit_rqsts.usage_o > dCache_m_pending_acks);
		ldUnit_rqstsDropped_r <= (ldUnit_stb && ldUnit_rqsts_full);
		if ((ldUnit_rqsts.usage_o > dCache_m_pending_acks) && !ldUnit_rqstsAbovePending_r) begin
			$display("pu%0d: error: ldUnit_rqsts usage %0d above %0d pending acks, iD_pc %h",
				PUID, ldUnit_rqsts.usage_o, dCache_m_pending_acks, iD_pc);
			$fflush();
		end
		if ((ldUnit_stb && ldUnit_rqsts_full) && !ldUnit_rqstsDropped_r) begin
			$display("pu%0d: error: ldUnit_rqsts overflow, load request dropped, iD_pc %h",
				PUID, iD_pc);
			$fflush();
		end
	end
end
// The WriteBack hold above (dCache_m_bsy_i) is only honoured by a response
// holding element; the DCACHESETCNT == 0 arm of dcache.pu.sv shipped without
// one, so a bus ack colliding with rW_pipeWrites popped ldUnit_rqsts while
// the strict-priority WriteBack mux dropped the loaded value, leaving the
// destination gprRdy locked forever -- invisible to the monitors above, as
// the pop itself is legal and the register is wrongly locked rather than
// wrongly ready. Report the hold violation (an ack presented while
// dCache_m_bsy_i holds) and the drop (the consequence). Each is
// edge-reported so a stuck condition prints once, and a clean run prints
// nothing; flushed, as the machine wedges right after either report.
reg dCacheRespHoldViolated_r;
reg ldUnit_wbDropped_r;
always_ff @(posedge clk_i) begin
	if (rst_i) begin
		dCacheRespHoldViolated_r <= 1'b0;
		ldUnit_wbDropped_r <= 1'b0;
	end else begin
		dCacheRespHoldViolated_r <= (dCache_m_bsy_i && dCache_m_ack_o);
		ldUnit_wbDropped_r <= (ldUnit_memAck && rW_pipeWrites);
		if ((dCache_m_bsy_i && dCache_m_ack_o) && !dCacheRespHoldViolated_r) begin
			$display("pu%0d: error: load response hold violated, iD_pc %h",
				PUID, iD_pc);
			$fflush();
		end
		if ((ldUnit_memAck && rW_pipeWrites) && !ldUnit_wbDropped_r) begin
			$display("pu%0d: error: load writeback dropped, iD_pc %h",
				PUID, iD_pc);
			$fflush();
		end
	end
end
// A data-cache acknowledgement arriving with no request pending means the data-cache
// acknowledged an accepted request twice, or one it never accepted: the pending count
// then wraps below zero and never recovers, as the busy it drives stops every later
// request, ie: the hart wedges at its next load, store or atomic, and its fence never
// completes; before that, the surplus acknowledgement retires the next queued load with
// another load's data. The count is compared before it is updated, hence it is null on
// exactly the acknowledgement that has no request to match, whether or not a request is
// accepted in the same clockcycle: an acknowledgement is never presented in the
// clockcycle its request is accepted, the data-cache acknowledging at the earliest the
// clockcycle after, and, without a data-cache, every device registering its
// acknowledgement, which a device acknowledging in the clockcycle it accepts would
// break, as the skid buffer falls through when empty. Edge-reported and flushed, as the
// machine wedges right after.
`ifdef PULOADOWNSLOT
// A load retiring in its own WriteBack slot rests on two properties, each checked rather than
// trusted, as follow. The pipeline leaves the slot empty: the load is in the eXecuted stage
// then, and a late-result instruction takes no pipeline slot; were the pipeline to write back
// there, the arbiter would drop that result. And the load retiring is the one at the head of
// ldUnit_rqsts, which ldUnit_rqsts_last insures: another one ahead of it would be popped in its
// place, its gpr left locked forever and its seq slot lost. Each is reported once and flushed.
reg ldOwn_slotTaken_r;
reg ldOwn_notHead_r;
always_ff @(posedge clk_i) begin
	if (rst_i) begin
		ldOwn_slotTaken_r <= 1'b0;
		ldOwn_notHead_r <= 1'b0;
	end else begin
		ldOwn_slotTaken_r <= (ldOwn_r && rW_pipeWrites);
		ldOwn_notHead_r <= (ldOwn_done && ldUnit_rqsts_rIdx != ldOwn_rIdx);
		if ((ldOwn_r && rW_pipeWrites) && !ldOwn_slotTaken_r) begin
			$display("pu%0d: error: the pipeline writes back in the slot of a load, iD_pc %h", PUID, iD_pc);
			$fflush();
		end
		if ((ldOwn_done && ldUnit_rqsts_rIdx != ldOwn_rIdx) && !ldOwn_notHead_r) begin
			$display("pu%0d: error: a load retires in its slot while another one is ahead of it, iD_pc %h", PUID, iD_pc);
			$fflush();
		end
	end
end
`endif
reg dCacheAckNonePending_r;
always_ff @(posedge clk_i) begin
	if (rst_i)
		dCacheAckNonePending_r <= 1'b0;
	else begin
		dCacheAckNonePending_r <= (dCache_m_ack_o && !(|dCache_m_pending_acks));
		if ((dCache_m_ack_o && !(|dCache_m_pending_acks)) && !dCacheAckNonePending_r) begin
			$display("pu%0d: error: data-cache acknowledgement with no request pending, iD_pc %h",
				PUID, iD_pc);
			$fflush();
		end
	end
end
`endif
