// SPDX-License-Identifier: GPL-2.0-only
// (c) William Fonkou Tambe

wire dCache_invd_w;

reg                                dCache_m_stb_i;  // ### comb-block-reg.
reg                                dCache_m_lock_i;  // ### comb-block-reg.
reg                                dCache_m_we_i;   // ### comb-block-reg.
reg  [(ADDRBITSZ-MSBSZIGN) -1 : 0] dCache_m_addr_i; // ### comb-block-reg.
reg  [(WORDBITSZ/8) -1 : 0]        dCache_m_sel_i;  // ### comb-block-reg.
reg  [WORDBITSZ -1 : 0]            dCache_m_dat_i;  // ### comb-block-reg.
wire                               dCache_m_bsy_o;
wire                               dCache_m_ack_o;
wire [WORDBITSZ -1 : 0]            dCache_m_dat_o;
wire                               dCache_m_bsy_i; // Response back-pressure: hold a completed load until it can retire.
wire                               dCache_m_ack_avail_o; // Un-gated 'response available' (high even while held by dCache_m_bsy_i).
`ifdef PULOADOWNSLOT
wire                               dCache_m_thru;  // The request of iD goes straight to the data-cache, which accepts it.
wire                               dCache_m_rdhit; // The load accepted in the clockcycle before hits.
wire [XWORDBITSZ -1 : 0]           dCache_m_rddat;
wire                               skidBuf_dCache_m_thru;
`endif
wire                               dCache_coherency_pending; // A write made through the data-cache may not be seen by every data-cache yet.

wire                                 dCache_s_stb_o;
wire                                 dCache_s_lock_o;
wire                                 dCache_s_we_o;
wire [(XADDRBITSZ-XMSBSZIGN) -1 : 0] dCache_s_addr_o;
wire [(XWORDBITSZ/8) -1 : 0]         dCache_s_sel_o;
wire [XWORDBITSZ -1 : 0]             dCache_s_dat_o;
wire                                 dCache_s_bsy_i;
wire                                 dCache_s_ack_i;
wire [XWORDBITSZ -1 : 0]             dCache_s_dat_i;

wire                               skidBuf_dCache_m_stb_o;
wire                               skidBuf_dCache_m_lock_o;
wire                               skidBuf_dCache_m_we_o;
wire [(ADDRBITSZ-MSBSZIGN) -1 : 0] skidBuf_dCache_m_addr_o;
wire [(WORDBITSZ/8) -1 : 0]        skidBuf_dCache_m_sel_o;
wire [WORDBITSZ -1 : 0]            skidBuf_dCache_m_dat_o;
wire                               skidBuf_dCache_m_bsy_i;
wire                               skidBuf_dCache_m_ack_i;
wire [WORDBITSZ -1 : 0]            skidBuf_dCache_m_dat_i;

generate if (USE_DCACHE) begin: gen_skidBuf_dCache

`ifdef PUDCACHEREGRQST
// One-entry registered request stage ahead of skidBuf_dCache; it cuts the
// routing-bound cone iD_stalled -> iD_insn_valid -> dCache_m_stb_i ->
// skidbuf-fallthrough -> dCacheSub coherency comparator -> cache BRAM enables,
// at the cost of one added cycle of request latency.
reg                                _dCache_m_stb_i;
reg                                _dCache_m_lock_i;
reg                                _dCache_m_we_i;
reg  [(ADDRBITSZ-MSBSZIGN) -1 : 0] _dCache_m_addr_i;
reg  [(WORDBITSZ/8) -1 : 0]        _dCache_m_sel_i;
reg  [WORDBITSZ -1 : 0]            _dCache_m_dat_i;
wire                               _dCache_m_bsy_o;
// The stage advances when empty, or when skidBuf_dCache accepts the held
// request; _dCache_m_bsy_o is registered state only (fifo indices and
// outstanding count), hence no combinational loop through dCache_m_stb_i.
wire _dCache_m_adv = (!_dCache_m_stb_i || !_dCache_m_bsy_o);
always_ff @(posedge clk_i) begin
	if (rst_i)
		_dCache_m_stb_i <= 1'b0;
	else if (_dCache_m_adv)
		_dCache_m_stb_i <= dCache_m_stb_i;
	// The payload is captured whenever the stage advances (it is meaningless
	// while _dCache_m_stb_i is low) so that the deep dCache_m_stb_i cone
	// drives a single flop D-input instead of every payload clock-enable.
	if (_dCache_m_adv) begin
		_dCache_m_lock_i <= dCache_m_lock_i;
		_dCache_m_we_i   <= dCache_m_we_i;
		_dCache_m_addr_i <= dCache_m_addr_i;
		_dCache_m_sel_i  <= dCache_m_sel_i;
		_dCache_m_dat_i  <= dCache_m_dat_i;
	end
end
// Busy to the dCache_m_bsy_r retry logic only while the held request cannot
// drain; a request parked here was already accounted by dCache_m_rqst_cnt,
// which counts at presentation, so dCache_m_pending (ie: fence) is unaffected.
assign dCache_m_bsy_o = (_dCache_m_stb_i && _dCache_m_bsy_o);
`endif

wb_skidbuf #(
	 .WORDBITSZ   (WORDBITSZ)
	,.ADDRLIMIT   (ADDRLIMIT)
	,.DEPTH       (MAXPENDINGACK)
	,.USEFWFTFIFO (1)
) skidBuf_dCache (

	 .rst_i (rst_i)

	,.clk_i (clk_i)

`ifdef PUDCACHEREGRQST
	,.m_wb_stb_i  (_dCache_m_stb_i)
	,.m_wb_lock_i (_dCache_m_lock_i)
	,.m_wb_we_i   (_dCache_m_we_i)
	,.m_wb_addr_i (_dCache_m_addr_i)
	,.m_wb_sel_i  (_dCache_m_sel_i)
	,.m_wb_dat_i  (_dCache_m_dat_i)
	,.m_wb_bsy_o  (_dCache_m_bsy_o)
`else
	,.m_wb_stb_i  (dCache_m_stb_i)
	,.m_wb_lock_i (dCache_m_lock_i)
	,.m_wb_we_i   (dCache_m_we_i)
	,.m_wb_addr_i (dCache_m_addr_i)
	,.m_wb_sel_i  (dCache_m_sel_i)
	,.m_wb_dat_i  (dCache_m_dat_i)
	,.m_wb_bsy_o  (dCache_m_bsy_o)
`endif
	,.m_wb_ack_o  (dCache_m_ack_o)
	,.m_wb_dat_o  (dCache_m_dat_o)
	,.m_wb_bsy_i  (dCache_m_bsy_i)
	,.m_wb_ack_avail_o (dCache_m_ack_avail_o)

	,.s_wb_stb_o  (skidBuf_dCache_m_stb_o)
	,.s_wb_lock_o (skidBuf_dCache_m_lock_o)
	,.s_wb_we_o   (skidBuf_dCache_m_we_o)
	,.s_wb_addr_o (skidBuf_dCache_m_addr_o)
	,.s_wb_sel_o  (skidBuf_dCache_m_sel_o)
	,.s_wb_dat_o  (skidBuf_dCache_m_dat_o)
	,.s_wb_bsy_i  (skidBuf_dCache_m_bsy_i)
	,.s_wb_ack_i  (skidBuf_dCache_m_ack_i)
	,.s_wb_dat_i  (skidBuf_dCache_m_dat_i)
`ifdef PULOADOWNSLOT
	,.rqst_thru_o (skidBuf_dCache_m_thru)
`endif
);

end else begin

// Even without a dcache, the response side must be able to hold a
// completed load until the pipeline WriteBack slot is free, as per
// dCache_m_bsy_i; otherwise an ack colliding with a pipeline GPR
// write gets dropped and the load destination GPR stays locked.
wb_skidbuf #(
	 .WORDBITSZ   (WORDBITSZ)
	,.ADDRLIMIT   (ADDRLIMIT)
	,.DEPTH       (MAXPENDINGACK)
	,.USEFWFTFIFO (1)
) skidBuf_dCache (

	 .rst_i (rst_i)

	,.clk_i (clk_i)

	,.m_wb_stb_i  (dCache_m_stb_i)
	,.m_wb_lock_i (dCache_m_lock_i)
	,.m_wb_we_i   (dCache_m_we_i)
	,.m_wb_addr_i (dCache_m_addr_i)
	,.m_wb_sel_i  (dCache_m_sel_i)
	,.m_wb_dat_i  (dCache_m_dat_i)
	,.m_wb_bsy_o  (dCache_m_bsy_o)
	,.m_wb_ack_o  (dCache_m_ack_o)
	,.m_wb_dat_o  (dCache_m_dat_o)
	,.m_wb_bsy_i  (dCache_m_bsy_i)
	,.m_wb_ack_avail_o (dCache_m_ack_avail_o)

	,.s_wb_stb_o  (skidBuf_dCache_m_stb_o)
	,.s_wb_lock_o (skidBuf_dCache_m_lock_o)
	,.s_wb_we_o   (skidBuf_dCache_m_we_o)
	,.s_wb_addr_o (skidBuf_dCache_m_addr_o)
	,.s_wb_sel_o  (skidBuf_dCache_m_sel_o)
	,.s_wb_dat_o  (skidBuf_dCache_m_dat_o)
	,.s_wb_bsy_i  (skidBuf_dCache_m_bsy_i)
	,.s_wb_ack_i  (skidBuf_dCache_m_ack_i)
	,.s_wb_dat_i  (skidBuf_dCache_m_dat_i)
`ifdef PULOADOWNSLOT
	,.rqst_thru_o (skidBuf_dCache_m_thru)
`endif
);

end endgenerate

wire                                 upSizr_dCache_m_stb_o;
wire                                 upSizr_dCache_m_lock_o;
wire                                 upSizr_dCache_m_we_o;
wire [(XADDRBITSZ-XMSBSZIGN) -1 : 0] upSizr_dCache_m_addr_o;
wire [(XWORDBITSZ/8) -1 : 0]         upSizr_dCache_m_sel_o;
wire [XWORDBITSZ -1 : 0]             upSizr_dCache_m_dat_o;
wire                                 upSizr_dCache_m_bsy_i;
wire                                 upSizr_dCache_m_ack_i;
wire [XWORDBITSZ -1 : 0]             upSizr_dCache_m_dat_i;

generate if (WORDBITSZ < XWORDBITSZ) begin :gen_upSizr_dCache

wb_upsizr #(
	 .MWORDBITSZ    (WORDBITSZ)
	,.SWORDBITSZ    (XWORDBITSZ)
	,.ADDRLIMIT     (ADDRLIMIT)
	,.MAXPENDINGACK (MAXPENDINGACK)
	,.USEFWFTFIFO   (1)
) upSizr_dCache (

	 .rst_i (rst_i)

	,.clk_i (clk_i)

	,.m_wb_stb_i  (skidBuf_dCache_m_stb_o)
	,.m_wb_lock_i (skidBuf_dCache_m_lock_o)
	,.m_wb_we_i   (skidBuf_dCache_m_we_o)
	,.m_wb_addr_i (skidBuf_dCache_m_addr_o)
	,.m_wb_sel_i  (skidBuf_dCache_m_sel_o)
	,.m_wb_dat_i  (skidBuf_dCache_m_dat_o)
	,.m_wb_bsy_o  (skidBuf_dCache_m_bsy_i)
	,.m_wb_ack_o  (skidBuf_dCache_m_ack_i)
	,.m_wb_dat_o  (skidBuf_dCache_m_dat_i)

	,.s_wb_stb_o  (upSizr_dCache_m_stb_o)
	,.s_wb_lock_o (upSizr_dCache_m_lock_o)
	,.s_wb_we_o   (upSizr_dCache_m_we_o)
	,.s_wb_addr_o (upSizr_dCache_m_addr_o)
	,.s_wb_sel_o  (upSizr_dCache_m_sel_o)
	,.s_wb_dat_o  (upSizr_dCache_m_dat_o)
	,.s_wb_bsy_i  (upSizr_dCache_m_bsy_i)
	,.s_wb_ack_i  (upSizr_dCache_m_ack_i)
	,.s_wb_dat_i  (upSizr_dCache_m_dat_i)
);

end else begin

assign upSizr_dCache_m_stb_o = skidBuf_dCache_m_stb_o;
assign upSizr_dCache_m_lock_o = skidBuf_dCache_m_lock_o;
assign upSizr_dCache_m_we_o = skidBuf_dCache_m_we_o;
assign upSizr_dCache_m_addr_o = skidBuf_dCache_m_addr_o;
assign upSizr_dCache_m_sel_o = skidBuf_dCache_m_sel_o;
assign upSizr_dCache_m_dat_o = skidBuf_dCache_m_dat_o;
assign skidBuf_dCache_m_bsy_i = upSizr_dCache_m_bsy_i;
assign skidBuf_dCache_m_ack_i = upSizr_dCache_m_ack_i;
assign skidBuf_dCache_m_dat_i = upSizr_dCache_m_dat_i;

end endgenerate

generate if (USE_DCACHE) begin: gen_dCache

dCache #(
	`ifdef PUDCACHEREGRESP
	 .REGMSTOUTPUT  (1)
	 `else
	 .REGMSTOUTPUT  (0)
	 `endif
	,.REGSLVINPUT   (1)
	,.WORDBITSZ     (XWORDBITSZ)
	,.ADDRLIMIT     (ADDRLIMIT)
	,.CACHESETCNT   (DCACHESETCNT)
	,.CACHEWAYCNT   (DCACHEWAYCNT)
	,.MAXPENDINGACK (MAXPENDINGACK)
	,.PUIDBITSZ     (PUIDBITSZ)
	,.PUID          (PUID)
	,.ATOMIC_COHERENCE (ATOMIC_COHERENCE)
) dCache (

	 .rst_i (rst_i)

	,.clk_i (clk_i)

	//,.invd_i (dCache_invd_w) TODO: evict all dirty caches ...

	,.cmiss_i (dcache_miss_i)

	,.m_wb_stb_i  (upSizr_dCache_m_stb_o)
	,.m_wb_lock_i (upSizr_dCache_m_lock_o)
	,.m_wb_we_i   (upSizr_dCache_m_we_o)
	,.m_wb_addr_i (upSizr_dCache_m_addr_o)
	,.m_wb_sel_i  (upSizr_dCache_m_sel_o)
	,.m_wb_dat_i  (upSizr_dCache_m_dat_o)
	,.m_wb_bsy_o  (upSizr_dCache_m_bsy_i)
	,.m_wb_ack_o  (upSizr_dCache_m_ack_i)
	,.m_wb_dat_o  (upSizr_dCache_m_dat_i)

	,.s_wb_stb_o  (dCache_s_stb_o)
	,.s_wb_lock_o (dCache_s_lock_o)
	,.s_wb_we_o   (dCache_s_we_o)
	,.s_wb_addr_o (dCache_s_addr_o)
	,.s_wb_sel_o  (dCache_s_sel_o)
	,.s_wb_dat_o  (dCache_s_dat_o)
	,.s_wb_bsy_i  (dCache_s_bsy_i)
	,.s_wb_ack_i  (dCache_s_ack_i)
	,.s_wb_dat_i  (dCache_s_dat_i)

	,.coherency_en_i (dcache_coherency_en_i)

	,.coherency_stb_i  (dcache_coherency_stb_i)
	,.coherency_rqid_i (dcache_coherency_rqid_i)
	,.coherency_we_i   (dcache_coherency_we_i)
	,.coherency_addr_i (dcache_coherency_addr_i)
	,.coherency_sel_i  (dcache_coherency_sel_i)
	,.coherency_dat_i  (dcache_coherency_dat_i)
	,.coherency_shr_i  (dcache_coherency_shr_i)
	,.coherency_bsy_o  (dcache_coherency_bsy_o)

	,.coherency_stb_o  (dcache_coherency_stb_o)
	,.coherency_rqid_o (dcache_coherency_rqid_o)
	,.coherency_we_o   (dcache_coherency_we_o)
	,.coherency_addr_o (dcache_coherency_addr_o)
	,.coherency_sel_o  (dcache_coherency_sel_o)
	,.coherency_dat_o  (dcache_coherency_dat_o)
	,.coherency_shr_o  (dcache_coherency_shr_o)
	,.coherency_bsy_i  (dcache_coherency_bsy_i)

	,.coherency_pending_o (dCache_coherency_pending)
`ifdef PULOADOWNSLOT
	,.m_wb_rdhit_o (dCache_m_rdhit)
	,.m_wb_rddat_o (dCache_m_rddat)
`endif
);

end else begin

assign dCache_s_stb_o = upSizr_dCache_m_stb_o;
assign dCache_s_lock_o = upSizr_dCache_m_lock_o;
assign dCache_s_we_o = upSizr_dCache_m_we_o;
assign dCache_s_addr_o = upSizr_dCache_m_addr_o;
assign dCache_s_sel_o = upSizr_dCache_m_sel_o;
assign dCache_s_dat_o = upSizr_dCache_m_dat_o;

assign upSizr_dCache_m_bsy_i = dCache_s_bsy_i;
assign upSizr_dCache_m_ack_i = dCache_s_ack_i;
assign upSizr_dCache_m_dat_i = dCache_s_dat_i;

// Without a dCache instance nothing drives the coherency ring ports:
// tie the outputs off so the pu presents an idle, never-busy ring
// participant instead of floating outputs.
assign dcache_coherency_bsy_o = 1'b0;

assign dcache_coherency_stb_o = 1'b0;
assign dcache_coherency_rqid_o = {PUIDBITSZ{1'b0}};
assign dcache_coherency_we_o = 1'b0;
assign dcache_coherency_addr_o = {(XADDRBITSZ-XMSBSZIGN){1'b0}};
assign dcache_coherency_sel_o = {(XWORDBITSZ/8){1'b0}};
assign dcache_coherency_dat_o = {XWORDBITSZ{1'b0}};
assign dcache_coherency_shr_o = 1'b0;

assign dCache_coherency_pending = 1'b0;
`ifdef PULOADOWNSLOT
assign dCache_m_rdhit = 1'b0;
assign dCache_m_rddat = {XWORDBITSZ{1'b0}};
`endif

end endgenerate

`ifdef PULOADOWNSLOT
`ifdef PUDCACHEREGRQST
assign dCache_m_thru = 1'b0;
`else
assign dCache_m_thru = (USE_DCACHE && skidBuf_dCache_m_thru && !skidBuf_dCache_m_bsy_i);
`endif
`endif

assign dcache_addr_o = {upSizr_dCache_m_addr_o, {CLOG2XWORDBITSZBY8{1'b0}}};

assign dCache_s_dat_i = wb_dat_i;

reg dCache_m_isAMOonly;

reg [(WORDBITSZ/8) -1 : 0] dCache_m_sel_i_; // ### comb-block-reg.
reg [WORDBITSZ -1 : 0]     dCache_m_dat_i_; // ### comb-block-reg.

reg [(CLOG2MAXPENDINGACK +1) -1 : 0] dCache_m_rqst_cnt;
reg [(CLOG2MAXPENDINGACK +1) -1 : 0] dCache_m_resp_cnt;

wire [(CLOG2MAXPENDINGACK +1) -1 : 0] dCache_m_pending_acks = (dCache_m_rqst_cnt - dCache_m_resp_cnt);

wire dCache_m_max_pending = dCache_m_pending_acks[CLOG2MAXPENDINGACK];

reg dCache_m_bsy_r;

// Signal set to 1 when the logic setting dCache_m_stb_i cannot accept a new operation.
wire __dCache_m_bsy = (dCache_m_bsy_r || dCache_m_max_pending || dCache_m_isAMOonly);

always_ff @(posedge clk_i) begin
	if (rst_i)
		dCache_m_rqst_cnt <= 0;
	else if (dCache_m_stb_i && !dCache_m_bsy_r)
		dCache_m_rqst_cnt <= dCache_m_rqst_cnt + 1'b1;
end

always_ff @(posedge clk_i) begin
	if (rst_i)
		dCache_m_resp_cnt <= 0;
	else if (dCache_m_ack_o)
		dCache_m_resp_cnt <= dCache_m_resp_cnt + 1'b1;
end

reg amoUnit_lrValid;

wire [WORDBITSZ -1 : 0] dCache_m_addr_i_ = (iD_rs1 + iD_addrImm);

wire            amoUnit_memAck;
reg  [5 -1 : 0] amoUnit_opType;

wire _amoUnit_lrValid;

reg                               dCache_m_lock_r;
reg                               dCache_m_we_r;
reg [(ADDRBITSZ-MSBSZIGN) -1 : 0] dCache_m_addr_r;
reg [(WORDBITSZ/8) -1 : 0]        dCache_m_sel_r;
reg [WORDBITSZ -1 : 0]            dCache_m_dat_r;

`ifdef PUAMOREGWB
// Registered AMO write-back: capture the read response on amoUnit_memAck and
// present the write-back one cycle later, so that the AMO ALU computes from
// registers instead of from the live response (cutting the response-fifo ->
// memAck -> AMO-adder -> dCache_m_dat_r cone). dCache_m_isAMOonly keeps
// __dCache_m_bsy raised through the added cycle, and at most one AMO is in
// that window, so the delayed trigger cannot collide with another one.
reg                    amoUnit_memAck_r;
reg [WORDBITSZ -1 : 0] amoUnit_dat_r;
always_ff @(posedge clk_i) begin
	if (rst_i)
		amoUnit_memAck_r <= 1'b0;
	else
		amoUnit_memAck_r <= amoUnit_memAck;
	if (amoUnit_memAck)
		amoUnit_dat_r <= dCache_m_dat_o;
end
wire [(WORDBITSZ+1) -1 : 0] dCache_m_dat_i_minus_dCache_m_dat_o = (
	({1'b1, ~amoUnit_dat_r} + {1'b0, dCache_m_dat_r}) + 1'b1);
wire dCache_m_dat_i_lt_dCache_m_dat_o = (
	(dCache_m_dat_r[WORDBITSZ-1] ^ amoUnit_dat_r[WORDBITSZ-1]) ?
		dCache_m_dat_r[WORDBITSZ-1] : dCache_m_dat_i_minus_dCache_m_dat_o[WORDBITSZ]);
wire dCache_m_dat_i_ltu_dCache_m_dat_o = dCache_m_dat_i_minus_dCache_m_dat_o[WORDBITSZ];
`else
wire [(WORDBITSZ+1) -1 : 0] dCache_m_dat_i_minus_dCache_m_dat_o = (
	({1'b1, ~dCache_m_dat_o} + {1'b0, dCache_m_dat_r}) + 1'b1);
wire dCache_m_dat_i_lt_dCache_m_dat_o = (
	(dCache_m_dat_r[WORDBITSZ-1] ^ dCache_m_dat_o[WORDBITSZ-1]) ?
		dCache_m_dat_r[WORDBITSZ-1] : dCache_m_dat_i_minus_dCache_m_dat_o[WORDBITSZ]);
wire dCache_m_dat_i_ltu_dCache_m_dat_o = dCache_m_dat_i_minus_dCache_m_dat_o[WORDBITSZ];
`endif

// On a coherency ring, the data-cache holds the bus lock, and the coherency ring, from a locked read
// until the access which follows it, which it forces to miss so that it reaches memory and releases the
// lock (cpu/dcache.sv, Cache coherency); an ordinary load or store there would neither see nor update the
// copies of the other data-caches. Hence, while the request presented last is a locked read, ie: a
// load-reserved, the read of an atomic memory operation being followed by its write while
// dCache_m_isAMOonly is high, a load, a store or an atomic at decode waits (lsu.pu.sv), and the lock is
// released first with a read of the reserved word selecting no byte, which changes nothing: when the
// reservation is no longer valid, ie: was cancelled by an instruction making no data access, a fetch
// redirect (a mispredicted branch, a jump, a trap), a fence, a system instruction, a store-conditional
// to another address, which issues no store, or a jump backward, cf. lsu.pu.sv; and right away when such
// an access is at decode, its own cancel of the reservation being then made by the release. A
// store-conditional does not wait, being the write of the atomic. That is told from registers: the
// release changes dCache_m_lock_r, hence is presented once. Without a ring the hold stops no other hart,
// the access which follows a locked one being forced to miss as well, and nothing waits; nor does anything
// wait while ATOMIC_COHERENCE is null, the access which follows a load-reserved whose store-conditional
// does not come being then to be an atomic one, or one to a word that no other data-cache may hold, as
// cpu/README.md requires.
wire dCache_m_lrOpen = (ATOMIC_COHERENCE && dcache_coherency_en_i && dCache_m_lock_r && !dCache_m_we_r);
wire dCache_m_rel = (dCache_m_lrOpen && !dCache_m_max_pending &&
	(!amoUnit_lrValid || ((iD_ldUnit_stb || iD_isStore) && !iD_flushed)));
// The release is presented, ie: the leg of dCache_m_rel below is taken.
wire dCache_m_rel_stb = (dCache_m_rel && !dCache_m_bsy_r && !dCache_m_isAMOonly);

// A write request reaches the other data-caches of the ring one after the other, hence two harts could see the
// stores of two others in opposite orders, which a full fence forbids, as does an atomic memory operation which
// is fully ordered, ie: whose aq and rl bits are both set (cpu/dcache.sv, Cache coherency). On a ring of more
// than two harts, such a fence or atomic, once issued, thus syncs with the ring: a read selecting no byte is
// presented after the access that it makes, if any, ie: after the write of the atomic, and after the release
// of an open load-reserved, which the fence cancels; the data-cache acknowledges it only once a read request
// that it issues has come back around, behind every write request travelling the ring when it was issued,
// and holds the later accesses meanwhile. A load, a store or an atomic at decode waits for the sync to be
// presented (lsu.pu.sv), and a fence for it to be acknowledged, cf. dCache_m_pending. On a ring of two harts,
// a write request has a single other data-cache to reach, and nothing syncs.
wire dCache_m_ringSync = (USE_DCACHE && dcache_coherency_en_i && PUIDBITSZ > 1);
reg dCache_m_synPend_r; // A sync is to be presented.
// The release of an open load-reserved is presented first, dCache_m_lrOpen being then high.
wire dCache_m_syn = (dCache_m_synPend_r && !dCache_m_max_pending && !dCache_m_lrOpen);
// The sync is presented, ie: the leg of dCache_m_syn below is taken.
wire dCache_m_syn_stb = (dCache_m_syn && !dCache_m_bsy_r && !dCache_m_isAMOonly);

// A fence ordering stores before loads (iD_isFenceWR) waits as well for the write requests that the
// data-cache put on the coherency ring to have come back around: a store is acknowledged once made in the
// data-cache, and the ring keeps the order of the writes of a data-cache, but a later load answered from a
// cache-entry could otherwise be made before such a store is seen by the other data-caches, which
// fence rw,rw forbids, and which smp_mb() relies on. A fence which syncs with the ring does not wait so, cf.
// dCache_m_ringSync: its sync comes back around behind those write requests, and holds the later accesses
// until then. A fence waits as well for a sync to be presented, and then acknowledged.
assign dCache_m_pending = ((|dCache_m_pending_acks) || dCache_m_bsy_r || dCache_m_synPend_r ||
	(iD_isFenceWR && !(dCache_m_ringSync && iD_isFenceSync) && dCache_coherency_pending));

always_comb begin

	dCache_m_stb_i = 1'b0;
	dCache_m_lock_i = dCache_m_lock_r;
	dCache_m_we_i = dCache_m_we_r;
	dCache_m_addr_i = dCache_m_addr_r;
	dCache_m_sel_i = dCache_m_sel_r;
	dCache_m_dat_i = dCache_m_dat_r;

	if (dCache_m_bsy_r) begin
		dCache_m_stb_i = 1'b1;
	end else if (dCache_m_isAMOonly) begin
`ifdef PUAMOREGWB
		if (amoUnit_memAck_r)
			dCache_m_stb_i = 1'b1;
		dCache_m_lock_i = 1'b0;
		dCache_m_we_i = 1'b1;
		dCache_m_dat_i = (
			(amoUnit_opType == 5'b00000) ? (dCache_m_dat_r + amoUnit_dat_r) :
			(amoUnit_opType == 5'b00100) ? (dCache_m_dat_r ^ amoUnit_dat_r) :
			(amoUnit_opType == 5'b01100) ? (dCache_m_dat_r & amoUnit_dat_r) :
			(amoUnit_opType == 5'b01000) ? (dCache_m_dat_r | amoUnit_dat_r) :
			(amoUnit_opType == 5'b10000) ? // amomin.w
				(dCache_m_dat_i_lt_dCache_m_dat_o ? dCache_m_dat_r : amoUnit_dat_r) :
			(amoUnit_opType == 5'b10100) ? // amomax.w
				(!dCache_m_dat_i_lt_dCache_m_dat_o ? dCache_m_dat_r : amoUnit_dat_r) :
			(amoUnit_opType == 5'b11000) ? // amominu.w
				(dCache_m_dat_i_ltu_dCache_m_dat_o ? dCache_m_dat_r : amoUnit_dat_r) :
			(amoUnit_opType == 5'b11100) ? // amomaxu.w
				(!dCache_m_dat_i_ltu_dCache_m_dat_o ? dCache_m_dat_r : amoUnit_dat_r) :
			dCache_m_dat_r);
`else
		if (amoUnit_memAck)
			dCache_m_stb_i = 1'b1;
		dCache_m_lock_i = 1'b0;
		dCache_m_we_i = 1'b1;
		dCache_m_dat_i = (
			(amoUnit_opType == 5'b00000) ? (dCache_m_dat_r + dCache_m_dat_o) :
			(amoUnit_opType == 5'b00100) ? (dCache_m_dat_r ^ dCache_m_dat_o) :
			(amoUnit_opType == 5'b01100) ? (dCache_m_dat_r & dCache_m_dat_o) :
			(amoUnit_opType == 5'b01000) ? (dCache_m_dat_r | dCache_m_dat_o) :
			(amoUnit_opType == 5'b10000) ? // amomin.w
				(dCache_m_dat_i_lt_dCache_m_dat_o ? dCache_m_dat_r : dCache_m_dat_o) :
			(amoUnit_opType == 5'b10100) ? // amomax.w
				(!dCache_m_dat_i_lt_dCache_m_dat_o ? dCache_m_dat_r : dCache_m_dat_o) :
			(amoUnit_opType == 5'b11000) ? // amominu.w
				(dCache_m_dat_i_ltu_dCache_m_dat_o ? dCache_m_dat_r : dCache_m_dat_o) :
			(amoUnit_opType == 5'b11100) ? // amomaxu.w
				(!dCache_m_dat_i_ltu_dCache_m_dat_o ? dCache_m_dat_r : dCache_m_dat_o) :
			dCache_m_dat_r);
`endif
	end else if (dCache_m_rel) begin
		// A read of the reserved word selecting no byte, which releases the lock that the load-reserved
		// presented last took, cf. dCache_m_rel. The address is left as the load-reserved presented it,
		// dCache_m_addr_r holding it still, so that it adds no leg to the address mux. It is
		// acknowledged like a store, nothing waiting for its data.
		dCache_m_stb_i = 1'b1;
		dCache_m_lock_i = 1'b0;
		dCache_m_we_i = 1'b0;
		dCache_m_sel_i = {(WORDBITSZ/8){1'b0}};
	end else if (dCache_m_syn) begin
		// A read selecting no byte, which syncs with the ring, cf. dCache_m_ringSync. The address is left as
		// the request presented last left it, dCache_m_addr_r holding it still, so that it adds no leg to the
		// address mux; the data-cache does not access that word. It is acknowledged like a store, nothing
		// waiting for its data.
		dCache_m_stb_i = 1'b1;
		dCache_m_lock_i = 1'b0;
		dCache_m_we_i = 1'b0;
		dCache_m_sel_i = {(WORDBITSZ/8){1'b0}};
	end else begin
		// The request of the instruction at decode. Only its strobe tells whether it is issued, ie:
		// whether the instruction is valid, and whether the reservation of a store-conditional holds;
		// what it carries is meaningless while the strobe is low, hence is told from the decode
		// registers alone, so that the deep cone of iD_insn_valid and of _amoUnit_lrValid selects
		// neither the lock, the write enable nor the address which the data-cache is presented.
		dCache_m_stb_i = (iD_insn_valid &&
			(iD_isLoadOrLr || iD_isStore || (iD_isSc && _amoUnit_lrValid) || iD_isAMOonly));
		// A load-reserved and the read of an atomic memory operation request the lock.
		dCache_m_lock_i = (iD_isLr || iD_isAMOonly);
		dCache_m_we_i = (iD_isStore || iD_isSc);
		dCache_m_addr_i = { // MSB oring of ignored bits.
			|dCache_m_addr_i_[WORDBITSZ-1:(WORDBITSZ-MSBSZIGN-1)],
			dCache_m_addr_i_[(WORDBITSZ-MSBSZIGN-1)-1:CLOG2WORDBITSZBY8]};
		dCache_m_sel_i = dCache_m_sel_i_;
		if (!iD_isLoadOrLr)
			dCache_m_dat_i = dCache_m_dat_i_;
	end
end

always_ff @(posedge clk_i) begin
	if (rst_i) begin
		dCache_m_isAMOonly <= 1'b0;
	end else if (dCache_m_isAMOonly) begin
`ifdef PUAMOREGWB
		if (amoUnit_memAck_r)
			dCache_m_isAMOonly <= 1'b0;
`else
		if (amoUnit_memAck)
			dCache_m_isAMOonly <= 1'b0;
`endif
	end else if (iD_insn_valid) begin
		if (iD_isAMOonly) begin
			amoUnit_opType <= iD_func5;
			dCache_m_isAMOonly <= 1'b1;
		end
	end
end

always_ff @(posedge clk_i) begin
	// Note that dCache_m_max_pending blocks dCache_m_stb_i only for newly-issued operations
	// (__dCache_m_bsy stalls the memory op at decode, nulling iD_insn_valid); a retry under
	// dCache_m_bsy_r or the AMO write-back on amoUnit_memAck can still raise it.
	dCache_m_bsy_r <= (dCache_m_bsy_o && dCache_m_stb_i);
	if (dCache_m_stb_i) begin
		dCache_m_lock_r <= dCache_m_lock_i;
		dCache_m_we_r <= dCache_m_we_i;
		dCache_m_addr_r <= dCache_m_addr_i;
		dCache_m_sel_r <= dCache_m_sel_i;
		dCache_m_dat_r <= dCache_m_dat_i;
	end
	// dCache_m_lrOpen reads it as whether the request presented last is a locked read; without a ring, or
	// while ATOMIC_COHERENCE is null, nothing reads it so, and it keeps no reset.
	if (rst_i && ATOMIC_COHERENCE && dcache_coherency_en_i)
		dCache_m_lock_r <= 1'b0;
end

always_ff @(posedge clk_i) begin
	if (rst_i || !dCache_m_ringSync)
		dCache_m_synPend_r <= 1'b0;
	else if (iD_insn_valid && (iD_isFenceSync || (iD_isAMOonly && iD_insn[26] && iD_insn[25])))
		dCache_m_synPend_r <= 1'b1;
	else if (dCache_m_syn_stb)
		dCache_m_synPend_r <= 1'b0;
end

`ifdef SIMULATION_MONITOR
// The release of a load-reserved has the leg of the request ahead of that of the instruction at decode, cf.
// dCache_m_rel: should that instruction be one which presents a request, and be valid in that clockcycle,
// what it does at decode would be done, ie: its load queued, its atomic memory operation started, while the
// release is presented in its place, its acknowledgement then taken for that of the instruction. The stall of
// lsu.pu.sv on dCache_m_lrOpen is what rules it out. Also reported is a reservation valid while no
// load-reserved is open on a ring, which a store-conditional would then write under no lock. Neither is
// reported while ATOMIC_COHERENCE is null, no release being made then, nor any load-reserved told open.
// The sync has its leg ahead of that of the instruction at decode as well, cf. dCache_m_syn, and is
// reported likewise; the stall of lsu.pu.sv on dCache_m_synPend_r is what rules that out.
reg dCache_m_relOverInsn_r;
reg dCache_m_synOverInsn_r;
reg amoUnit_lrValidNotOpen_r;
always_ff @(posedge clk_i) begin
	if (rst_i) begin
		dCache_m_relOverInsn_r <= 1'b0;
		dCache_m_synOverInsn_r <= 1'b0;
		amoUnit_lrValidNotOpen_r <= 1'b0;
	end else begin
		if (dCache_m_syn_stb && iD_insn_valid && (iD_isLoadOrLr || iD_isStore || (iD_isSc && _amoUnit_lrValid) || iD_isAMOonly) &&
			!dCache_m_synOverInsn_r) begin
			dCache_m_synOverInsn_r <= 1'b1;
			$display("pu%0d: error: a sync is presented in place of the request of a valid instruction, iD_pc %h",
				PUID, iD_pc);
			$fflush();
		end
		if (dCache_m_rel_stb && iD_insn_valid && (iD_isLoadOrLr || iD_isStore || (iD_isSc && _amoUnit_lrValid) || iD_isAMOonly) &&
			!dCache_m_relOverInsn_r) begin
			dCache_m_relOverInsn_r <= 1'b1;
			$display("pu%0d: error: the release of a load-reserved is presented in place of the request of a valid instruction, iD_pc %h",
				PUID, iD_pc);
			$fflush();
		end
		if (ATOMIC_COHERENCE && dcache_coherency_en_i && amoUnit_lrValid && !dCache_m_lrOpen && !amoUnit_lrValidNotOpen_r) begin
			amoUnit_lrValidNotOpen_r <= 1'b1;
			$display("pu%0d: error: a reservation is valid while no load-reserved is open, iD_pc %h", PUID, iD_pc);
			$fflush();
		end
	end
end
`endif

reg dcache_m_addr_misaligned; // ### comb-block-reg.

generate if (WORDBITSZ == 32) begin
always_comb begin
	dCache_m_sel_i_ = {(WORDBITSZ/8){1'b0}};
	dCache_m_dat_i_ = {WORDBITSZ{1'b0}};
	dcache_m_addr_misaligned = 0;
	if (iD_func3[1:0] == 0) begin
		if (dCache_m_addr_i_[1:0] == 0) begin
			dCache_m_sel_i_ = 4'b0001;
			dCache_m_dat_i_ = {{24{1'b0}}, iD_rs2[7:0]};
		end else if (dCache_m_addr_i_[1:0] == 1) begin
			dCache_m_sel_i_ = 4'b0010;
			dCache_m_dat_i_ = {{16{1'b0}}, iD_rs2[7:0], {8{1'b0}}};
		end else if (dCache_m_addr_i_[1:0] == 2) begin
			dCache_m_sel_i_ = 4'b0100;
			dCache_m_dat_i_ = {{8{1'b0}}, iD_rs2[7:0], {16{1'b0}}};
		end else /*if (dCache_m_addr_i_[1:0] == 3)*/ begin
			dCache_m_sel_i_ = 4'b1000;
			dCache_m_dat_i_ = {iD_rs2[7:0], {24{1'b0}}};
		end
	end else if (iD_func3[1:0] == 1) begin
		if (dCache_m_addr_i_[1]) begin
			dCache_m_sel_i_ = 4'b1100;
			dCache_m_dat_i_ = {iD_rs2[15:0], {16{1'b0}}};
		end else begin
			dCache_m_sel_i_ = 4'b0011;
			dCache_m_dat_i_ = {{16{1'b0}}, iD_rs2[15:0]};
		end
		dcache_m_addr_misaligned = dCache_m_addr_i_[0];
	end else if (iD_func3[1:0] == 2) begin
		dCache_m_sel_i_ = 4'b1111;
		dCache_m_dat_i_ = iD_rs2;
		dcache_m_addr_misaligned = (|dCache_m_addr_i_[1:0]);
	end else;
end
end endgenerate
generate if (WORDBITSZ == 64) begin
always_comb begin
	dCache_m_sel_i_ = {(WORDBITSZ/8){1'b0}};
	dCache_m_dat_i_ = {WORDBITSZ{1'b0}};
	dcache_m_addr_misaligned = 0;
	if (iD_func3[1:0] == 0) begin
		if (dCache_m_addr_i_[2:0] == 0) begin
			dCache_m_sel_i_ = 8'b00000001;
			dCache_m_dat_i_ = {{56{1'b0}}, iD_rs2[7:0]};
		end else if (dCache_m_addr_i_[2:0] == 1) begin
			dCache_m_sel_i_ = 8'b00000010;
			dCache_m_dat_i_ = {{48{1'b0}}, iD_rs2[7:0], {8{1'b0}}};
		end else if (dCache_m_addr_i_[2:0] == 2) begin
			dCache_m_sel_i_ = 8'b00000100;
			dCache_m_dat_i_ = {{40{1'b0}}, iD_rs2[7:0], {16{1'b0}}};
		end else if (dCache_m_addr_i_[2:0] == 3) begin
			dCache_m_sel_i_ = 8'b00001000;
			dCache_m_dat_i_ = {{32{1'b0}}, iD_rs2[7:0], {24{1'b0}}};
		end else if (dCache_m_addr_i_[2:0] == 4) begin
			dCache_m_sel_i_ = 8'b00010000;
			dCache_m_dat_i_ = {{24{1'b0}}, iD_rs2[7:0], {32{1'b0}}};
		end else if (dCache_m_addr_i_[2:0] == 5) begin
			dCache_m_sel_i_ = 8'b00100000;
			dCache_m_dat_i_ = {{16{1'b0}}, iD_rs2[7:0], {40{1'b0}}};
		end else if (dCache_m_addr_i_[2:0] == 6) begin
			dCache_m_sel_i_ = 8'b01000000;
			dCache_m_dat_i_ = {{8{1'b0}}, iD_rs2[7:0], {48{1'b0}}};
		end else /*if (dCache_m_addr_i_[2:0] == 7)*/ begin
			dCache_m_sel_i_ = 8'b10000000;
			dCache_m_dat_i_ = {iD_rs2[7:0], {56{1'b0}}};
		end
	end else if (iD_func3[1:0] == 1) begin
		if (dCache_m_addr_i_[2:1] == 0) begin
			dCache_m_sel_i_ = 8'b00000011;
			dCache_m_dat_i_ = {{48{1'b0}}, iD_rs2[15:0]};
		end else if (dCache_m_addr_i_[2:1] == 1) begin
			dCache_m_sel_i_ = 8'b00001100;
			dCache_m_dat_i_ = {{32{1'b0}}, iD_rs2[15:0], {16{1'b0}}};
		end else if (dCache_m_addr_i_[2:1] == 2) begin
			dCache_m_sel_i_ = 8'b00110000;
			dCache_m_dat_i_ = {{16{1'b0}}, iD_rs2[15:0], {32{1'b0}}};
		end else /*if (dCache_m_addr_i_[2:1] == 3)*/ begin
			dCache_m_sel_i_ = 8'b11000000;
			dCache_m_dat_i_ = {iD_rs2[15:0], {48{1'b0}}};
		end
		dcache_m_addr_misaligned = dCache_m_addr_i_[0];
	end else if (iD_func3[1:0] == 2) begin
		if (dCache_m_addr_i_[2]) begin
			dCache_m_sel_i_ = 8'b11110000;
			dCache_m_dat_i_ = {iD_rs2[31:0], {32{1'b0}}};
		end else begin
			dCache_m_sel_i_ = 8'b00001111;
			dCache_m_dat_i_ = {{32{1'b0}}, iD_rs2[31:0]};
		end
		dcache_m_addr_misaligned = (|dCache_m_addr_i_[1:0]);
	end else /*if (iD_func3[1:0] == 3)*/ begin
		dCache_m_sel_i_ = 8'b11111111;
		dCache_m_dat_i_ = iD_rs2;
		dcache_m_addr_misaligned = (|dCache_m_addr_i_[2:0]);
	end
end
end endgenerate
