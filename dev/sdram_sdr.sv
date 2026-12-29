// SPDX-License-Identifier: GPL-2.0-or-later
// (c) 2015 admin@ultra-embedded.com
// (c) 2026 William Fonkou Tambe

// SDRAM memory peripheral.
// Ported from ultra-embedded.com's simple SDRAM controller:
// https://github.com/ultraembedded/cores/tree/master/sdram

// The row management strategy is to leave active rows open until a periodic
// auto refresh closes all open rows at once, or until a bank needs to open
// another row due to a read or write request.
// This IP supports one open active row per bank (4 at the default geometry).
// When accessing open rows, reads and writes can be pipelined to achieve full
// SDRAM bus utilization, however switching between reads & writes takes a few
// cycles: a 16bits chip takes a read or a write every other clockcycle, each
// taking two beats; a 32bits chip takes a read every clockcycle, and a write
// every other.

// Parameters:
//
// SDRAM_MHZ
// 	Frequency in MHz of the clock signal "clk_i".
//
// SDRAM_ROW_W
// SDRAM_COL_W
// SDRAM_BANK_W
// 	Row, column and bank address width of the SDRAM chip.
//
// SDRAM_DATA_W
// 	Data bus width of the SDRAM chip, either 16 or 32: a wishbone word
// 	maps onto two consecutive 16bits columns, which a BL=2 burst covers
// 	in a single command, or onto a single 32bits column (BL=1).
//
// SDRAM_REFRESH_CNT
// 	Count of AUTO REFRESH commands the SDRAM chip requires every 64ms;
// 	it defaults to the row count, while some chips require more,
// 	ie: 4096 for a chip of 2048 rows.
//
// SDRAM_START_US
// 	Microseconds which the initialization waits before raising CKE,
// 	after the first reset which follows the configuration of the FPGA:
// 	the power-up wait which the SDRAM chip requires with its clock
// 	running, ie: 100 or 200.
//
// SDRAM_RESTART_US
// 	Microseconds which the initialization waits after any later reset;
// 	it defaults to SDRAM_START_US. A row which a reset finds open stays
// 	open until the initialization precharges all banks, hence the wait
// 	must remain below the tRAS(max) of the chip, ie: 1 against 120.
//
// SDRAM_CAS_LATENCY
// 	CAS latency programmed in the SDRAM chip mode register;
// 	only the value 2 has been validated in simulation.
//
// SDRAM_READ_DELAY
// 	Clockcycles by which the sampling of the read data is delayed beyond
// 	the SDRAM_CAS_LATENCY ones which follow the clockedge launching a
// 	READ command; the delays of the pads, and a clk_sdram_i which a PLL
// 	shifts, can bring the beats into later clockcycles; it defaults to 0.
//
// SDRAM_TARGET
// 	"XILINX" uses the ODDR/IOBUF primitives of the 7-series for the pads,
// 	"ALTERA" uses an altddio_out primitive for the clock pad
// 	and lets the tool infer the data pad tristates,
// 	"GOWIN" uses an ODDR primitive for the clock pad
// 	and lets the tool infer the data pad tristates,
// 	while any other value uses portable verilog.
//
// SDRAM_ALTERA_FAMILY
// 	Device family name given to the altddio_out primitive's
// 	intended_device_family parameter when SDRAM_TARGET is "ALTERA";
// 	any family for which quartus implements altddio_out is valid,
// 	ie: "Cyclone IV E", "Cyclone 10 LP".

// Ports:
//
// rst_i
// 	When held high at the rising edge
// 	of the clock signal, the module resets.
// 	It must be held low for normal operation.
//
// clk_i
// 	Clock signal.
//
// clk_sdram_i
// 	Clock signal which is forwarded, inverted, as the clock of the SDRAM
// 	chip: either clk_i, from which the chip clock lags by half a period,
// 	or a copy of clk_i which a PLL shifts by a phase, from which the chip
// 	clock lags by that phase more; it is a port of every SDRAM_TARGET.
//
// wb_stb_i
// wb_we_i
// wb_addr_i
// wb_sel_i
// wb_dat_i
// wb_bsy_o
// wb_ack_o
// wb_dat_o
// 	Slave memory interface.
//
// sdram_clk_o
// sdram_cke_o
// sdram_cs_o
// sdram_ras_o
// sdram_cas_o
// sdram_we_o
// sdram_dqm_o
// sdram_addr_o
// sdram_ba_o
// sdram_data_io
// 	SDRAM chip interface.

module sdram_sdr (

	 rst_i

	,clk_i
	,clk_sdram_i

	,wb_stb_i
	,wb_we_i
	,wb_addr_i
	,wb_sel_i
	,wb_dat_i
	,wb_bsy_o
	,wb_ack_o
	,wb_dat_o

	,sdram_clk_o
	,sdram_cke_o
	,sdram_cs_o
	,sdram_ras_o
	,sdram_cas_o
	,sdram_we_o
	,sdram_dqm_o
	,sdram_addr_o
	,sdram_ba_o
	,sdram_data_io
);

`include "lib/clog2.sv"

parameter SDRAM_MHZ           = 50;
parameter SDRAM_ROW_W         = 13;
parameter SDRAM_COL_W         = 9;
parameter SDRAM_BANK_W        = 2;
parameter SDRAM_DATA_W        = 16;
parameter SDRAM_REFRESH_CNT   = (2 ** SDRAM_ROW_W);
parameter SDRAM_START_US      = 100;
parameter SDRAM_RESTART_US    = SDRAM_START_US;
parameter SDRAM_CAS_LATENCY   = 2;
parameter SDRAM_READ_DELAY    = 0;
parameter SDRAM_TARGET        = "XILINX";
parameter SDRAM_ALTERA_FAMILY = "Cyclone IV E";

// One data mask bit per byte of the sdram data bus.
localparam SDRAM_DQM_W = (SDRAM_DATA_W / 8);

localparam SDRAM_ADDR_W         = (SDRAM_ROW_W + SDRAM_COL_W + SDRAM_BANK_W);
localparam SDRAM_BANKS          = (2 ** SDRAM_BANK_W);
localparam SDRAM_START_DELAY    = ((SDRAM_START_US * 1000) / (1000 / SDRAM_MHZ));
localparam SDRAM_RESTART_DELAY  = ((SDRAM_RESTART_US * 1000) / (1000 / SDRAM_MHZ));
// tREFI: maximum interval between AUTO REFRESH commands, insuring that
// SDRAM_REFRESH_CNT of them are issued every 64ms.
localparam SDRAM_TREFI_CYCLES   = ((64000 * SDRAM_MHZ) / SDRAM_REFRESH_CNT);

localparam CMD_W         = 4;
localparam CMD_NOP       = 4'b0111;
localparam CMD_ACTIVE    = 4'b0011;
localparam CMD_READ      = 4'b0101;
localparam CMD_WRITE     = 4'b0100;
localparam CMD_TERMINATE = 4'b0110;
localparam CMD_PRECHARGE = 4'b0010;
localparam CMD_REFRESH   = 4'b0001;
localparam CMD_LOAD_MODE = 4'b0000;

// Mode: Burst Length = 4 bytes, ie: BL=2 with a 16bits chip and BL=1 with
// a 32bits chip; sized to the address pins, the reserved bits above A9
// being null whatever their count.
localparam [SDRAM_ROW_W-1:0] MODE_REG = {
	{(SDRAM_ROW_W-10){1'b0}},1'b0,2'b00,3'(SDRAM_CAS_LATENCY),1'b0,
	((SDRAM_DATA_W == 32) ? 3'b000 : 3'b001)};

// SM states.
localparam STATE_W         = 4;
localparam STATE_INIT      = 4'd0;
localparam STATE_DELAY     = 4'd1;
localparam STATE_IDLE      = 4'd2;
localparam STATE_ACTIVATE  = 4'd3;
localparam STATE_READ      = 4'd4;
localparam STATE_READ_WAIT = 4'd5;
localparam STATE_WRITE0    = 4'd6;
localparam STATE_WRITE1    = 4'd7;
localparam STATE_PRECHARGE = 4'd8;
localparam STATE_REFRESH   = 4'd9;

localparam AUTO_PRECHARGE = 10;
localparam ALL_BANKS      = 10;

localparam CYCLE_TIME_NS = (1000 / SDRAM_MHZ);

// SDRAM timing.
localparam SDRAM_TRCD_CYCLES = ((20 + (CYCLE_TIME_NS-1)) / CYCLE_TIME_NS);
localparam SDRAM_TRP_CYCLES  = ((20 + (CYCLE_TIME_NS-1)) / CYCLE_TIME_NS);
localparam SDRAM_TRFC_CYCLES = ((60 + (CYCLE_TIME_NS-1)) / CYCLE_TIME_NS);

// Inherently 32bits, like the sdram side; hence a localparam.
localparam WORDBITSZ = 32;

localparam CLOG2WORDBITSZBY8 = clog2(WORDBITSZ/8);
localparam ADDRBITSZ = (WORDBITSZ-CLOG2WORDBITSZBY8);

localparam MAPSZ = ((2 ** SDRAM_ADDR_W) * (SDRAM_DATA_W/8));

localparam MSBSZIGN = (WORDBITSZ-clog2(MAPSZ));

input wire rst_i;

input wire clk_i;
input wire clk_sdram_i;

input  wire                               wb_stb_i;
input  wire                               wb_we_i;
input  wire [(ADDRBITSZ-MSBSZIGN) -1 : 0] wb_addr_i;
input  wire [(WORDBITSZ/8) -1 : 0]        wb_sel_i;
input  wire [WORDBITSZ -1 : 0]            wb_dat_i;
output wire                               wb_bsy_o;
output reg                                wb_ack_o;
output wire [WORDBITSZ -1 : 0]            wb_dat_o;

output wire                    sdram_clk_o;
output wire                    sdram_cke_o;
output wire                    sdram_cs_o;
output wire                    sdram_ras_o;
output wire                    sdram_cas_o;
output wire                    sdram_we_o;
output wire [SDRAM_DQM_W-1:0]  sdram_dqm_o;
output wire [SDRAM_ROW_W-1:0]  sdram_addr_o;
output wire [SDRAM_BANK_W-1:0] sdram_ba_o;
inout  wire [SDRAM_DATA_W-1:0] sdram_data_io;

`ifdef SIMULATION_MONITOR
// tWR (in ns) and tMRD (specified in clockcycles) are met structurally by
// the fsm rather than counted; declared for the SIMULATION_MONITOR configuration
// sanity checks below the port declarations.
localparam SDRAM_TWR_CYCLES  = ((15 + (CYCLE_TIME_NS-1)) / CYCLE_TIME_NS);
localparam SDRAM_TMRD_CYCLES = 2;
// Configuration sanity checks: the timings the fsm meets structurally
// rather than counted, which bound how high SDRAM_MHZ can go, and the
// address pins the fsm requires.
initial begin
	// A10 must exist: it selects all banks for PRECHARGE, and disables
	// auto precharge for READ and WRITE.
	if (SDRAM_ROW_W < 11) begin
		$display("sdram_sdr: error: SDRAM_ROW_W too small for A10");
		$finish;
	end
	// A wishbone word is two beats of a 16bits chip or one of a 32bits chip.
	if (SDRAM_DATA_W != 16 && SDRAM_DATA_W != 32) begin
		$display("sdram_sdr: error: SDRAM_DATA_W neither 16 nor 32");
		$finish;
	end
	// The earliest PRECHARGE after a WRITE is 2 clockcycles after its
	// last data beat (WRITE1 -> IDLE -> PRECHARGE), 3 with a 32bits chip.
	if (SDRAM_TWR_CYCLES > 2) begin
		$display("sdram_sdr: error: SDRAM_MHZ too high for tWR");
		$finish;
	end
	// STATE_INIT spaces its commands 10 clockcycles apart.
	if (SDRAM_TRFC_CYCLES > 10 || SDRAM_TMRD_CYCLES > 10) begin
		$display("sdram_sdr: error: SDRAM_MHZ too high for the init sequence command spacing");
		$finish;
	end
end
`endif

// Xilinx placement pragmas:
//synthesis attribute IOB of command_q is "TRUE"
//synthesis attribute IOB of addr_q is "TRUE"
//synthesis attribute IOB of dqm_q is "TRUE"
//synthesis attribute IOB of cke_q is "TRUE"
//synthesis attribute IOB of bank_q is "TRUE"
//synthesis attribute IOB of data_q is "TRUE"
//synthesis attribute IOB of data_rd_en_q is "TRUE"

reg [CMD_W-1:0]        command_q;
reg [SDRAM_ROW_W-1:0]  addr_q;
reg [SDRAM_DATA_W-1:0] data_q;
// The tristate sense of the data pads, one bit per pad so that each pad
// has its own register, as the XILINX arm requires to pack them in the
// I/O tiles; the other arms use bit 0.
reg [SDRAM_DATA_W-1:0] data_rd_en_q;
reg [SDRAM_DQM_W-1:0]  dqm_q;
reg                    cke_q;
reg [SDRAM_BANK_W-1:0] bank_q;

// Buffer a beat during read and write commands.
reg [SDRAM_DATA_W-1:0] data_buffer_q;
reg [SDRAM_DQM_W-1:0]  dqm_buffer_q;

wire [SDRAM_DATA_W-1:0] sdram_data_in_w;

reg refresh_q;

reg [SDRAM_BANKS-1:0] row_open_q;
reg [SDRAM_ROW_W-1:0] active_row_q[0:SDRAM_BANKS-1];

reg [STATE_W-1:0] state_q;
reg [STATE_W-1:0] next_state_r;
reg [STATE_W-1:0] target_state_r;
reg [STATE_W-1:0] target_state_q;
reg [STATE_W-1:0] delay_state_q;

// Address bits.
// wb_addr_i is a device relative 32bits-word address; a 16bits sdram bursts
// two columns per access (BL=2), hence the column address is the word index
// shifted up by one with a null lsb, while a 32bits sdram has the word index
// itself as column address; the bank and row fields sit directly above that
// word index, which is SDRAM_WCOL_W bits wide.
localparam SDRAM_WCOL_W = ((SDRAM_DATA_W == 32) ? SDRAM_COL_W : (SDRAM_COL_W-1));
wire [SDRAM_ROW_W-1:0]  addr_col_w;
wire [SDRAM_ROW_W-1:0]  addr_row_w  = wb_addr_i[(SDRAM_WCOL_W+SDRAM_BANK_W) +: SDRAM_ROW_W];
wire [SDRAM_BANK_W-1:0] addr_bank_w = wb_addr_i[SDRAM_WCOL_W +: SDRAM_BANK_W];
generate if (SDRAM_DATA_W == 32) begin :gen_addr_col_x32
    assign addr_col_w = {{(SDRAM_ROW_W-SDRAM_COL_W){1'b0}}, wb_addr_i[0 +: SDRAM_COL_W]};
end else begin :gen_addr_col_x16
    assign addr_col_w = {{(SDRAM_ROW_W-SDRAM_COL_W){1'b0}}, wb_addr_i[0 +: (SDRAM_COL_W-1)], 1'b0};
end
endgenerate

// Live row-hit validation of the request being presented; a request is
// only accepted in STATE_READ/STATE_WRITE0 when it still matches an open
// row and the expected direction, which makes it safe for a master to be
// preempted while "wb_bsy_o" is high; a request which no longer matches
// gets redispatched from STATE_IDLE.
wire rqst_hit_w = (row_open_q[addr_bank_w] && addr_row_w == active_row_q[addr_bank_w]);

// Target captured when STATE_IDLE commits to a dispatch; STATE_PRECHARGE
// and STATE_ACTIVATE must use it instead of the live request, otherwise a
// preemption mid-dispatch could aim CMD_ACTIVE at an already-open bank,
// which is illegal for the sdram chip.
reg [SDRAM_ROW_W-1:0]  dispatch_row_q;
reg [SDRAM_BANK_W-1:0] dispatch_bank_q;
wire rd_rqst_w  = ((state_q == STATE_READ)   && !wb_we_i && rqst_hit_w);
// A write may only be accepted once no read is in flight: the redispatch
// path can otherwise place STATE_WRITE0 in the very clockcycle in which
// rd_q completes a read, which would clobber data_buffer_q, and at odd
// SDRAM_CAS_LATENCY values merge the two acks into one. Every normally
// dispatched write reaches STATE_WRITE0 with rd_q already null, so this
// only delays a write swapped in behind an in-flight read.
wire rd_inflight_w; // (|rd_q), assigned where rd_q is declared
wire wr_rqst_w  = ((state_q == STATE_WRITE0) &&  wb_we_i && rqst_hit_w && !rd_inflight_w);
wire rd_issue_w = (rd_rqst_w && wb_stb_i);
wire wr_issue_w = (wr_rqst_w && wb_stb_i);

// SDRAM State Machine.
always_comb begin
    next_state_r   = state_q;
    target_state_r = target_state_q;
    case (state_q)
    STATE_INIT : begin
        if (refresh_q)
            next_state_r = STATE_IDLE;
    end
    STATE_IDLE: begin
        // Pending refresh.
        // Note: tRAS (open row time) cannot be exceeded due to periodic
        //        auto refreshes.
        if (refresh_q) begin
            // Close open rows, then refresh.
            if (|row_open_q)
                next_state_r = STATE_PRECHARGE;
            else
                next_state_r = STATE_REFRESH;

            target_state_r = STATE_REFRESH;
        end
        // Access request.
        else if (wb_stb_i) begin
            // Open row hit.
            if (rqst_hit_w) begin
                if (wb_we_i)
                    next_state_r = STATE_WRITE0;
                else
                    next_state_r = STATE_READ;
            end
            // Row miss, close row, open new row.
            else if (row_open_q[addr_bank_w]) begin
                next_state_r = STATE_PRECHARGE;
                if (wb_we_i)
                    target_state_r = STATE_WRITE0;
                else
                    target_state_r = STATE_READ;
            end
            // No open row, open row.
            else begin
                next_state_r   = STATE_ACTIVATE;
                if (wb_we_i)
                    target_state_r = STATE_WRITE0;
                else
                    target_state_r = STATE_READ;
            end
        end
    end
    STATE_ACTIVATE: begin
        // Proceed to read or write state.
        next_state_r = target_state_r;
    end
    STATE_READ: begin
        // Do not wait for read data when the request was
        // preempted or no longer matches; instead redispatch.
        // A 32bits chip, whose read takes a single beat, takes
        // the next read in the next clockcycle, unless a refresh
        // is pending; a 16bits chip waits for its second beat.
        if (rd_issue_w)
            next_state_r = ((SDRAM_DATA_W == 32) && !refresh_q) ?
                STATE_READ : STATE_READ_WAIT;
        else
            next_state_r = STATE_IDLE;
    end
    STATE_READ_WAIT: begin
        next_state_r = STATE_IDLE;
        // Another pending read request (with no refresh pending).
        if (!refresh_q && wb_stb_i && !wb_we_i) begin
            // Open row hit.
            if (rqst_hit_w)
                next_state_r = STATE_READ;
        end
    end
    STATE_WRITE0: begin
        // Do not continue the write burst when the request was
        // preempted or no longer matches; instead redispatch.
        if (wr_issue_w)
            next_state_r = STATE_WRITE1;
        else
            next_state_r = STATE_IDLE;
    end
    STATE_WRITE1: begin
        next_state_r = STATE_IDLE;
        // Another pending write request (with no refresh pending).
        if (!refresh_q && wb_stb_i && wb_we_i) begin
            // Open row hit.
            if (rqst_hit_w)
                next_state_r = STATE_WRITE0;
        end
    end
    STATE_PRECHARGE: begin
        // Closing row to perform refresh.
        if (target_state_r == STATE_REFRESH)
            next_state_r = STATE_REFRESH;
        // Must be closing row to open another.
        else
            next_state_r = STATE_ACTIVATE;
    end
    STATE_REFRESH: begin
        next_state_r = STATE_IDLE;
    end
    STATE_DELAY: begin
        next_state_r = delay_state_q;
    end
    default:;
    endcase
end

localparam DELAY_W = 4;

reg [DELAY_W-1:0] delay_q;
reg [DELAY_W-1:0] delay_r;

always_comb begin
    case (state_q)
    STATE_ACTIVATE: begin
        // tRCD (ACTIVATE -> READ / WRITE)
        delay_r = SDRAM_TRCD_CYCLES;
    end
    STATE_READ_WAIT: begin
        delay_r = SDRAM_CAS_LATENCY;
        // Another pending read request (with no refresh pending)
        if (!refresh_q && wb_stb_i && !wb_we_i) begin
            // Open row hit
            if (rqst_hit_w)
                delay_r = 4'd0;
        end
    end
    STATE_PRECHARGE: begin
        // tRP (PRECHARGE -> ACTIVATE)
        delay_r = SDRAM_TRP_CYCLES;
    end
    STATE_REFRESH: begin
        // tRFC
        delay_r = SDRAM_TRFC_CYCLES;
    end
    STATE_DELAY: begin
        delay_r = delay_q - 4'd1;
    end
    default: begin
        delay_r = {DELAY_W{1'b0}};
    end
    endcase
end

// Record target state.
always_ff @(posedge clk_i)
if (rst_i)
    target_state_q <= STATE_IDLE;
else
    target_state_q <= target_state_r;

// Record the dispatch target when STATE_IDLE commits to an access.
always_ff @(posedge clk_i)
if (state_q == STATE_IDLE && !refresh_q && wb_stb_i) begin
    dispatch_row_q  <= addr_row_w;
    dispatch_bank_q <= addr_bank_w;
end

// Record delayed state.
always_ff @(posedge clk_i)
if (rst_i)
    delay_state_q <= STATE_IDLE;
// On entering into delay state, record intended next state.
else if (state_q != STATE_DELAY && delay_r != {DELAY_W{1'b0}})
    delay_state_q <= next_state_r;

// Update actual state.
always_ff @(posedge clk_i)
if (rst_i)
    state_q <= STATE_INIT;
// Delaying.
else if (delay_r != {DELAY_W{1'b0}})
    state_q <= STATE_DELAY;
else
    state_q <= next_state_r;

// Update delay flops.
always_ff @(posedge clk_i)
if (rst_i)
    delay_q <= {DELAY_W{1'b0}};
else
    delay_q <= delay_r;

localparam REFRESH_CNT_W = 17;

// The wait of the initialization: SDRAM_START_DELAY until the first
// initialization after the configuration of the FPGA has raised CKE, which
// started_q records and only that configuration clears, then
// SDRAM_RESTART_DELAY.
wire [REFRESH_CNT_W-1:0] start_delay_w;
generate if (SDRAM_RESTART_DELAY != SDRAM_START_DELAY) begin :gen_restart
    reg started_q = 1'b0;
    always_ff @(posedge clk_i)
    if (cke_q)
        started_q <= 1'b1;
    assign start_delay_w = (started_q ? SDRAM_RESTART_DELAY : SDRAM_START_DELAY);
end else begin :gen_start
    assign start_delay_w = SDRAM_START_DELAY;
end endgenerate

// Refresh counter.
reg [REFRESH_CNT_W-1:0] refresh_timer_q;
always_ff @(posedge clk_i)
if (rst_i)
    refresh_timer_q <= start_delay_w + 100;
else if (refresh_timer_q == {REFRESH_CNT_W{1'b0}})
    refresh_timer_q <= (SDRAM_TREFI_CYCLES - 1);
else
    refresh_timer_q <= refresh_timer_q - 1;

always_ff @(posedge clk_i)
if (rst_i)
    refresh_q <= 1'b0;
else if (refresh_timer_q == {REFRESH_CNT_W{1'b0}})
    refresh_q <= 1'b1;
else if (state_q == STATE_REFRESH)
    refresh_q <= 1'b0;

reg [SDRAM_DATA_W-1:0] sample_data0_q;
generate if (SDRAM_TARGET == "GOWIN") begin :gen_sample_negedge
// The gowin arm samples the read data on the falling edge of clk_i: its
// flops cannot sit in the iologic with the open-source flow, as the
// gowin_pack of oss-cad-suite 20261124 leaves such registers unconfigured,
// ie: every read returns 0; from the farthest dq pads, the routing to the
// flops in the fabric then makes the data arrive at 54MHz after the rising
// edge, which comes half a period after the chip's clock edge; the falling
// edge, half a period later, still falls within the beat, and
// sample_data_q takes it at the same rising edge as it would otherwise.
always_ff @(negedge clk_i)
if (rst_i)
    sample_data0_q <= {SDRAM_DATA_W{1'b0}};
else
    sample_data0_q <= sdram_data_in_w;
end else begin :gen_sample_posedge
always_ff @(posedge clk_i)
if (rst_i)
    sample_data0_q <= {SDRAM_DATA_W{1'b0}};
else
    sample_data0_q <= sdram_data_in_w;
end endgenerate

reg [SDRAM_DATA_W-1:0] sample_data_q;
always_ff @(posedge clk_i)
if (rst_i)
    sample_data_q <= {SDRAM_DATA_W{1'b0}};
else
    sample_data_q <= sample_data0_q;

integer idx;

always_ff @(posedge clk_i)
if (rst_i) begin

    command_q       <= CMD_NOP;
    data_q          <= {SDRAM_DATA_W{1'b0}};
    addr_q          <= {SDRAM_ROW_W{1'b0}};
    bank_q          <= {SDRAM_BANK_W{1'b0}};
    cke_q           <= 1'b0;
    dqm_q           <= {SDRAM_DQM_W{1'b0}};
    data_rd_en_q    <= {SDRAM_DATA_W{1'b1}};
    dqm_buffer_q    <= {SDRAM_DQM_W{1'b0}};

    for (idx=0;idx<SDRAM_BANKS;idx=idx+1)
        active_row_q[idx] <= {SDRAM_ROW_W{1'b0}};

    row_open_q      <= {SDRAM_BANKS{1'b0}};

end else begin

    case (state_q)
    default: begin
        command_q    <= CMD_NOP;
        addr_q       <= {SDRAM_ROW_W{1'b0}};
        bank_q       <= {SDRAM_BANK_W{1'b0}};
        data_rd_en_q <= {SDRAM_DATA_W{1'b1}};
    end
    STATE_INIT:
    begin
        // The commands below are spaced 10 clockcycles apart, which meets
        // tMRD and tRFC; checked against SDRAM_TMRD_CYCLES and
        // SDRAM_TRFC_CYCLES under SIMULATION_MONITOR.
        // Assert CKE.
        if (refresh_timer_q == 50) begin
            // Assert CKE after the wait of the initialization.
            cke_q <= 1'b1;
        end
        // PRECHARGE.
        else if (refresh_timer_q == 40) begin
            // Precharge all banks.
            command_q           <= CMD_PRECHARGE;
            addr_q[ALL_BANKS]   <= 1'b1;
        end
        // 2 x REFRESH (with at least tREF wait).
        else if (refresh_timer_q == 20 || refresh_timer_q == 30) begin
            command_q <= CMD_REFRESH;
        end
        // Load mode register.
        else if (refresh_timer_q == 10) begin
            command_q <= CMD_LOAD_MODE;
            addr_q    <= MODE_REG;
        end
        // Other cycles during init - just NOP.
        else begin
            command_q   <= CMD_NOP;
            addr_q      <= {SDRAM_ROW_W{1'b0}};
            bank_q      <= {SDRAM_BANK_W{1'b0}};
        end
    end
    STATE_ACTIVATE: begin
        // Select a row and activate it.
        command_q <= CMD_ACTIVE;
        addr_q    <= dispatch_row_q;
        bank_q    <= dispatch_bank_q;

        active_row_q[dispatch_bank_q] <= dispatch_row_q;
        row_open_q[dispatch_bank_q]   <= 1'b1;
    end
    STATE_PRECHARGE: begin
        // tWR is met structurally: the earliest PRECHARGE after a WRITE is
        // 2 clockcycles after its last data beat (WRITE1 -> IDLE -> STATE_PRECHARGE),
        // 3 with a 32bits chip; checked against SDRAM_TWR_CYCLES under SIMULATION_MONITOR.
        // Precharge due to refresh, close all banks.
        if (target_state_r == STATE_REFRESH) begin
            // Precharge all banks.
            command_q         <= CMD_PRECHARGE;
            addr_q[ALL_BANKS] <= 1'b1;
            row_open_q        <= {SDRAM_BANKS{1'b0}};
        end else begin
            // Precharge specific banks.
            command_q         <= CMD_PRECHARGE;
            addr_q[ALL_BANKS] <= 1'b0;
            bank_q            <= dispatch_bank_q;

            row_open_q[dispatch_bank_q] <= 1'b0;
        end
    end
    STATE_REFRESH: begin
        // Auto refresh.
        command_q <= CMD_REFRESH;
        addr_q    <= {SDRAM_ROW_W{1'b0}};
        bank_q    <= {SDRAM_BANK_W{1'b0}};
    end
    STATE_READ: begin
        // Issue no command when the request was preempted or no longer matches.
        if (rd_issue_w) begin
            command_q <= CMD_READ;
            addr_q    <= addr_col_w;
            bank_q    <= addr_bank_w;

            // Disable auto precharge (auto close of row).
            addr_q[AUTO_PRECHARGE] <= 1'b0;

            // Read mask (all bytes in burst).
            dqm_q <= {SDRAM_DQM_W{1'b0}};
        end else begin
            command_q    <= CMD_NOP;
            addr_q       <= {SDRAM_ROW_W{1'b0}};
            bank_q       <= {SDRAM_BANK_W{1'b0}};
            data_rd_en_q <= {SDRAM_DATA_W{1'b1}};
        end
    end
    STATE_WRITE0: begin
        // Issue no command when the request was preempted or no longer matches.
        if (wr_issue_w) begin
            command_q <= CMD_WRITE;
            addr_q    <= addr_col_w;
            bank_q    <= addr_bank_w;
            data_q    <= wb_dat_i[SDRAM_DATA_W-1:0];

            // Disable auto precharge (auto close of row).
            addr_q[AUTO_PRECHARGE] <= 1'b0;

            // Write mask.
            dqm_q        <= ~wb_sel_i[SDRAM_DQM_W-1:0];
            dqm_buffer_q <= ~wb_sel_i[(WORDBITSZ/8)-1 -: SDRAM_DQM_W];

            data_rd_en_q <= {SDRAM_DATA_W{1'b0}};
        end else begin
            command_q    <= CMD_NOP;
            addr_q       <= {SDRAM_ROW_W{1'b0}};
            bank_q       <= {SDRAM_BANK_W{1'b0}};
            data_rd_en_q <= {SDRAM_DATA_W{1'b1}};
        end
    end
    STATE_WRITE1: begin
        // Burst continuation; a 32bits chip took its single beat with the
        // WRITE command, and ignores the beat driven again here.
        command_q <= CMD_NOP;

        data_q <= data_buffer_q;

        // Disable auto precharge (auto close of row).
        addr_q[AUTO_PRECHARGE] <= 1'b0;

        // Write mask.
        dqm_q <= dqm_buffer_q;
    end
    endcase
end

// Clockcycles from the clockedge launching a READ command
// to the clockedge sampling its first beat.
localparam RD_LATENCY = (SDRAM_CAS_LATENCY + SDRAM_READ_DELAY);

reg [RD_LATENCY+1:0] rd_q;

assign rd_inflight_w = (|rd_q);
// Record read events.
always_ff @(posedge clk_i)
if (rst_i)
    rd_q <= {(RD_LATENCY+2){1'b0}};
else
    rd_q <= {rd_q[RD_LATENCY:0], rd_issue_w};

// Buffer the last beat of write data so write command can be accepted
// in WRITE0. Also buffer the first beat of read data.
always_ff @(posedge clk_i)
if (rst_i)
    data_buffer_q <= {SDRAM_DATA_W{1'b0}};
else if (wr_issue_w)
    data_buffer_q <= wb_dat_i[WORDBITSZ-1 -: SDRAM_DATA_W];
else if (rd_q[RD_LATENCY+1])
    data_buffer_q <= sample_data_q;

// Read data output.
generate if (SDRAM_DATA_W == 32) begin :gen_rd_data_x32
    assign wb_dat_o = data_buffer_q;
end else begin :gen_rd_data_x16
    assign wb_dat_o = {sample_data_q, data_buffer_q};
end
endgenerate

// Wishbone ACK.
always_ff @(posedge clk_i)
if (rst_i)
    wb_ack_o <= 1'b0;
else begin
    if (state_q == STATE_WRITE1)
        wb_ack_o <= 1'b1;
    else if (rd_q[RD_LATENCY+1])
        wb_ack_o <= 1'b1;
    else
        wb_ack_o <= 1'b0;
end

// Accept wishbone command in READ or WRITE0 states, and only when the
// request being presented still matches; "wb_stb_i" is deliberately not
// a term, insuring "wb_bsy_o" cannot be part of a combinational loop
// through the interconnect.
assign wb_bsy_o = ~(rd_rqst_w || wr_rqst_w);

genvar i;
// SDRAM I/O.
generate if (SDRAM_TARGET == "XILINX") begin :gen_pads_xilinx
    // sdram clock output, clk_sdram_i 180 degree phase delayed, launched
    // from the ologic ddr output register: Q takes D1 at the rising edge of C.
    ODDR #(
        .DDR_CLK_EDGE("OPPOSITE_EDGE"),
        .INIT(1'b0),
        .SRTYPE("SYNC")
    ) u_clock_delay (
        .Q(sdram_clk_o),
        .C(clk_sdram_i),
        .CE(1'b1),
        .R(1'b0),
        .S(1'b0),
        .D1(1'b0),
        .D2(1'b1));

    for (i = 0; i < SDRAM_DATA_W; i = i + 1) begin :gen_data_buf
      IOBUF u_data_buf (
        .O(sdram_data_in_w[i]),
        .IO(sdram_data_io[i]),
        .I(data_q[i]),
        .T(data_rd_en_q[i]));
    end
end else if (SDRAM_TARGET == "ALTERA") begin :gen_pads_altera
    // sdram clock output, clk_sdram_i 180 degree phase delayed, from the ioe
    // ddr output register; mirror of the XILINX arm's ODDR. Every
    // parameter the megawizard emits is stated and every optional input
    // is tied off rather than left dangling; the sim-model-only hrbypass
    // port is deliberately not connected, insuring portability across
    // quartus versions.
    // The device family string comes from SDRAM_ALTERA_FAMILY: quartus
    // takes the synthesis family from the project settings and uses this
    // parameter for modeling and behavioral simulation, ie: any family
    // for which quartus implements altddio_out reuses this arm unchanged.
    // invert_output must remain "OFF": the 180 degree phase is already
    // encoded by datain_h/datain_l, and altera's simulation model makes
    // invert_output "ON" behave differently across device families.
    altddio_out #(
        .extend_oe_disable("OFF"),
        .intended_device_family(SDRAM_ALTERA_FAMILY),
        .invert_output("OFF"),
        .lpm_hint("UNUSED"),
        .lpm_type("altddio_out"),
        .oe_reg("UNREGISTERED"),
        .power_up_high("OFF"),
        .width(1)
    ) u_clock_delay (
        .datain_h(1'b0),
        .datain_l(1'b1),
        .outclock(clk_sdram_i),
        .outclocken(1'b1),
        .aclr(1'b0),
        .aset(1'b0),
        .sclr(1'b0),
        .sset(1'b0),
        .oe(1'b1),
        .oe_out(),
        .dataout(sdram_clk_o));

    // Same data pad tristates as the portable arm below; quartus infers
    // the ioe tristate cell from them, ie: no primitive needed for dq.
    assign sdram_data_io   = data_rd_en_q[0] ? {SDRAM_DATA_W{1'bz}} : data_q;
    assign sdram_data_in_w = sdram_data_io;
end else if (SDRAM_TARGET == "GOWIN") begin :gen_pads_gowin
    // sdram clock output, clk_sdram_i 180 degree phase delayed, from the
    // iologic ddr output register; mirror of the XILINX arm's ODDR: Q0
    // drives D0 while clk_sdram_i is high and D1 while low. Every port is
    // named; Q1, the registered tristate control that an IOBUF would take,
    // is left open, the clock pad being an output only, hence TX tied low.
    ODDR #(
        .TXCLK_POL(1'b0),
        .INIT(1'b0)
    ) u_clock_delay (
        .D0(1'b0),
        .D1(1'b1),
        .TX(1'b0),
        .CLK(clk_sdram_i),
        .Q0(sdram_clk_o),
        .Q1());

    // Same data pad tristates as the portable arm below; the tool infers
    // the iob tristate buffer from them, ie: no primitive needed for dq.
    assign sdram_data_io   = data_rd_en_q[0] ? {SDRAM_DATA_W{1'bz}} : data_q;
    assign sdram_data_in_w = sdram_data_io;
end else begin :gen_pads
    assign sdram_clk_o     = ~clk_sdram_i;
    assign sdram_data_io   = data_rd_en_q[0] ? {SDRAM_DATA_W{1'bz}} : data_q;
    assign sdram_data_in_w = sdram_data_io;
end
endgenerate

assign sdram_cke_o  = cke_q;
assign sdram_cs_o   = command_q[3];
assign sdram_ras_o  = command_q[2];
assign sdram_cas_o  = command_q[1];
assign sdram_we_o   = command_q[0];
assign sdram_dqm_o  = dqm_q;
assign sdram_ba_o   = bank_q;
assign sdram_addr_o = addr_q;

endmodule
